#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Notebook switch as ink clearing off the page. The layer is the old notebook's snapshot. A field measures distance
// from the origin corner along the screen diagonal (0 at the corner, 1 at the far one), bent by slow noise. A wet wash
// runs ahead of the front: in it the old page's ink lightens toward the paper and drifts a little, unevenly like
// watercolor lifting, with a faint tide line at its edge; behind it the old sheet is gone and the new notebook shows.
// Nothing is darker than the page's own ink. Thresholds (front, band, warp) come from InkblotMath in Swift so tests and
// shader agree.

namespace inkblotnoise {

float2 hash2(float2 p, float seed) {
    p = float2(dot(p, float2(127.1, 311.7)), dot(p, float2(269.5, 183.3))) + seed * 17.13;
    return -1.0 + 2.0 * fract(sin(p) * 43758.5453);
}

float hash1(float2 p, float seed) {
    return fract(sin(dot(p, float2(12.9898, 78.233)) + seed) * 43758.5453);
}

// Gradient noise with a quintic fade: smooth lobes, no value-noise grid creases. Roughly -0.7...0.7.
float gnoise(float2 p, float seed) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = dot(hash2(i, seed), f);
    float b = dot(hash2(i + float2(1, 0), seed), f - float2(1, 0));
    float c = dot(hash2(i + float2(0, 1), seed), f - float2(0, 1));
    float d = dot(hash2(i + float2(1, 1), seed), f - float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Octaves fall off fast (gain 0.45) and rotate, so the edge stays fluid instead of serrated.
float fbm(float2 p, float seed, int octaves) {
    const float2x2 rot = float2x2(0.8, -0.6, 0.6, 0.8);
    float sum = 0.0;
    float amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        sum += amp * gnoise(p, seed + float(i) * 3.1);
        p = rot * p * 2.03 + 1.7;
        amp *= 0.45;
    }
    return sum;
}

float2 cornerUV(float2 uv, float corner) {
    // 0 top-right, 1 top-left, 2 bottom-left, 3 bottom-right.
    if (corner < 0.5) return float2(1.0 - uv.x, uv.y);
    if (corner < 1.5) return uv;
    if (corner < 2.5) return float2(uv.x, 1.0 - uv.y);
    return float2(1.0 - uv.x, 1.0 - uv.y);
}

}

[[ stitchable ]] half4 inkblot(float2 position, SwiftUI::Layer layer, float2 size, float front, float band,
                               float warp, float progress, float seed, float corner, float tide, float solid) {
    using namespace inkblotnoise;
    float2 uv = position / max(size, float2(1.0));
    float2 c = cornerUV(uv, corner);
    float2 wh2 = size * size;
    // Isolines run perpendicular to the true diagonal, so the wash heads straight for the opposite corner.
    float d = (c.x * wh2.x + c.y * wh2.y) / max(wh2.x + wh2.y, 1.0);

    // Ahead of the wash the old page is untouched; well behind it (once the swap is done) it's gone.
    if (d > front + band + warp + 0.01) return layer.sample(position);
    if (d < front - warp - 0.01 && solid <= 0.0) return half4(0.0);
    // The wobble tapers to nothing at both corners, so the field stays within 0...1 and the sweep has no dead time.
    float taper = smoothstep(0.0, 0.06, d) * smoothstep(1.0, 0.94, d);

    float minDim = max(min(size.x, size.y), 1.0);
    float2 q = position / minDim;
    float2 sweep = normalize(float2(corner < 0.5 || corner > 2.5 ? -size.x : size.x,
                                    corner < 1.5 ? size.y : -size.y) + 0.0001);
    float2 acrossDir = float2(-sweep.y, sweep.x);
    float t = progress;

    // A slow, broad meander: the wet edge wanders like water across paper, with no fingers reaching ahead.
    float2 w = float2(fbm(q * 1.2 + float2(0.0, t * 0.2), seed, 2),
                      fbm(q * 1.2 + float2(5.2, 1.3 - t * 0.2), seed + 9.0, 2));
    float field = d + warp * taper * 1.4 * fbm(q * 1.6 + w * 1.2, seed + 21.0, 3);
    // Below 0 the page is clear, 0...1 is the wash, past 1 the old page.
    float s = (field - front) / max(band, 0.0001);
    if (s >= 1.0) return layer.sample(position);

    // How far the wash has worked on this spot: none at the wet edge, all of it at the back, mottled like watercolor.
    float mottle = fbm(q * 5.0 + w * 2.0, seed + 33.0, 3);
    // A power keeps it pinned at both ends, so the wash meets the untouched page and the cleared one without a seam.
    float lift = pow(saturate(1.0 - s), exp2(mottle * 1.2));
    // Lifting ink is carried a few points along the sweep and softens across it.
    float2 drift = sweep * lift * 5.0;
    float2 spread = acrossDir * lift * 1.5;
    half4 old = (layer.sample(position - drift) * 2.0h + layer.sample(position - drift + spread)
                 + layer.sample(position - drift - spread)) * 0.25h;

    // Ink fades toward the paper's tone; the paper itself barely changes, so it reads as ink leaving, not a shade.
    float3 paper = float3(0.973, 0.976, 0.976);
    float3 rgb = mix(float3(old.rgb), paper, smoothstep(0.0, 0.75, lift) * 0.92);
    // A cool, faint wetness over the wash.
    float wet = (1.0 - smoothstep(0.6, 1.0, s)) * smoothstep(-0.2, 0.3, s);
    rgb = mix(rgb, float3(0.86, 0.885, 0.9), wet * 0.10);
    // The tide line: a soft, faint rim where the water reaches, darker on its outer side like a drying edge; strong
    // enough to see the wash move, never a crease.
    float rim = s - 0.9 - mottle * 0.04;
    float tideLine = smoothstep(-0.12, 0.0, rim) * (1.0 - smoothstep(0.0, 0.05, rim)) * tide;
    rgb = mix(rgb, float3(0.70, 0.72, 0.74), tideLine * 0.16);

    // Once the ink is off, the old sheet goes and the new notebook's page shows. While the swap is still running
    // (solid), nothing behind may show, so the wash only lightens.
    float alpha = max(1.0 - smoothstep(0.55, 0.95, lift), solid);
    return half4(half3(rgb) * half(alpha), half(alpha));
}
