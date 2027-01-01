#include <metal_stdlib>
using namespace metal;

struct FinalCamLinearGainParams {
    float gainR;
    float gainG;
    float gainB;
    float offset;
};

/// Applies per-channel linear gain and offset to an RGBA texture with NaN/Inf sanitization.
kernel void finalcam_linear_gain_and_clamp(
    texture2d<float, access::read> inTexture [[texture(0)]],
    texture2d<float, access::write> outTexture [[texture(1)]],
    constant FinalCamLinearGainParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTexture.get_width() || gid.y >= outTexture.get_height()) {
        return;
    }

    float4 px = inTexture.read(gid);
    float r = isfinite(px.r) ? px.r * params.gainR + params.offset : 0.0f;
    float g = isfinite(px.g) ? px.g * params.gainG + params.offset : 0.0f;
    float b = isfinite(px.b) ? px.b * params.gainB + params.offset : 0.0f;
    float a = isfinite(px.a) ? clamp(px.a, 0.0f, 1.0f) : 1.0f;

    float4 outPx = float4(
        clamp(r, 0.0f, 1.0f),
        clamp(g, 0.0f, 1.0f),
        clamp(b, 0.0f, 1.0f),
        a
    );
    outTexture.write(outPx, gid);
}

/// Computes a 64-bin luminance histogram (Rec. 709 / sRGB luma weights) into an atomic uint buffer.
kernel void finalcam_luminance_histogram_64(
    texture2d<float, access::read> inTexture [[texture(0)]],
    device atomic_uint* bins [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= inTexture.get_width() || gid.y >= inTexture.get_height()) {
        return;
    }

    float4 px = inTexture.read(gid);
    float r = isfinite(px.r) ? clamp(px.r, 0.0f, 1.0f) : 0.0f;
    float g = isfinite(px.g) ? clamp(px.g, 0.0f, 1.0f) : 0.0f;
    float b = isfinite(px.b) ? clamp(px.b, 0.0f, 1.0f) : 0.0f;

    float luma = clamp(0.2126f * r + 0.7152f * g + 0.0722f * b, 0.0f, 1.0f);
    uint bin = min(uint(luma * 63.999f), 63u);
    atomic_fetch_add_explicit(&bins[bin], 1u, memory_order_relaxed);
}
