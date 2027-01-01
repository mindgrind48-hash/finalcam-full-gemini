#include <metal_stdlib>
using namespace metal;

struct PhotographicStyleUniforms {
    uint width;
    uint height;
    uint presetIndex;
    float tone;
    float color;
    float paletteIntensity;
    uint protectSkinUndertones;
};

static inline float fc_skin_hue_weight(float3 rgb) {
    // Smooth opponent-space skin-tone detector (clean-room, continuous, zero hard edges)
    float luma = 0.2126f * rgb.r + 0.7152f * rgb.g + 0.0722f * rgb.b;
    if (luma < 0.05f || luma > 0.96f) {
        return 0.0f;
    }
    float rgDiff = rgb.r - rgb.g;
    float gbDiff = rgb.g - rgb.b;
    float wWarm = smoothstep(0.01f, 0.08f, rgDiff) * smoothstep(-0.02f, 0.06f, gbDiff);
    float maxC = max(rgb.r, max(rgb.g, rgb.b));
    float minC = min(rgb.r, min(rgb.g, rgb.b));
    float sat = (maxC > 1e-4f) ? (maxC - minC) / maxC : 0.0f;
    float wSat = smoothstep(0.08f, 0.20f, sat) * (1.0f - smoothstep(0.58f, 0.78f, sat));
    return clamp(wWarm * wSat, 0.0f, 1.0f);
}

kernel void finalcam_apply_photographic_style(
    device const float* inputRGBA [[buffer(0)]],
    device float* outputRGBA [[buffer(1)]],
    constant PhotographicStyleUniforms& u [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }

    uint idx = (gid.y * u.width + gid.x) * 4u;
    float3 src = float3(
        max(inputRGBA[idx], 0.0f),
        max(inputRGBA[idx + 1u], 0.0f),
        max(inputRGBA[idx + 2u], 0.0f)
    );
    float alpha = inputRGBA[idx + 3u];

    float intensity = clamp(u.paletteIntensity, 0.0f, 1.0f);
    if (intensity <= 1e-5f) {
        outputRGBA[idx] = src.r;
        outputRGBA[idx + 1u] = src.g;
        outputRGBA[idx + 2u] = src.b;
        outputRGBA[idx + 3u] = alpha;
        return;
    }

    float3 graded = src;

    // 1. Clean-room Tone curve (midtone gamma + subtle shadow/highlight shoulder)
    float toneGamma = pow(2.0f, -u.tone * 0.48f);
    float contrast = 1.0f - u.tone * 0.14f;
    if (u.presetIndex == 3u) { // richContrast
        contrast += 0.14f;
    } else if (u.presetIndex == 5u) { // softFilm
        contrast -= 0.10f;
    } else if (u.presetIndex == 8u) { // monochromeNoir
        contrast += 0.24f;
    }

    graded = pow(clamp(graded, 0.0f, 4.0f), float3(toneGamma));
    graded = max((graded - 0.5f) * contrast + 0.5f, 0.0f);

    if (u.presetIndex == 5u) {
        // Gentle film black-point lift
        graded = graded * 0.96f + 0.025f;
    }

    // 2. Monochrome vs. Color grading with optional skin-undertone protection
    if (u.presetIndex == 7u || u.presetIndex == 8u) {
        // Silver B&W / Noir B&W clean-room channel mixer
        float mono = (u.presetIndex == 7u)
            ? (0.299f * graded.r + 0.587f * graded.g + 0.114f * graded.b)
            : (0.36f * graded.r + 0.54f * graded.g + 0.10f * graded.b);
        graded = float3(mono, mono, mono);
    } else {
        float skinWeight = (u.protectSkinUndertones != 0u) ? fc_skin_hue_weight(src) : 0.0f;
        float chromaProtection = 1.0f - 0.60f * skinWeight;

        float luma = 0.2126f * graded.r + 0.7152f * graded.g + 0.0722f * graded.b;
        float satGain = 1.0f + u.color * 0.42f * chromaProtection;
        if (u.presetIndex == 6u) { // vibrantEditorial
            satGain += 0.15f * chromaProtection;
        }
        graded = max(float3(luma) + (graded - float3(luma)) * satGain, 0.0f);

        // Preset chromatic undertone tint
        float warmth = u.color * 0.06f * chromaProtection;
        if (u.presetIndex == 1u) { // naturalWarm
            warmth += 0.045f * chromaProtection;
        } else if (u.presetIndex == 2u) { // crispCool
            warmth -= 0.045f * chromaProtection;
        } else if (u.presetIndex == 4u) { // luminousPortrait
            warmth += 0.020f * chromaProtection;
        }

        graded.r = max(graded.r * (1.0f + warmth), 0.0f);
        graded.b = max(graded.b * (1.0f - warmth), 0.0f);
    }

    float3 outRGB = mix(src, graded, intensity);
    outputRGBA[idx] = max(outRGB.r, 0.0f);
    outputRGBA[idx + 1u] = max(outRGB.g, 0.0f);
    outputRGBA[idx + 2u] = max(outRGB.b, 0.0f);
    outputRGBA[idx + 3u] = alpha;
}
