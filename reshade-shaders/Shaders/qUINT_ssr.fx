/*=============================================================================
    qUINT :: SSR Enhanced [Liquid Glass Edition]
    Optimized for Roblox. 
    Features: Up-surface masking, Edge Highlighting, Liquid Gloss logic.
=============================================================================*/

/*=============================================================================
	UI Uniforms
=============================================================================*/

uniform float SSR_FIELD_OF_VIEW <
	ui_type = "drag";
	ui_min = 0.00; ui_max = 100.00;
	ui_label = "Vertical Field of View";
	ui_category = "Global";
> = 70.0;

uniform float SSR_REFLECTION_INTENSITY <
	ui_type = "drag";
	ui_min = 0.00; ui_max = 2.00;
	ui_label = "Reflection Intensity";
	ui_category = "Global";
> = 1.0;

uniform float SSR_UP_MASK <
	ui_type = "drag";
	ui_min = 0.00; ui_max = 1.00;
	ui_label = "Top Surface Masking";
	ui_tooltip = "Убирает отражения с головы и плеч персонажа (поверхности, смотрящие вверх).";
	ui_category = "Liquid Glass Settings";
> = 0.75;

uniform float SSR_EDGE_HIGHLIGHT <
	ui_type = "drag";
	ui_min = 0.00; ui_max = 2.00;
	ui_label = "Edge Glow Strength";
	ui_tooltip = "Подсвечивает грани объектов в отражении, создавая эффект дорогого стекла.";
	ui_category = "Liquid Glass Settings";
> = 1.5;

uniform float SSR_GLOSSINESS <
	ui_type = "drag";
	ui_min = 1.00; ui_max = 10.00;
	ui_label = "Glossiness (Fresnel)";
	ui_tooltip = "Чем выше, тем больше эффект 'жидкого' покрытия.";
	ui_category = "Liquid Glass Settings";
> = 6.0;

uniform float SSR_SATURATION <
	ui_type = "drag";
	ui_min = 0.00; ui_max = 2.00;
	ui_label = "Liquid Color Saturation";
	ui_category = "Liquid Glass Settings";
> = 1.5;

uniform float SSR_FADE_DIST <
	ui_type = "drag";
	ui_min = 0.001; ui_max = 1.00;
	ui_label = "Fade Distance";
	ui_category = "Global";
> = 0.8;

uniform float SSR_FILTER_SIZE <
	ui_type = "drag";
	ui_min = 0.0; ui_max = 5.00;
	ui_label = "Glass Smoothness";
	ui_category = "Filtering";
> = 0.5;

/*=============================================================================
	Textures & Samplers
=============================================================================*/

#define RESHADE_QUINT_COMMON_VERSION_REQUIRE    202
#define RESHADE_QUINT_EFFECT_DEPTH_REQUIRE
#include "qUINT_common.fxh"

texture2D SSR_ColorTex
{
    Width = BUFFER_WIDTH;
    Height = BUFFER_HEIGHT;
    Format = RGBA16F;
};
sampler2D sSSR_ColorTex
{
    Texture = SSR_ColorTex;
    AddressU = MIRROR;
    AddressV = MIRROR;
};

texture2D CommonTex0
{
    Width = BUFFER_WIDTH;
    Height = BUFFER_HEIGHT;
    Format = RGBA16F;
};
sampler2D sCommonTex0
{
    Texture = CommonTex0;
};

texture2D CommonTex1
{
    Width = BUFFER_WIDTH;
    Height = BUFFER_HEIGHT;
    Format = RGBA16F;
};
sampler2D sCommonTex1
{
    Texture = CommonTex1;
};

/*=============================================================================
	Functions
=============================================================================*/

float3 get_position_from_uv(in float2 uv, in float3 add, in float3 mul)
{
    return (uv.xyx * mul + add) * qUINT::linear_depth(uv) * RESHADE_DEPTH_LINEARIZATION_FAR_PLANE;
}

float2 get_uv_from_position(in float3 pos, in float3 add, in float3 mul)
{
    return pos.xy / (mul.xy * pos.z) - add.xy / mul.xy;
}

