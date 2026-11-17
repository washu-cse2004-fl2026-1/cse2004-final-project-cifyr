#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Inkblot notebook switch. The layer is the old notebook's snapshot. A field measures distance from the origin corner
// along the screen diagonal (0 at the corner, 1 at the far one), bent by domain-warped noise. Behind the front the
// layer is cleared so the new notebook shows through; a band of graphite ink rides ahead of it; the old page lies ahead.
// Thresholds (front, band, warp, islandReach) come from InkblotMath in Swift so tests and shader agree.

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
                               float warp, float islandReach, float trailReach, float progress, float seed,
                               float corner, float inkOpacity, float solid, float solidReach) {
    using namespace inkblotnoise;
    float2 uv = position / max(size, float2(1.0));
    float2 c = cornerUV(uv, corner);
    float2 wh2 = size * size;
    // Isolines run perpendicular to the true diagonal, so the front heads straight for the opposite corner.
    float d = (c.x * wh2.x + c.y * wh2.y) / max(wh2.x + wh2.y, 1.0);

    // Cheap early-outs keep the noise off pixels the front is nowhere near. localBand below never exceeds
    // 1.25 x band (InkblotMath.maxBandFactor) and ink streaks trail at most trailReach x that behind the front.
    // The warp tapers to nothing at both corners, so the field stays within 0...1 and the sweep has no dead time
    // waiting for noise to clear the corner.
    float maxBand = band * 1.25;
    // The held corner blot (field below solidReach) must not be cut off by this early-out while it fades.
    bool heldCorner = solid > 0.0 && d < solidReach + warp;
    if (d < front - warp - maxBand * trailReach - 0.01 && !heldCorner) return half4(0.0);
    half4 old = layer.sample(position);
    // Ahead, the leading-edge bulge adds up to 0.7 x warp on top of the 1 x warp wobble.
    if (d > front + maxBand + warp * 1.7 + islandReach + 0.02) return old;
    // Short taper: long enough to keep the field near 0...1, short enough that the blot held in the corner
    // still has a wavy edge rather than a straight cut.
    float taper = smoothstep(0.0, 0.06, d) * smoothstep(1.0, 0.94, d);

    float minDim = max(min(size.x, size.y), 1.0);
    float2 q = position / minDim;
    // Basis along / across the sweep; noise slightly longer along the sweep makes fingers that reach forward.
    float2 sweep = normalize(float2(corner < 0.5 || corner > 2.5 ? -size.x : size.x,
                                    corner < 1.5 ? size.y : -size.y) + 0.0001);
    float2 acrossDir = float2(-sweep.y, sweep.x);
    float along = dot(q, sweep);
    float across = dot(q, acrossDir);
    float t = progress;

    // Domain warp: a slow vector field bends lobes, fingers and veins together so everything flows one way and
    // the fingers curl instead of pointing.
    float2 w = float2(fbm(q * 1.5 + float2(0.0, t * 0.4), seed, 3),
                      fbm(q * 1.5 + float2(5.2, 1.3 - t * 0.35), seed + 9.0, 3));
    // Ink spreading through wet paper: only low octaves shape the outline, so its curvature stays smooth at full
    // zoom (finer octaves are what read as torn paper).
    float lobes = fbm(q * 1.9 + w * 1.6 + t * 0.3, seed + 21.0, 3);
    float fingers = fbm(float2(along * 1.8, across * 4.5) + w * 2.5 + float2(-t * 0.6, 0.0), seed + 33.0, 2);
    float field = d + warp * taper * (lobes + fingers * 0.6);
    // Rounded fingers on the leading edge only: medium-scale, two octaves, so they bulge rather than point.
    float bulge = fbm(q * 4.0 + w * 2.0 - sweep * t * 0.4, seed + 37.0, 2) + 0.3;
    float leadField = field - warp * taper * 0.7 * bulge;

    // The band breathes: thicker in some lobes, thinner in others (at most 1.19 x band).
    float localBand = band * (0.7 + 0.65 * (fbm(q * 1.2 + w, seed + 47.0, 2) + 0.35));
    float localLead = front + localBand;
    // Screen-space derivatives give a one-pixel edge: crisp like wet ink, never a blur.
    float leadG = leadField - localLead;
    float aheadOfLead = saturate(leadG / max(fwidth(leadG), 1e-5) + 0.5);

    // Marbling: a twice domain-warped fbm whose level sets curl like ink on water, a little finer along the sweep
    // so its contours (the veins) run along the band. Toward the trailing side the threshold rises, so rounded
    // pale openings appear and the last of the ink lingers as soft tendrils.
    float2 w2 = float2(fbm(q * 3.0 + w * 2.0 + t * 0.3, seed + 101.0, 3),
                       fbm(q * 3.0 + w * 2.0 + float2(3.1, -t * 0.25), seed + 113.0, 3));
    float marble = 0.5 + 1.9 * fbm(float2(along * 7.0, across * 5.0) + w2 * 1.8, seed + 61.0, 3);
    float s = (field - front) / max(localBand, 0.0001);
    // A linear ramp across the whole band, so openings appear deep inside it and not only along one coastline.
    float keep = saturate((s + trailReach) / (1.0 + trailReach));
    float threshold = mix(1.02, 0.1, keep);
    float g = marble - threshold;
    float gw = max(fwidth(g), 0.0005);
    // While the notebook swap is still running underneath (solid = 1), the corner blot is solid ink so no stale
    // page shows through. As solid falls to 0 its clearing edge runs out from the corner along the field, so the
    // blot opens the same way the sweep moves instead of fading.
    float clearFrom = mix(solidReach + 0.03, -0.05, solid * solid);
    float heldOuter = solidReach - field;
    float heldInner = field - clearFrom;
    float held = solid > 0.0
        ? saturate(heldOuter / max(fwidth(heldOuter), 1e-5) + 0.5) * saturate(heldInner / max(fwidth(heldInner), 1e-5) + 0.5)
        : 0.0;
    float body = max(saturate(g / gw + 0.5), held) * (1.0 - aheadOfLead);

    float thinning = 1.0 - smoothstep(threshold, threshold + 0.16, marble);
    // Pale veins: a marble contour a little inside the ink, so they follow the same curls as the openings.
    float vein = 1.0 - smoothstep(0.004, 0.016, abs(marble - (threshold + 0.3)));
    float paleVein = vein * 0.6 * smoothstep(-0.1, 0.3, s) * smoothstep(1.0, 0.75, s) * (1.0 - aheadOfLead);

    // Graphite laid with the side of a pencil: grey, not black, with per-pixel grain, a directional tooth that
    // runs a little off the sweep like hatching, and paper specks the graphite skipped.
    // Hashed per device pixel (positions are points at 2x), so the grain doesn't read as 2 px blocks.
    float grain = hash1(floor(position * 2.0), seed) - 0.5;
    float2 hatchDir = normalize(sweep + acrossDir * 0.45);
    float2 hp = float2(dot(position, hatchDir), dot(position, float2(-hatchDir.y, hatchDir.x)));
    float tooth = gnoise(hp * float2(0.09, 0.55), seed + 91.0);
    float skip = smoothstep(0.93, 0.99, hash1(floor(position * 1.5), seed + 7.0));
    float density = fbm(q * 4.0 + w * 2.5, seed + 71.0, 3);
    float3 deep = float3(0.227);       // #3A3A3A
    float3 mid = float3(0.361);        // #5C5C5C
    float3 ink = mix(deep, mid, clamp(0.25 + density * 1.6 + thinning * 0.4, 0.0, 1.0));
    ink += grain * 0.14 + tooth * 0.09;
    ink = mix(ink, float3(0.80, 0.81, 0.83), skip * 0.35);
    float3 pale = float3(0.74, 0.75, 0.765);
    ink = mix(ink, pale, paleVein * 0.85);
    float inkAlpha = 1.0 - paleVein * 0.35;

    // Islands: a few round or oval flecks just ahead of the band, from thresholded low-octave noise.
    // Kept free of the edge's antialiasing so fwidth below doesn't blur the seam where a fleck meets the band.
    float islandZone = smoothstep(localLead + islandReach, localLead + islandReach * 0.2, leadField);
    // Islands shrink with distance from the band rather than fading, so each fleck stays solid ink.
    float blob = fbm(float2(along * 11.0, across * 13.0) + w * 1.5, seed + 83.0, 2);
    float islandG = blob - 0.12 - 0.45 * (1.0 - islandZone);
    float island = saturate(islandG / max(fwidth(islandG), 1e-5) + 0.5) * step(0.001, islandZone);

    float inkCover = saturate((body * inkAlpha + aheadOfLead * island) * inkOpacity);
    float oldCover = aheadOfLead * (1.0 - island * inkOpacity);

    // Ink bleeding into wet paper: a faint grey tint on the old page right at the edge.
    float halo = exp(-max(leadField - localLead, 0.0) / 0.004) * aheadOfLead * 0.03 * inkOpacity;
    half3 oldRGB = old.rgb * half(1.0 - halo);

    half3 rgb = oldRGB * half(oldCover) + half3(ink) * half(inkCover);
    half alpha = old.a * half(oldCover) + half(inkCover);
    return half4(rgb, alpha);
}
