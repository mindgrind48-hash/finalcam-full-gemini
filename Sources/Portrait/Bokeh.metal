#include <metal_stdlib>
using namespace metal;

constant float3 kBokehLuma = float3(0.229, 0.692, 0.079);

// params: x = focus depth (1 = near), y = largest radius in pixels, z = style, w = highlight boost.
static float blurRadius(texture2d<float, access::sample> depth, texture2d<float, access::sample> matte,
                        float2 uv, constant float4 &params) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float distance = abs(depth.sample(s, uv).r - params.x);
    return params.y * smoothstep(0.04, 0.5, distance) * (1.0 - saturate(matte.sample(s, uv).r));
}

kernel void fc_bokeh(texture2d<float, access::sample> source [[texture(0)]],
                     texture2d<float, access::sample> depth [[texture(1)]],
                     texture2d<float, access::sample> matte [[texture(2)]],
                     texture2d<float, access::write> output [[texture(3)]],
                     constant float4 &params [[buffer(0)]],
                     uint2 id [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size = float2(source.get_width(), source.get_height());
    float2 uv = (float2(id) + 0.5) / size;
    float4 sharp = source.sample(s, uv);
    float radius = blurRadius(depth, matte, uv, params);
    if (radius < 0.75) { output.write(sharp, id); return; }

    int style = int(params.z);
    float2 fromCentre = (uv - 0.5) * 2.0;
    float edge = saturate(length(fromCentre));
    float2 radial = edge > 0.001 ? normalize(fromCentre) : float2(1.0, 0.0);
    float3 total = sharp.rgb * 0.001;
    float weight = 0.001;
    const int samples = 180;

    for (int i = 0; i < samples; i++) {
        float r = sqrt((float(i) + 0.5) / float(samples));
        float a = float(i) * 2.39996323;
        if (style == 2) {        // hexagon
            r *= 0.866 / cos(fmod(a, 1.04719755) - 0.52359878);
        } else if (style == 6) { // triangle
            r *= 0.6 / cos(fmod(a, 2.09439510) - 1.04719755);
        } else if (style == 4) { // mirror ring
            r = 0.72 + 0.28 * r;
        }
        float2 unit = float2(cos(a), sin(a)) * r;
        if (style == 3) unit.x *= 0.62;  // oval
        if (style == 5) unit -= radial * dot(unit, radial) * 0.5 * edge;  // swirl
        if (style == 7 && length(unit + radial * edge * 0.8) > 1.0) continue;  // cat-eye

        float2 offset = unit * radius;
        float2 at = uv + offset / size;
        // A sample counts only if its own blur reaches this pixel, so the subject does not bleed out.
        float reach = blurRadius(depth, matte, at, params);
        float distance = length(offset);
        float w = smoothstep(distance * 0.5 - 2.0, distance * 0.5 + 2.0, reach);
        if (style == 1) w *= exp(-1.5 * r * r);  // creamy
        float3 colour = source.sample(s, at).rgb;
        w *= 1.0 + params.w * 8.0 * max(dot(colour, kBokehLuma) - 0.8, 0.0);
        total += colour * w;
        weight += w;
    }
    float3 blurred = total / weight;
    float keep = saturate(matte.sample(s, uv).r);
    output.write(float4(mix(blurred, sharp.rgb, keep), 1.0), id);
}