float3 blend_normals(float3 n1, float3 n2)
{
    n1 += float3(0, 0, 1);
    n2 *= float3(-1, -1, 1);
    return n1 * dot(n1, n2) / n1.z - n2;
}

float bayer(float2 vpos, int max_level)
{
    float finalBayer = 0.0;
    float finalDivisor = 0.0;
    float layerMult = 1.0;
    for (float bayerLevel = max_level; bayerLevel >= 1.0; bayerLevel--)
    {
        layerMult *= 4.0;
        float2 bayercoord = floor(vpos.xy * exp2(1 - bayerLevel)) % 2;
        float line0202 = bayercoord.x * 2.0;
        finalBayer += lerp(line0202, 3.0 - line0202, bayercoord.y) / 3.0 * layerMult;
        finalDivisor += layerMult;
    }
    return finalBayer / finalDivisor;
}

/*=============================================================================
	Shaders
=============================================================================*/

struct SSR_VSOUT
{
    float4 vpos : SV_Position;
    float2 uv : TEXCOORD0;
    float3 uvtoviewADD : TEXCOORD4;
    float3 uvtoviewMUL : TEXCOORD5;
};

SSR_VSOUT VS_SSR(in uint id : SV_VertexID)
{
    SSR_VSOUT o;
    o.uv.x = (id == 2) ? 2.0 : 0.0;
    o.uv.y = (id == 1) ? 2.0 : 0.0;
    o.vpos = float4(o.uv.xy * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    o.uvtoviewADD = float3(-tan(radians(SSR_FIELD_OF_VIEW * 0.5)).xx, 1.0) * qUINT::ASPECT_RATIO.yxx;
    o.uvtoviewMUL = float3(-2.0 * o.uvtoviewADD.xy, 0.0);
    return o;
}

void PS_PrepareColor(in SSR_VSOUT i, out float4 o : SV_Target0)
{
    o = tex2D(qUINT::sBackBufferTex, i.uv);
}

void PS_SSR(in SSR_VSOUT i, out float4 reflection : SV_Target0, out float4 blurbuffer : SV_Target1)
{
    // Расчет нормалей и определение границ (Edges)
    float3 spo = float3(qUINT::PIXEL_SIZE, 0);
    float3 pos = get_position_from_uv(i.uv, i.uvtoviewADD, i.uvtoviewMUL);
    float3 p_dx1 = -pos + get_position_from_uv(i.uv + spo.xz, i.uvtoviewADD, i.uvtoviewMUL);
    float3 p_dx2 = pos - get_position_from_uv(i.uv - spo.xz, i.uvtoviewADD, i.uvtoviewMUL);
    float3 p_dy1 = -pos + get_position_from_uv(i.uv + spo.zy, i.uvtoviewADD, i.uvtoviewMUL);
    float3 p_dy2 = pos - get_position_from_uv(i.uv - spo.zy, i.uvtoviewADD, i.uvtoviewMUL);
    p_dx1 = lerp(p_dx1, p_dx2, abs(p_dx1.z) > abs(p_dx2.z));
    p_dy1 = lerp(p_dy1, p_dy2, abs(p_dy1.z) > abs(p_dy2.z));
    
    float3 normal_geo = normalize(cross(p_dy1, p_dx1));
    float edges = saturate(length(p_dx1.z) + length(p_dy1.z)) * 2.0;
    blurbuffer = float4(normal_geo, edges);

    // Маска поверхностей, смотрящих вверх (чтобы голова не отражала)
    // В экранном пространстве нормаль Y > 0 означает направление вверх.
    float up_mask = saturate(1.0 - (normal_geo.y * SSR_UP_MASK));

    float jitter = bayer(i.vpos.xy, 3) - 0.5;

    float3 ray_dir = reflect(normalize(pos), normal_geo);
    float ray_step = (0.2 + 0.05 * jitter * 0.25) * sqrt(pos.z / 1000.0) * rcp(1e-3 + saturate(1 - dot(ray_dir, normalize(pos))));
    float3 ray_pos = pos + ray_dir * ray_step;

    float2 trace_uv;
    float3 error;
    int k = 0;
    for (int j = 0; j < 24; j++)
    {
        trace_uv = get_uv_from_position(ray_pos, i.uvtoviewADD, i.uvtoviewMUL);
        error = get_position_from_uv(trace_uv, i.uvtoviewADD, i.uvtoviewMUL) - ray_pos;
        if (error.z < 0 && error.z > -5.0 * ray_step)
        {
            if (k < 3)
            {
                ray_step /= 1.6;
                ray_pos -= ray_dir * ray_step;
                ray_step *= 1.6 / 24.0;
            }
            else
            {
                break;
            }
            k++;
        }
        ray_pos += ray_dir * ray_step;
        ray_step *= 1.6;
        if (any(saturate(trace_uv) != trace_uv))
            break;
    }

    // Эффект жидкого стекла (Liquid Logic)
    float fresnel = lerp(0.02, 1.0, pow(saturate(1 - dot(-normalize(pos), normal_geo)), SSR_GLOSSINESS));
    float fade = saturate(dot(normalize(pos), ray_dir)) * up_mask;
    
    float3 color = tex2Dlod(sSSR_ColorTex, float4(trace_uv, 0, 0)).rgb;
    
    // Насыщенность
    float luma = dot(color, float3(0.299, 0.587, 0.114));
    color = lerp(luma.xxx, color, SSR_SATURATION);

    // Подсветка граней (Edge Glow)
    color += edges * SSR_EDGE_HIGHLIGHT * color;

    reflection.a = (k != 0) * fresnel * fade * SSR_REFLECTION_INTENSITY;
    reflection.rgb = color * reflection.a;

    blurbuffer.xyz = blurbuffer.xyz * 0.5 + 0.5;
}

float4 blur_filter(in SSR_VSOUT i, in sampler inputsampler, in float radius, in float2 axis)
{
    float4 center = tex2D(inputsampler, i.uv);
    float4 mask = tex2D(sCommonTex1, i.uv);
    mask.xyz = mask.xyz * 2 - 1;

    if (SSR_FILTER_SIZE <= 0.01)
        return center;

    float4 blursum = 0;
    float weightsum = 1e-3;
    for (float j = -4; j <= 4; j++)
    {
        float2 uv_off = i.uv + axis * (j * qUINT::PIXEL_SIZE * radius);
        float4 tap = tex2Dlod(inputsampler, float4(uv_off, 0, 0));
        float4 t_mask = tex2Dlod(sCommonTex1, float4(uv_off, 0, 0));
        t_mask.xyz = t_mask.xyz * 2 - 1;

        float weight = saturate(1 - abs(t_mask.w - mask.w) * 100.0) * saturate(dot(t_mask.xyz, mask.xyz) * 50.0 - 48.0);
        weight *= exp(-j * j / 16.0);
        blursum += tap * weight;
        weightsum += weight;
    }
    return blursum / weightsum;
}

void PS_FilterH(in SSR_VSOUT i, out float4 o : SV_Target0)
{
    o = blur_filter(i, sCommonTex0, SSR_FILTER_SIZE, float2(1, 0));
}
void PS_FilterV(in SSR_VSOUT i, out float4 o : SV_Target0)
{
    float4 reflection = blur_filter(i, sSSR_ColorTex, SSR_FILTER_SIZE, float2(0, 1));
    float fade = saturate(1 - qUINT::linear_depth(i.uv) / SSR_FADE_DIST);
    o = tex2D(qUINT::sBackBufferTex, i.uv);
    o.rgb = lerp(o.rgb, reflection.rgb, reflection.a * fade);
}

technique SSR_LiquidGlass
< ui_tooltip = "Liquid Glass SSR\n- Отсекает отражения на голове\n- Подсвечивает грани объектов\n- Эффект влажного блеска."; >
{
    pass
    {
        VertexShader = VS_SSR;
        PixelShader = PS_PrepareColor;
        RenderTarget = SSR_ColorTex;
    }
    pass
    {
        VertexShader = VS_SSR;
        PixelShader = PS_SSR;
        RenderTarget0 = CommonTex0;
        RenderTarget1 = CommonTex1;
    }
    pass
    {
        VertexShader = VS_SSR;
        PixelShader = PS_FilterH;
        RenderTarget = SSR_ColorTex;
    }
    pass
    {
        VertexShader = VS_SSR;
        PixelShader = PS_FilterV;
    }
}