#include <metal_stdlib>
using namespace metal;

struct FinalCamJointBilateralParams {
    uint guideWidth;
    uint guideHeight;
    uint depthWidth;
    uint depthHeight;
    int radius;
    float sigmaSpatial;
    float sigmaColor;
    float sigmaMatte;
    uint hasMatte;
};

static inline float sampleDepthBilinear(
    texture2d<float, access::read> depthTex,
    float u,
    float v,
    uint dw,
    uint dh
) {
    float fx = clamp(u * float(dw) - 0.5f, 0.0f, float(dw - 1u));
    float fy = clamp(v * float(dh) - 0.5f, 0.0f, float(dh - 1u));
    int x0 = int(floor(fx));
    int y0 = int(floor(fy));
    int x1 = min(x0 + 1, int(dw) - 1);
    int y1 = min(y0 + 1, int(dh) - 1);
    float tx = fx - float(x0);
    float ty = fy - float(y0);

    float d00 = depthTex.read(uint2(x0, y0)).r;
    float d10 = depthTex.read(uint2(x1, y0)).r;
    float d01 = depthTex.read(uint2(x0, y1)).r;
    float d11 = depthTex.read(uint2(x1, y1)).r;

    // Exclude invalid/missing depth samples (<= 0 or NaN) from bilinear interpolation
    float w00 = (isfinite(d00) && d00 > 1e-5f) ? ((1.0f - tx) * (1.0f - ty)) : 0.0f;
    float w10 = (isfinite(d10) && d10 > 1e-5f) ? (tx * (1.0f - ty)) : 0.0f;
    float w01 = (isfinite(d01) && d01 > 1e-5f) ? ((1.0f - tx) * ty) : 0.0f;
    float w11 = (isfinite(d11) && d11 > 1e-5f) ? (tx * ty) : 0.0f;
    float wSum = w00 + w10 + w01 + w11;
    if (wSum <= 1e-6f) {
        return -1.0f; // sentinel: missing depth
    }
    return (d00 * w00 + d10 * w10 + d01 * w01 + d11 * w11) / wSum;
}

/// Edge-aware joint-bilateral depth upsampling and refinement guided by RGB color and optional portrait matte.
kernel void finalcam_joint_bilateral_depth(
    texture2d<float, access::read> guideRGBTex [[texture(0)]],
    texture2d<float, access::read> rawDepthTex [[texture(1)]],
    texture2d<float, access::read> matteTex [[texture(2)]],
    texture2d<float, access::write> outRefinedDepthTex [[texture(3)]],
    constant FinalCamJointBilateralParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.guideWidth || gid.y >= params.guideHeight) {
        return;
    }

    float3 centerRGB = guideRGBTex.read(gid).rgb;
    float centerMatte = (params.hasMatte != 0u) ? matteTex.read(gid).r : 0.0f;

    float invTwoSpatialSq = 1.0f / max(2.0f * params.sigmaSpatial * params.sigmaSpatial, 1e-4f);
    float invTwoColorSq = 1.0f / max(2.0f * params.sigmaColor * params.sigmaColor, 1e-4f);
    float invTwoMatteSq = 1.0f / max(2.0f * params.sigmaMatte * params.sigmaMatte, 1e-4f);

    float sumDepth = 0.0f;
    float sumWeight = 0.0f;

    int cx = int(gid.x);
    int cy = int(gid.y);
    int r = clamp(params.radius, 1, 6);

    for (int dy = -r; dy <= r; ++dy) {
        int ny = clamp(cy + dy, 0, int(params.guideHeight) - 1);
        float v = (float(ny) + 0.5f) / float(params.guideHeight);
        for (int dx = -r; dx <= r; ++dx) {
            int nx = clamp(cx + dx, 0, int(params.guideWidth) - 1);
            float u = (float(nx) + 0.5f) / float(params.guideWidth);

            float3 nRGB = guideRGBTex.read(uint2(nx, ny)).rgb;
            float3 cDiff = nRGB - centerRGB;
            float spatialW = exp(-float(dx * dx + dy * dy) * invTwoSpatialSq);
            float colorW = exp(-dot(cDiff, cDiff) * invTwoColorSq);

            float matteW = 1.0f;
            if (params.hasMatte != 0u) {
                float nMatte = matteTex.read(uint2(nx, ny)).r;
                float mDiff = nMatte - centerMatte;
                matteW = exp(-(mDiff * mDiff) * invTwoMatteSq);
            }

            float dSample = sampleDepthBilinear(rawDepthTex, u, v, params.depthWidth, params.depthHeight);
            if (!isfinite(dSample) || dSample <= 1e-5f) {
                continue;
            }
            float w = spatialW * colorW * matteW;
            sumDepth += dSample * w;
            sumWeight += w;
        }
    }

    float refined = sumWeight > 1e-6f ? (sumDepth / sumWeight) : 0.0f;
    outRefinedDepthTex.write(float4(refined, 0.0f, 0.0f, 1.0f), gid);
}
