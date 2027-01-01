#include <metal_stdlib>
using namespace metal;

struct FinalCamToneMapParams {
    uint width;
    uint height;
    /// 0 = AgX-inspired, 1 = Log-Logistic Sigmoid
    uint mode;
    float exposureOffsetEV;
    float midGrayPivot;
    float contrastSlope;
    float saturation;
};

struct FinalCamLanczos2Params {
    uint srcWidth;
    uint srcHeight;
    uint dstWidth;
    uint dstHeight;
};

struct FinalCamRLStepParams {
    uint width;
    uint height;
    float damping;
    float maxRatioClamp;
};

static inline float3 linearToSRGB(float3 c) {
    float3 cl = clamp(c, 0.0f, 1.0f);
    float3 lo = cl * 12.92f;
    float3 hi = 1.055f * pow(cl, float3(1.0f / 2.4f)) - 0.055f;
    return select(hi, lo, cl <= 0.0031308f);
}

static inline float3 agxDefaultContrastApprox(float3 x) {
    float3 x2 = x * x;
    float3 x4 = x2 * x2;
    return +15.5f * x4 * x2
           -40.14f * x4 * x
           +31.96f * x4
           -6.868f * x2 * x
           +0.4298f * x2
           +0.1191f * x
           -0.00232f;
}

static inline float3 applyAgXInspired(float3 linearRGB, float saturation) {
    // AgX-inspired inset matrix (column-major in MSL)
    const float3x3 agxInset = float3x3(
        float3(0.842479062253094f, 0.0423282422610123f, 0.0423756549057051f),
        float3(0.0784335999999992f, 0.878468636469772f, 0.0784336f),
        float3(0.0792237451477643f, 0.0791661274605434f, 0.879142973793104f)
    );
    const float3x3 agxOutset = float3x3(
        float3(1.19687900512017f, -0.0528968517574562f, -0.0529716355144438f),
        float3(-0.0980208811401368f, 1.15190312990417f, -0.0980434501171241f),
        float3(-0.0990297440797205f, -0.0989611768448433f, 1.15107367264116f)
    );

    float3 val = max(linearRGB, float3(1e-6f));
    val = agxInset * val;
    val = clamp(log2(max(val, float3(1e-6f))), -12.47393f, 4.026069f);
    val = (val - (-12.47393f)) / (4.026069f - (-12.47393f));
    val = agxDefaultContrastApprox(val);
    val = agxOutset * val;
    val = clamp(val, 0.0f, 1.0f);

    float luma = dot(val, float3(0.2126f, 0.7152f, 0.0722f));
    val = clamp(float3(luma) + (val - float3(luma)) * saturation, 0.0f, 1.0f);
    return val;
}

static inline float3 applyLogLogisticSigmoid(
    float3 linearRGB,
    float midGrayPivot,
    float contrastSlope,
    float saturation
) {
    float3 pos = max(linearRGB, float3(0.0f));
    float luma = max(dot(pos, float3(0.2126f, 0.7152f, 0.0722f)), 1e-6f);
    float lp = pow(luma, contrastSlope);
    float mp = pow(max(midGrayPivot, 1e-4f), contrastSlope);
    float mappedLuma = lp / (lp + mp);

    // Hue-preserving luminance ratio scaling with gentle highlight rolloff desaturation
    float3 scaled = pos * (mappedLuma / luma);
    float desat = clamp(1.0f - 0.25f * mappedLuma * mappedLuma, 0.5f, 1.0f) * saturation;
    float3 balanced = float3(mappedLuma) + (scaled - float3(mappedLuma)) * desat;
    return clamp(balanced, 0.0f, 1.0f);
}

static inline float lanczos2Weight(float x) {
    float ax = abs(x);
    if (ax < 1e-5f) return 1.0f;
    if (ax >= 2.0f) return 0.0f;
    float pix = 3.14159265f * ax;
    float pix2 = pix * 0.5f;
    return (sin(pix) / pix) * (sin(pix2) / pix2);
}

static inline float3 blur3x3PSF(texture2d<float, access::read> tex, int x, int y, uint width, uint height) {
    const float wCenter = 0.25f;
    const float wCard = 0.125f;
    const float wDiag = 0.0625f;

    int xm = max(x - 1, 0);
    int xp = min(x + 1, int(width) - 1);
    int ym = max(y - 1, 0);
    int yp = min(y + 1, int(height) - 1);

    float3 sum = tex.read(uint2(x, y)).rgb * wCenter;
    sum += (tex.read(uint2(xm, y)).rgb + tex.read(uint2(xp, y)).rgb +
            tex.read(uint2(x, ym)).rgb + tex.read(uint2(x, yp)).rgb) * wCard;
    sum += (tex.read(uint2(xm, ym)).rgb + tex.read(uint2(xp, ym)).rgb +
            tex.read(uint2(xm, yp)).rgb + tex.read(uint2(xp, yp)).rgb) * wDiag;
    return sum;
}

