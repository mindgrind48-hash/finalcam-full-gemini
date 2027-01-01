#include <metal_stdlib>
using namespace metal;

struct GuidedFilterUniforms {
    uint fullWidth;
    uint fullHeight;
    uint subWidth;
    uint subHeight;
    int radius;
    float epsilon;
};

struct SkinThreeBandUniforms {
    uint width;
    uint height;
    float baseSmoothing;
    float blemishReduction;
    float poreRetention;
    float overallStrength;
    uint hasProtectionMask;
};

static inline float3 finalcam_sample_bilinear_rgb(
    device const float4 *img,
    uint width,
    uint height,
    float fx,
    float fy
) {
    float cx = clamp(fx, 0.0f, float(max(width, 1u) - 1u));
    float cy = clamp(fy, 0.0f, float(max(height, 1u) - 1u));
    int x0 = int(floor(cx));
    int y0 = int(floor(cy));
    int x1 = min(x0 + 1, int(width) - 1);
    int y1 = min(y0 + 1, int(height) - 1);
    float tx = cx - float(x0);
    float ty = cy - float(y0);

    float3 c00 = img[uint(y0) * width + uint(x0)].rgb;
    float3 c10 = img[uint(y0) * width + uint(x1)].rgb;
    float3 c01 = img[uint(y1) * width + uint(x0)].rgb;
    float3 c11 = img[uint(y1) * width + uint(x1)].rgb;

    float3 top = mix(c00, c10, tx);
    float3 bot = mix(c01, c11, tx);
    return mix(top, bot, ty);
}

/// Computes self-guided Fast Guided Filter linear coefficients (a, b) on the subsampled grid.
kernel void finalcam_guided_filter_stats(
    device const float4 *subInput [[buffer(0)]],
    device float4 *outCoeffA [[buffer(1)]],
    device float4 *outCoeffB [[buffer(2)]],
    constant GuidedFilterUniforms &u [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.subWidth || gid.y >= u.subHeight) {
        return;
    }

    int r = max(u.radius, 1);
    float3 sumI = float3(0.0f);
    float3 sumII = float3(0.0f);
    float count = 0.0f;

    for (int dy = -r; dy <= r; ++dy) {
        int ny = clamp(int(gid.y) + dy, 0, int(u.subHeight) - 1);
        for (int dx = -r; dx <= r; ++dx) {
            int nx = clamp(int(gid.x) + dx, 0, int(u.subWidth) - 1);
            float3 rgb = subInput[uint(ny) * u.subWidth + uint(nx)].rgb;
            sumI += rgb;
            sumII += rgb * rgb;
            count += 1.0f;
        }
    }

    float invN = 1.0f / max(count, 1.0f);
    float3 meanI = sumI * invN;
    float3 meanII = sumII * invN;
    float3 varI = max(meanII - meanI * meanI, float3(0.0f));
    float3 a = varI / (varI + float3(u.epsilon));
    float3 b = meanI - a * meanI;

    uint idx = gid.y * u.subWidth + gid.x;
    outCoeffA[idx] = float4(a, 1.0f);
    outCoeffB[idx] = float4(b, 1.0f);
}

