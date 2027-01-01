#include <metal_stdlib>
using namespace metal;

struct FinalCamDemosaicParams {
    uint width;
    uint height;
    /// 0 = RGGB, 1 = BGGR, 2 = GRBG, 3 = GBRG
    uint cfaPattern;
    float blackLevel;
    float whiteLevel;
    float gainR;
    float gainG;
    float gainB;
};

struct FinalCamQuadMergeParams {
    uint srcWidth;
    uint srcHeight;
    uint dstWidth;
    uint dstHeight;
};

static inline uint bayerChannel(uint x, uint y, uint cfaPattern) {
    // Returns 0 = R, 1 = G, 2 = B
    uint px = x & 1u;
    uint py = y & 1u;
    if (cfaPattern == 0u) { // RGGB
        if (py == 0u) return (px == 0u) ? 0u : 1u;
        return (px == 0u) ? 1u : 2u;
    } else if (cfaPattern == 1u) { // BGGR
        if (py == 0u) return (px == 0u) ? 2u : 1u;
        return (px == 0u) ? 1u : 0u;
    } else if (cfaPattern == 2u) { // GRBG
        if (py == 0u) return (px == 0u) ? 1u : 0u;
        return (px == 0u) ? 2u : 1u;
    } else { // GBRG
        if (py == 0u) return (px == 0u) ? 1u : 2u;
        return (px == 0u) ? 0u : 1u;
    }
}

static inline float sampleRawNormalized(
    texture2d<float, access::read> rawTex,
    int x,
    int y,
    constant FinalCamDemosaicParams& params
) {
    int cx = clamp(x, 0, int(params.width) - 1);
    int cy = clamp(y, 0, int(params.height) - 1);
    float raw = rawTex.read(uint2(cx, cy)).r;
    float denom = max(params.whiteLevel - params.blackLevel, 1e-5f);
    return clamp((raw - params.blackLevel) / denom, 0.0f, 1.0f);
}

/// Edge-aware linear Bayer demosaicing kernel (normalized R32Float CFA -> RGBA8Unorm display linear).
/// Supports RGGB, BGGR, GRBG, and GBRG CFA patterns with black/white level normalization and WB gains.
kernel void finalcam_demosaic_bayer(
    texture2d<float, access::read> rawTex [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant FinalCamDemosaicParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.width || gid.y >= params.height) {
        return;
    }

    int x = int(gid.x);
    int y = int(gid.y);
    uint ch = bayerChannel(gid.x, gid.y, params.cfaPattern);

    float c = sampleRawNormalized(rawTex, x, y, params);
    float r = 0.0f;
    float g = 0.0f;
    float b = 0.0f;

    float n = sampleRawNormalized(rawTex, x, y - 1, params);
    float s = sampleRawNormalized(rawTex, x, y + 1, params);
    float w = sampleRawNormalized(rawTex, x - 1, y, params);
    float e = sampleRawNormalized(rawTex, x + 1, y, params);

    if (ch == 0u) { // Red site
        r = c;
        float hDiff = abs(w - e);
        float vDiff = abs(n - s);
        g = (hDiff < vDiff) ? 0.5f * (w + e) : ((vDiff < hDiff) ? 0.5f * (n + s) : 0.25f * (n + s + w + e));
        float nw = sampleRawNormalized(rawTex, x - 1, y - 1, params);
        float ne = sampleRawNormalized(rawTex, x + 1, y - 1, params);
        float sw = sampleRawNormalized(rawTex, x - 1, y + 1, params);
        float se = sampleRawNormalized(rawTex, x + 1, y + 1, params);
        b = 0.25f * (nw + ne + sw + se);
    } else if (ch == 2u) { // Blue site
        b = c;
        float hDiff = abs(w - e);
        float vDiff = abs(n - s);
        g = (hDiff < vDiff) ? 0.5f * (w + e) : ((vDiff < hDiff) ? 0.5f * (n + s) : 0.25f * (n + s + w + e));
        float nw = sampleRawNormalized(rawTex, x - 1, y - 1, params);
        float ne = sampleRawNormalized(rawTex, x + 1, y - 1, params);
        float sw = sampleRawNormalized(rawTex, x - 1, y + 1, params);
        float se = sampleRawNormalized(rawTex, x + 1, y + 1, params);
        r = 0.25f * (nw + ne + sw + se);
    } else { // Green site
        g = c;
        uint leftCh = bayerChannel(uint(max(x - 1, 0)), gid.y, params.cfaPattern);
        uint rightCh = bayerChannel(min(gid.x + 1u, params.width - 1u), gid.y, params.cfaPattern);
        bool horizIsRed = (leftCh == 0u || rightCh == 0u);
        if (horizIsRed) {
            r = 0.5f * (w + e);
            b = 0.5f * (n + s);
        } else {
            b = 0.5f * (w + e);
            r = 0.5f * (n + s);
        }
    }

    r = clamp(r * params.gainR, 0.0f, 1.0f);
    g = clamp(g * params.gainG, 0.0f, 1.0f);
    b = clamp(b * params.gainB, 0.0f, 1.0f);
    outTex.write(float4(r, g, b, 1.0f), gid);
}

/// 2x2 Quad-Bayer merging kernel: bins each 2x2 same-color quad into one standard Bayer photosite.
kernel void finalcam_quad_bayer_merge(
    texture2d<float, access::read> quadTex [[texture(0)]],
    texture2d<float, access::write> outBayerTex [[texture(1)]],
    constant FinalCamQuadMergeParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= params.dstWidth || gid.y >= params.dstHeight) {
        return;
    }

    uint sx = gid.x * 2u;
    uint sy = gid.y * 2u;
    uint x1 = min(sx + 1u, params.srcWidth - 1u);
    uint y1 = min(sy + 1u, params.srcHeight - 1u);

    float p00 = quadTex.read(uint2(sx, sy)).r;
    float p10 = quadTex.read(uint2(x1, sy)).r;
    float p01 = quadTex.read(uint2(sx, y1)).r;
    float p11 = quadTex.read(uint2(x1, y1)).r;
    float avg = 0.25f * (p00 + p10 + p01 + p11);
    outBayerTex.write(float4(avg, 0.0f, 0.0f, 1.0f), gid);
}
