#include <metal_stdlib>
using namespace metal;

constant float3 kSkinLuma = float3(0.229, 0.692, 0.079);

// Log luminance and its square, for the guided filter.
kernel void fc_skin_luma(texture2d<float, access::read> source [[texture(0)]],
                         texture2d<float, access::write> output [[texture(1)]],
                         uint2 id [[thread_position_in_grid]]) {
    float l = log2(max(dot(source.read(id).rgb, kSkinLuma), 0.0) + 0.02);
    output.write(float4(l, l * l, 0.0, 0.0), id);
}

// Guided filter coefficients (He et al.). params.x = edge threshold.
kernel void fc_skin_coefficients(texture2d<float, access::read> mean [[texture(0)]],
                                 texture2d<float, access::write> output [[texture(1)]],
                                 constant float4 &params [[buffer(0)]],
                                 uint2 id [[thread_position_in_grid]]) {
    float2 m = mean.read(id).rg;
    float variance = max(m.y - m.x * m.x, 0.0);
    float a = variance / (variance + params.x);
    output.write(float4(a, (1.0 - a) * m.x, 0.0, 0.0), id);
}

// Three bands: base (tone and edges), mid (blemishes, blotches), fine (pores, stubble).
// params.x = smoothing 0...1, y = texture -1...1.
kernel void fc_skin_apply(texture2d<float, access::read> source [[texture(0)]],
                          texture2d<float, access::read> luma [[texture(1)]],
                          texture2d<float, access::read> coefficients [[texture(2)]],
                          texture2d<float, access::read> fineBlur [[texture(3)]],
                          texture2d<float, access::sample> mask [[texture(4)]],
                          texture2d<float, access::write> output [[texture(5)]],
                          constant float4 &params [[buffer(0)]],
                          uint2 id [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float4 colour = source.read(id);
    float2 uv = (float2(id) + 0.5) / float2(source.get_width(), source.get_height());
    float amount = saturate(mask.sample(s, uv).r);
    float l = luma.read(id).r;
    float2 ab = coefficients.read(id).rg;
    float base = ab.x * l + ab.y;
    float small = fineBlur.read(id).r;
    float fine = l - small;
    float mid = small - base;
    float retouched = base + mid * (1.0 - 0.85 * params.x) + fine * (1.0 + 0.6 * params.y);
    float gain = exp2(clamp((retouched - l) * amount, -0.6, 0.6));
    output.write(float4(colour.rgb * gain, colour.a), id);
}