/// Applies Fast Guided Filter by averaging local (a, b) on the subsampled grid and upsampling to full resolution.
kernel void finalcam_guided_filter_apply(
    device const float4 *fullInput [[buffer(0)]],
    device const float4 *coeffA [[buffer(1)]],
    device const float4 *coeffB [[buffer(2)]],
    device float4 *fullOutput [[buffer(3)]],
    constant GuidedFilterUniforms &u [[buffer(4)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.fullWidth || gid.y >= u.fullHeight) {
        return;
    }

    float scaleX = float(max(u.subWidth, 1u) - 1u) / float(max(u.fullWidth, 2u) - 1u);
    float scaleY = float(max(u.subHeight, 1u) - 1u) / float(max(u.fullHeight, 2u) - 1u);
    float sx = float(gid.x) * scaleX;
    float sy = float(gid.y) * scaleY;

    // Box-average (a, b) over [-r, r] on the subsampled grid (He et al. Guided Filter Step 4)
    int r = max(u.radius, 1);
    int cx = clamp(int(round(sx)), 0, int(u.subWidth) - 1);
    int cy = clamp(int(round(sy)), 0, int(u.subHeight) - 1);
    float3 sumA = float3(0.0f);
    float3 sumB = float3(0.0f);
    float cnt = 0.0f;
    for (int dy = -r; dy <= r; ++dy) {
        int ny = clamp(cy + dy, 0, int(u.subHeight) - 1);
        for (int dx = -r; dx <= r; ++dx) {
            int nx = clamp(cx + dx, 0, int(u.subWidth) - 1);
            uint sIdx = uint(ny) * u.subWidth + uint(nx);
            sumA += coeffA[sIdx].rgb;
            sumB += coeffB[sIdx].rgb;
            cnt += 1.0f;
        }
    }
    float invCnt = 1.0f / max(cnt, 1.0f);
    float3 meanA = sumA * invCnt;
    float3 meanB = sumB * invCnt;

    uint idx = gid.y * u.fullWidth + gid.x;
    float4 src = fullInput[idx];
    float3 filtered = meanA * src.rgb + meanB;
    fullOutput[idx] = float4(max(filtered, float3(0.0f)), src.a);
}

/// Separates image into Base, Blemish, and Pore bands and reconstructs with independent band controls.
/// Base = coarseGuided, Blemish = fineGuided - coarseGuided, Pore = input - fineGuided.
kernel void finalcam_skin_three_band_reconstruct(
    device const float4 *inputRGBA [[buffer(0)]],
    device const float4 *fineGuided [[buffer(1)]],
    device const float4 *coarseGuided [[buffer(2)]],
    device const float *protectionMask [[buffer(3)]],
    device float4 *outputRGBA [[buffer(4)]],
    constant SkinThreeBandUniforms &u [[buffer(5)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }

    uint idx = gid.y * u.width + gid.x;
    float4 src = inputRGBA[idx];
    float3 fine = fineGuided[idx].rgb;
    float3 coarse = coarseGuided[idx].rgb;

    float mask = u.hasProtectionMask != 0u ? clamp(protectionMask[idx], 0.0f, 1.0f) : 1.0f;
    float effect = clamp(u.overallStrength, 0.0f, 1.0f) * mask;

    if (effect <= 1e-5f) {
        outputRGBA[idx] = src;
        return;
    }

    // Exact 3-band decomposition: Base + Blemish + Pore == src.rgb
    float3 baseBand = coarse;
    float3 blemishBand = fine - coarse;
    float3 poreBand = src.rgb - fine;

    // True spatial low-frequency base smoothing (5x5 spatial blur of coarse baseBand, preserving skin hue/chroma)
    float3 smoothBaseSum = float3(0.0f);
    float smoothBaseCnt = 0.0f;
    int px = int(gid.x);
    int py = int(gid.y);
    for (int dy = -2; dy <= 2; ++dy) {
        int ny = clamp(py + dy * 2, 0, int(u.height) - 1);
        for (int dx = -2; dx <= 2; ++dx) {
            int nx = clamp(px + dx * 2, 0, int(u.width) - 1);
            smoothBaseSum += coarseGuided[uint(ny) * u.width + uint(nx)].rgb;
            smoothBaseCnt += 1.0f;
        }
    }
    float3 smoothedBase = smoothBaseSum / max(smoothBaseCnt, 1.0f);
    float3 adjustedBase = mix(baseBand, smoothedBase, clamp(u.baseSmoothing, 0.0f, 1.0f) * effect);

    // Blemish band attenuation suppresses mid-frequency uneven blotches without flattening pores
    float blemishGain = 1.0f - clamp(u.blemishReduction, 0.0f, 1.0f) * effect;
    float3 adjustedBlemish = blemishBand * blemishGain;

    // Pore band retention preserves natural micro-texture (1.0 = 100% pore detail retained)
    float poreGain = mix(1.0f, clamp(u.poreRetention, 0.0f, 1.25f), effect);
    float3 adjustedPore = poreBand * poreGain;

    float3 reconstructed = max(adjustedBase + adjustedBlemish + adjustedPore, float3(0.0f));
    outputRGBA[idx] = float4(reconstructed, src.a);
}