/// Professional HDR tone mapper supporting AgX-inspired and Log-Logistic Sigmoid curves.
kernel void finalcam_tonemap_hdr(
    texture2d<float, access::read> inLinearHDRTex [[texture(0)]],
    texture2d<float, access::write> outDisplayTex [[texture(1)]],
    constant FinalCamToneMapParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.width || gid.y >= params.height) {
        return;
    }

    float3 lin = inLinearHDRTex.read(gid).rgb * exp2(params.exposureOffsetEV);
    float3 srgb;
    if (params.mode == 0u) {
        // AgX polynomial contrast approximation already outputs display-encoded sRGB values;
        // do NOT apply linearToSRGB a second time.
        srgb = applyAgXInspired(lin, params.saturation);
    } else {
        float3 mapped = applyLogLogisticSigmoid(lin, params.midGrayPivot, params.contrastSlope, params.saturation);
        srgb = linearToSRGB(mapped);
    }
    outDisplayTex.write(float4(srgb, 1.0f), gid);
}

/// Lanczos-2 supersampling / high-quality resampling kernel (e.g., 48 MP -> 24 MP).
kernel void finalcam_lanczos2_resample(
    texture2d<float, access::read> inTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant FinalCamLanczos2Params& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.dstWidth || gid.y >= params.dstHeight) {
        return;
    }

    float scaleX = float(params.srcWidth) / float(params.dstWidth);
    float scaleY = float(params.srcHeight) / float(params.dstHeight);
    float filterScaleX = max(1.0f, scaleX);
    float filterScaleY = max(1.0f, scaleY);

    float srcX = (float(gid.x) + 0.5f) * scaleX - 0.5f;
    float srcY = (float(gid.y) + 0.5f) * scaleY - 0.5f;

    int minX = max(0, int(floor(srcX - 2.0f * filterScaleX)));
    int maxX = min(int(params.srcWidth) - 1, int(ceil(srcX + 2.0f * filterScaleX)));
    int minY = max(0, int(floor(srcY - 2.0f * filterScaleY)));
    int maxY = min(int(params.srcHeight) - 1, int(ceil(srcY + 2.0f * filterScaleY)));

    float3 sum = float3(0.0f);
    float sumW = 0.0f;

    for (int sy = minY; sy <= maxY; ++sy) {
        float wy = lanczos2Weight((float(sy) - srcY) / filterScaleY);
        if (abs(wy) < 1e-6f) continue;
        for (int sx = minX; sx <= maxX; ++sx) {
            float wx = lanczos2Weight((float(sx) - srcX) / filterScaleX);
            float w = wx * wy;
            sum += inTex.read(uint2(sx, sy)).rgb * w;
            sumW += w;
        }
    }

    float3 outRGB = sumW > 1e-5f ? clamp(sum / sumW, 0.0f, 1.0f) : float3(0.0f);
    outTex.write(float4(outRGB, 1.0f), gid);
}

/// Single damped Richardson-Lucy deconvolution iteration (run 2 iterations for optical detail recovery).
kernel void finalcam_richardson_lucy_step(
    texture2d<float, access::read> observedTex [[texture(0)]],
    texture2d<float, access::read> estimateTex [[texture(1)]],
    texture2d<float, access::write> nextEstimateTex [[texture(2)]],
    constant FinalCamRLStepParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.width || gid.y >= params.height) {
        return;
    }

    int x = int(gid.x);
    int y = int(gid.y);
    float3 est = estimateTex.read(gid).rgb;
    float invClamp = 1.0f / params.maxRatioClamp;

    // Complete Richardson-Lucy update: est_next = est * (PSF^T * (obs / (PSF * est)))
    // Second blur step convolves the clamped ratio field with the symmetric 3x3 PSF.
    const float weights[3] = { 0.25f, 0.5f, 0.25f };
    float3 corrRatio = float3(0.0f);
    for (int dy = -1; dy <= 1; ++dy) {
        int ny = clamp(y + dy, 0, int(params.height) - 1);
        float wy = weights[dy + 1];
        for (int dx = -1; dx <= 1; ++dx) {
            int nx = clamp(x + dx, 0, int(params.width) - 1);
            float w = wy * weights[dx + 1];
            float3 nObs = observedTex.read(uint2(nx, ny)).rgb;
            float3 nEstBlur = max(blur3x3PSF(estimateTex, nx, ny, params.width, params.height), float3(1e-4f));
            float3 nRatio = clamp(nObs / nEstBlur, invClamp, params.maxRatioClamp);
            corrRatio += nRatio * w;
        }
    }

    // Damped multiplicative update
    float3 update = mix(float3(1.0f), corrRatio, params.damping);
    float3 nextEst = clamp(est * update, 0.0f, 1.0f);
    nextEstimateTex.write(float4(nextEst, 1.0f), gid);
}
