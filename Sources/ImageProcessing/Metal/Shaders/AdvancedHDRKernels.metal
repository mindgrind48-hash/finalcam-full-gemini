#include <metal_stdlib>
using namespace metal;

struct FinalCamHDRStage1Params {
    uint width;
    uint height;
    float exposureGain;
    float shiftX;
    float shiftY;
    float ghostSigma;
    uint isReference;
};

struct FinalCamHDRStage2Params {
    uint width;
    uint height;
    float detailStrength;
};

static inline float3 srgbToLinear(float3 c) {
    float3 lo = c / 12.92f;
    float3 hi = pow((c + 0.055f) / 1.055f, float3(2.4f));
    return select(hi, lo, c <= 0.04045f);
}

static inline float3 readNormalizedRadiance(
    texture2d<float, access::read> accumTex,
    int x,
    int y,
    uint width,
    uint height
) {
    int cx = clamp(x, 0, int(width) - 1);
    int cy = clamp(y, 0, int(height) - 1);
    float4 acc = accumTex.read(uint2(cx, cy));
    return acc.a > 1e-5f ? (acc.rgb / acc.a) : float3(0.0f);
}

/// Stage 1: Accumulates one exposure-bracketed frame into a linear HDR radiance buffer
/// using hat well-exposedness weights and clipping-aware ghost suppression.
kernel void finalcam_hdr_stage1_radiance(
    texture2d<float, access::read> refTex [[texture(0)]],
    texture2d<float, access::read> bracketTex [[texture(1)]],
    texture2d<float, access::read_write> accumRadianceTex [[texture(2)]],
    constant FinalCamHDRStage1Params& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.width || gid.y >= params.height) {
        return;
    }

    int sx = clamp(int(round(float(gid.x) + params.shiftX)), 0, int(params.width) - 1);
    int sy = clamp(int(round(float(gid.y) + params.shiftY)), 0, int(params.height) - 1);

    float3 refSRGB = refTex.read(gid).rgb;
    float3 brkSRGB = bracketTex.read(uint2(sx, sy)).rgb;

    float3 refLin = srgbToLinear(clamp(refSRGB, 0.0f, 1.0f));
    float3 brkLin = srgbToLinear(clamp(brkSRGB, 0.0f, 1.0f));

    // Convert bracket sample into reference-equivalent linear radiance
    float3 brkRadiance = brkLin * params.exposureGain;

    // Hat well-exposedness weight favoring mid-code values (0.15..0.85)
    float brkLuma = 0.2126f * brkSRGB.r + 0.7152f * brkSRGB.g + 0.0722f * brkSRGB.b;
    float hat = max(0.02f, 1.0f - abs(2.0f * brkLuma - 1.0f));

    float ghostWeight = 1.0f;
    if (params.isReference == 0u) {
        float refMax = max(refSRGB.r, max(refSRGB.g, refSRGB.b));
        float refMin = min(refSRGB.r, min(refSRGB.g, refSRGB.b));
        bool refClippedHigh = (refMax > 0.94f && params.exposureGain > 1.0f);
        bool refCrushedLow = (refMin < 0.06f && params.exposureGain < 1.0f);

        if (!refClippedHigh && !refCrushedLow) {
            float3 diff = brkRadiance - refLin;
            float distSq = dot(diff, diff) / max(dot(refLin, refLin) + 0.04f, 0.04f);
            ghostWeight = exp(-distSq / max(2.0f * params.ghostSigma * params.ghostSigma, 1e-4f));
        }
    }

    float w = hat * ghostWeight;
    float4 prev = accumRadianceTex.read(gid);
    accumRadianceTex.write(float4(prev.rgb + brkRadiance * w, prev.a + w), gid);
}

/// Stage 2: Normalizes Stage 1 linear HDR radiance and applies edge-preserving local detail refinement.
kernel void finalcam_hdr_stage2_detail_refine(
    texture2d<float, access::read> accumRadianceTex [[texture(0)]],
    texture2d<float, access::write> outLinearHDRTex [[texture(1)]],
    constant FinalCamHDRStage2Params& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.width || gid.y >= params.height) {
        return;
    }

    int x = int(gid.x);
    int y = int(gid.y);
    float3 center = readNormalizedRadiance(accumRadianceTex, x, y, params.width, params.height);
    float3 blur = 0.25f * (
        readNormalizedRadiance(accumRadianceTex, x - 1, y, params.width, params.height) +
        readNormalizedRadiance(accumRadianceTex, x + 1, y, params.width, params.height) +
        readNormalizedRadiance(accumRadianceTex, x, y - 1, params.width, params.height) +
        readNormalizedRadiance(accumRadianceTex, x, y + 1, params.width, params.height)
    );
    float3 detail = center - blur;
    float3 refined = max(float3(0.0f), center + detail * params.detailStrength);
    outLinearHDRTex.write(float4(refined, 1.0f), gid);
}
