#include <metal_stdlib>
using namespace metal;

struct FinalCamMFSRTileParams {
    uint srcWidth;
    uint srcHeight;
    uint dstWidth;
    uint dstHeight;
    uint tileOriginX;
    uint tileOriginY;
    uint tileWidth;
    uint tileHeight;
    float scaleFactor;
    float shiftX;
    float shiftY;
    float frameWeight;
    float kernelSigma;
    float robustnessThreshold;
};

/// Accumulates one aligned burst frame onto a high-resolution tile using a Wronski-style
/// Gaussian radial-basis reconstruction kernel with per-pixel robustness weighting against motion.
kernel void finalcam_mfsr_accumulate_tile(
    texture2d<float, access::read> refTex [[texture(0)]],
    texture2d<float, access::read> frameTex [[texture(1)]],
    texture2d<float, access::read_write> accumTex [[texture(2)]],
    constant FinalCamMFSRTileParams& params [[buffer(0)]],
    uint2 tid [[thread_position_in_grid]]
) {
    if (tid.x >= params.tileWidth || tid.y >= params.tileHeight) {
        return;
    }

    uint dstX = params.tileOriginX + tid.x;
    uint dstY = params.tileOriginY + tid.y;
    if (dstX >= params.dstWidth || dstY >= params.dstHeight) {
        return;
    }

    // Map high-res output pixel center back to source coordinate space
    float srcX = (float(dstX) + 0.5f) / params.scaleFactor - 0.5f;
    float srcY = (float(dstY) + 0.5f) / params.scaleFactor - 0.5f;

    // Aligned sample coordinate in this burst frame
    float alignedX = srcX + params.shiftX;
    float alignedY = srcY + params.shiftY;

    int baseX = int(floor(alignedX));
    int baseY = int(floor(alignedY));

    // Reference color at nearest source pixel for motion-robustness check
    int refX = clamp(int(round(srcX)), 0, int(params.srcWidth) - 1);
    int refY = clamp(int(round(srcY)), 0, int(params.srcHeight) - 1);
    float3 refRGB = refTex.read(uint2(refX, refY)).rgb;

    float invTwoSigmaSq = 1.0f / max(2.0f * params.kernelSigma * params.kernelSigma, 1e-4f);
    float3 sumRGB = float3(0.0f);
    float sumW = 0.0f;

    // 3x3 local neighborhood Gaussian splat evaluation
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int sx = clamp(baseX + dx, 0, int(params.srcWidth) - 1);
            int sy = clamp(baseY + dy, 0, int(params.srcHeight) - 1);
            float3 sampleRGB = frameTex.read(uint2(sx, sy)).rgb;

            // Spatial Gaussian kernel weight
            float distX = float(sx) - alignedX;
            float distY = float(sy) - alignedY;
            float spatialW = exp(-(distX * distX + distY * distY) * invTwoSigmaSq);

            // Robustness weight suppressing moving/occluded pixels relative to reference
            float colorDiff = length(sampleRGB - refRGB);
            float robustW = exp(-(colorDiff * colorDiff) / max(2.0f * params.robustnessThreshold * params.robustnessThreshold, 1e-4f));

            float w = spatialW * robustW * params.frameWeight;
            sumRGB += sampleRGB * w;
            sumW += w;
        }
    }

    float4 prev = accumTex.read(tid);
    accumTex.write(float4(prev.rgb + sumRGB, prev.a + sumW), tid);
}

/// Normalizes an accumulated RGBA32Float tile into RGBA8Unorm output.
kernel void finalcam_mfsr_normalize_tile(
    texture2d<float, access::read> accumTex [[texture(0)]],
    texture2d<float, access::write> outTileTex [[texture(1)]],
    uint2 tid [[thread_position_in_grid]]
) {
    if (tid.x >= outTileTex.get_width() || tid.y >= outTileTex.get_height()) {
        return;
    }

    float4 acc = accumTex.read(tid);
    float invW = acc.a > 1e-5f ? (1.0f / acc.a) : 0.0f;
    float3 rgb = clamp(acc.rgb * invW, 0.0f, 1.0f);
    outTileTex.write(float4(rgb, 1.0f), tid);
}
