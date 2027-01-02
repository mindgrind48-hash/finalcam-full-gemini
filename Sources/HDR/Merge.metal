#include <metal_stdlib>
using namespace metal;

constant float3 kLuma = float3(0.229, 0.692, 0.079);

constant float kTile = 32.0;

// Best offset per 32 px tile, searched +/-4 px around the global alignment.
kernel void fc_align(texture2d<float, access::read> frame [[texture(0)]],
                     texture2d<float, access::read> reference [[texture(1)]],
                     texture2d<float, access::write> offsets [[texture(2)]],
                     constant float4 &params [[buffer(0)]],
                     uint2 id [[thread_position_in_grid]]) {
    int2 limit = int2(frame.get_width() - 1, frame.get_height() - 1);
    int2 origin = int2(id) * int(kTile);
    float gain = exp2(-params.x), referenceGain = exp2(-params.y);
    float best = 1e9;
    int2 shift = int2(0);
    for (int dy = -4; dy <= 4; dy++) {
        for (int dx = -4; dx <= 4; dx++) {
            // A small penalty keeps flat tiles at zero.
            float cost = 0.02 * float(abs(dx) + abs(dy));
            for (int y = 1; y < 32; y += 2) {
                for (int x = 1; x < 32; x += 2) {
                    int2 p = origin + int2(x, y);
                    float a = dot(frame.read(uint2(clamp(p + int2(dx, dy), int2(0), limit))).rgb, kLuma) * gain;
                    float r = dot(reference.read(uint2(clamp(p, int2(0), limit))).rgb, kLuma) * referenceGain;
                    cost += abs(min(a, 1.0) - min(r, 1.0));
                }
            }
            if (cost < best) { best = cost; shift = int2(dx, dy); }
        }
    }
    offsets.write(float4(float2(shift), 0.0, 0.0), id);
}

// Streaming merge. params: x = frame EV, y = reference EV, z = 1 for the reference, w = mode.
kernel void fc_accumulate(texture2d<float, access::sample> frame [[texture(0)]],
                          texture2d<float, access::read> reference [[texture(1)]],
                          texture2d<float, access::read> previous [[texture(2)]],
                          texture2d<float, access::write> next [[texture(3)]],
                          texture2d<float, access::sample> offsets [[texture(4)]],
                          constant float4 &params [[buffer(0)]],
                          uint2 id [[thread_position_in_grid]]) {
    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
    bool isReference = params.z > 0.5;
    float2 size = float2(frame.get_width(), frame.get_height());
    float2 position = float2(id) + 0.5;
    if (!isReference && (params.w < 0.5 || params.w > 2.5)) {
        float2 grid = float2(offsets.get_width(), offsets.get_height());
        position += offsets.sample(smooth, position / (grid * kTile)).rg;
    }
    float3 pixel = max(frame.sample(smooth, position / size).rgb, 0.0);
    float gain = exp2(-params.x);
    float3 radiance = pixel * gain;

    float peak = max3(pixel.r, pixel.g, pixel.b);
    if (params.w > 2.5) {  // pixel select: the best single sample wins
        float score = max((1.0 - smoothstep(0.80, 0.97, peak)) * exp2(params.x), 0.001);
        float4 held = isReference ? float4(0.0) : previous.read(id);
        next.write(score > held.a ? float4(radiance * score, score) : held, id);
        return;
    }
    if (params.w > 1.5) {  // light trails
        float3 held = isReference ? float3(0.0) : previous.read(id).rgb;
        next.write(float4(max(held, radiance), 1.0), id);
        return;
    }
    if (params.w > 0.5) {  // long-exposure average
        float4 held = isReference ? float4(0.0) : previous.read(id);
        next.write(held + float4(radiance, 1.0), id);
        return;
    }

    float weight = (1.0 - smoothstep(0.80, 0.97, peak)) * exp2(params.x);
    if (isReference) {
        weight = max(weight, 0.002);
    } else {
        float mine = 0.0, base = 0.0, basePeak = 0.0;
        int2 limit = int2(reference.get_width() - 1, reference.get_height() - 1);
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                mine += dot(frame.sample(smooth, (position + float2(x, y)) / size).rgb, kLuma) * gain;
                float3 r = reference.read(uint2(clamp(int2(id) + int2(x, y), int2(0), limit))).rgb;
                base += dot(r, kLuma) * exp2(-params.y);
                basePeak = max(basePeak, max3(r.r, r.g, r.b));
            }
        }
        if (basePeak < 0.92 && peak < 0.92) {
            float relative = abs(mine - base) / (base + 0.08);
            weight *= exp(-pow(relative / 0.3, 2.0));
        }
    }
    float4 sum = isReference ? float4(0.0) : previous.read(id);
    next.write(sum + float4(radiance * weight, weight), id);
}

kernel void fc_resolve(texture2d<float, access::read> sum [[texture(0)]],
                       texture2d<float, access::write> radiance [[texture(1)]],
                       texture2d<float, access::write> logLuma [[texture(2)]],
                       uint2 id [[thread_position_in_grid]]) {
    float4 s = sum.read(id);
    float3 c = s.rgb / max(s.a, 1e-5);
    radiance.write(float4(c, 1.0), id);
    logLuma.write(float4(log2(dot(c, kLuma) + 1e-4)), id);
}

static float hable(float x) {
    return ((x * (0.15 * x + 0.05) + 0.004) / (x * (0.15 * x + 0.50) + 0.06)) - 0.02 / 0.30;
}

// tone: x = compression, y = detail, z = saturation, w = warmth.
// extra: x = shadow lift, y = curve, z = 1 for the HDR rendition (up to 4x SDR white).
kernel void fc_tonemap(texture2d<float, access::read> radiance [[texture(0)]],
                       texture2d<float, access::read> logLuma [[texture(1)]],
                       texture2d<float, access::read> blurred [[texture(2)]],
                       texture2d<float, access::write> output [[texture(3)]],
                       constant float4 &tone [[buffer(0)]],
                       constant float4 &extra [[buffer(1)]],
                       uint2 id [[thread_position_in_grid]]) {
    const float middle = log2(0.18);
    float3 c = radiance.read(id).rgb;
    float l = logLuma.read(id).r;
    float base = blurred.read(id).r;
    float compressed = (base - middle) * tone.x + middle;
    if (base < middle) compressed += (middle - base) * (extra.x - 1.0) * 0.35;
    float mapped = compressed + (l - base) * tone.y;
    c *= exp2(clamp(mapped - l, -3.0, 3.0));

    float y = dot(c, kLuma);
    c = max(mix(float3(y), c, tone.z), 0.0);
    c *= float3(1.0 + tone.w, 1.0, 1.0 - tone.w);

    // Curves act on the brightest channel to hold hue. extra.y selects the curve.
    float peak = max3(c.r, c.g, c.b);
    float rolled = peak;
    if (extra.z > 0.5) {
        if (peak > 1.0) rolled = 1.0 + 3.0 * (1.0 - exp(-(peak - 1.0) / 3.0));
    } else if (extra.y > 1.5) {
        float p = pow(peak, 1.4);
        rolled = p / (p + pow(0.5, 1.4)) * 1.2;
    } else if (extra.y > 0.5) {
        rolled = hable(peak * 2.0) / hable(8.0);
    } else if (peak > 0.75) {
        rolled = 0.75 + 0.25 * (1.0 - exp(-(peak - 0.75) / 0.25));
    }
    if (peak > 1e-5) c *= min(rolled, extra.z > 0.5 ? 4.0 : 1.0) / peak;
    output.write(float4(c, 1.0), id);
}
