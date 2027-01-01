#include <metal_stdlib>
using namespace metal;

struct OpticalBokehUniforms {
    uint width;
    uint height;
    uint profileIndex;
    int maxRadius;
    int bladeCount;
    float bladeCurvature;
    float anamorphicSqueeze;
    float apodizationPower;
    float swirlStrength;
    float centralObstructionRatio;
    float flareStreakStrength;
    float flareThreshold;
    float apertureRotationRadians;
    float specularBoost;
};

static inline float finalcam_smoothstep_f(float edge0, float edge1, float x) {
    float denom = edge1 - edge0;
    if (fabs(denom) < 1e-6f) {
        return x >= edge1 ? 1.0f : 0.0f;
    }
    float t = clamp((x - edge0) / denom, 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static inline float finalcam_eval_bokeh_psf(
    float u,
    float v,
    float frameX,
    float frameY,
    constant OpticalBokehUniforms &uParams
) {
    float pu = u;
    float pv = v;

    if (uParams.anamorphicSqueeze > 1.001f) {
        pu *= uParams.anamorphicSqueeze;
    }

    if (uParams.swirlStrength > 0.001f) {
        float fx = (frameX - 0.5f) * 2.0f;
        float fy = (frameY - 0.5f) * 2.0f;
        float radialDist = min(sqrt(fx * fx + fy * fy), 1.41421356f);
        if (radialDist > 0.01f) {
            float cosT = fx / radialDist;
            float sinT = fy / radialDist;
            float pRadial = pu * cosT + pv * sinT;
            float pTangential = -pu * sinT + pv * cosT;
            float compression = 1.0f + uParams.swirlStrength * radialDist * 0.85f;
            float stretchedRadial = pRadial * compression;
            float catEyeShift = uParams.swirlStrength * radialDist * 0.32f;
            float d1 = sqrt((stretchedRadial - catEyeShift) * (stretchedRadial - catEyeShift) + pTangential * pTangential);
            float d2 = sqrt((stretchedRadial + catEyeShift) * (stretchedRadial + catEyeShift) + pTangential * pTangential);
            float effR = max(d1, d2);
            float edge = finalcam_smoothstep_f(1.02f, 0.86f, effR);
            return edge * pow(max(1.0f - effR * effR * 0.35f, 0.0f), uParams.apodizationPower);
        }
    }

    float r = sqrt(pu * pu + pv * pv);

    if (uParams.centralObstructionRatio > 0.05f) {
        float inner = uParams.centralObstructionRatio;
        float outerMask = finalcam_smoothstep_f(1.02f, 0.88f, r);
        float innerMask = finalcam_smoothstep_f(inner - 0.06f, inner + 0.08f, r);
        float ringCenter = 0.5f * (inner + 1.0f);
        float diff = (r - ringCenter) / 0.14f;
        float ringBoost = 0.85f + 0.35f * exp(-(diff * diff));
        return outerMask * innerMask * ringBoost;
    }

    float maxBoundaryRadius = 1.0f;
    if (uParams.bladeCount >= 3) {
        float n = float(uParams.bladeCount);
        float angle = atan2(pv, pu) - uParams.apertureRotationRadians;
        float sector = (2.0f * 3.14159265f) / n;
        float localAngle = fabs(fmod(fabs(angle) + sector * 0.5f, sector) - sector * 0.5f);
        float polyRadius = cos(sector * 0.5f) / max(cos(localAngle), 0.15f);
        maxBoundaryRadius = polyRadius * (1.0f - uParams.bladeCurvature) + uParams.bladeCurvature;
    }

    float normalizedR = r / max(maxBoundaryRadius, 0.1f);
    float boundaryMask = finalcam_smoothstep_f(1.03f, 0.86f, normalizedR);
    if (boundaryMask <= 0.0f) {
        return 0.0f;
    }

    float apod = pow(max(1.0f - min(normalizedR * normalizedR, 1.0f) * 0.72f, 0.05f), uParams.apodizationPower);
    return boundaryMask * apod;
}

kernel void finalcam_optical_bokeh_convolve(
    device const float4 *inputRGBA [[buffer(0)]],
    device const float *cocMap [[buffer(1)]],
    device float4 *outputRGBA [[buffer(2)]],
    constant OpticalBokehUniforms &uParams [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= uParams.width || gid.y >= uParams.height) {
        return;
    }

    uint centerIdx = gid.y * uParams.width + gid.x;
    float centerCoC = clamp(cocMap[centerIdx], 0.0f, 1.0f);
    float4 centerColor = inputRGBA[centerIdx];

    if (centerCoC < 0.015f || uParams.maxRadius < 1) {
        outputRGBA[centerIdx] = centerColor;
        return;
    }

    float blurRadius = max(1.0f, centerCoC * float(uParams.maxRadius));
    int iRadius = max(1, min(uParams.maxRadius, int(ceil(blurRadius))));
    float frameX = (float(gid.x) + 0.5f) / float(max(uParams.width, 1u));
    float frameY = (float(gid.y) + 0.5f) / float(max(uParams.height, 1u));

    float4 accumColor = float4(0.0f);
    float weightSum = 0.0f;

    for (int dy = -iRadius; dy <= iRadius; ++dy) {
        int ny = clamp(int(gid.y) + dy, 0, int(uParams.height) - 1);
        float v = float(dy) / blurRadius;
        for (int dx = -iRadius; dx <= iRadius; ++dx) {
            int nx = clamp(int(gid.x) + dx, 0, int(uParams.width) - 1);
            float u = float(dx) / blurRadius;
            float psfW = finalcam_eval_bokeh_psf(u, v, frameX, frameY, uParams);
            if (psfW <= 1e-5f) {
                continue;
            }
            uint nIdx = uint(ny) * uParams.width + uint(nx);
            float nCoC = clamp(cocMap[nIdx], 0.0f, 1.0f);
            // Prevent sharp foreground pixels from bleeding into out-of-focus regions
            float cocGate = finalcam_smoothstep_f(centerCoC * 0.20f, centerCoC * 0.55f, nCoC);
            float4 sampleRGB = inputRGBA[nIdx];
            float luma = dot(sampleRGB.rgb, float3(0.2126f, 0.7152f, 0.0722f));
            float specWeight = 1.0f + uParams.specularBoost * max(0.0f, luma - 0.75f);
            float w = psfW * cocGate * specWeight;
            accumColor += sampleRGB * w;
            weightSum += w;
        }
    }

    float4 result = weightSum > 1e-6f ? (accumColor / weightSum) : centerColor;

    // Optional horizontal anamorphic specular flare lobe for Cine-Flare profile
    if (uParams.flareStreakStrength > 0.01f) {
        int streakRadius = min(uParams.maxRadius * 2, 20);
        float3 flareAccum = float3(0.0f);
        float flareNorm = 0.0f;
        for (int sx = -streakRadius; sx <= streakRadius; ++sx) {
            int nx = clamp(int(gid.x) + sx, 0, int(uParams.width) - 1);
            uint nIdx = gid.y * uParams.width + uint(nx);
            float nCoC = clamp(cocMap[nIdx], 0.0f, 1.0f);
            float4 sampleRGB = inputRGBA[nIdx];
            float luma = dot(sampleRGB.rgb, float3(0.2126f, 0.7152f, 0.0722f));
            float excess = max(0.0f, luma - uParams.flareThreshold);
            float distNorm = fabs(float(sx)) / float(max(streakRadius, 1));
            float decay = exp(-distNorm * 2.4f);
            if (excess > 0.0f && nCoC > 0.1f) {
                flareAccum += sampleRGB.rgb * excess * decay * nCoC;
            }
            flareNorm += decay;
        }
        if (flareNorm > 1e-5f) {
            float3 anamorphicTint = float3(0.72f, 0.88f, 1.18f);
            result.rgb += (flareAccum / flareNorm) * uParams.flareStreakStrength * anamorphicTint;
        }
    }

    result.a = centerColor.a;
    outputRGBA[centerIdx] = result;
}
