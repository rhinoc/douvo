// Siri 27 wave & 6-dot metaball thinking shaders for Douvo.
// Wave dispersion architecture adapted from Will Suo's Siri27SiriAnimation (MIT License).
// 6-dot metaball thinking SDF & state morphing written cleanly for Douvo's Metal overlay.

#include <metal_stdlib>
using namespace metal;

struct DouvoSiriUniforms {
    float2 resolution;
    float time;
    float activity;
    float isActive;
    float resolved;
    float low;
    float mid;
    float high;
    float wavePhase;
};

struct DouvoSiriThinkingUniforms {
    float2 resolution;
    float time;
    float appear;
    float speed;
    float padding;
};

struct DouvoSiriVertexOut {
    float4 position [[position]];
};

vertex DouvoSiriVertexOut douvoSiriFullscreenVertex(uint vertexID [[vertex_id]]) {
    DouvoSiriVertexOut out;
    float2 position = vertexID == 0 ? float2(-1.0, -1.0)
        : vertexID == 1 ? float2(3.0, -1.0)
        : float2(-1.0, 3.0);
    out.position = float4(position, 0.0, 1.0);
    return out;
}

constant float DOUVO_PI = 3.14159265359;
constant float DOUVO_TWO_PI = 6.28318530718;
constant float DOUVO_AMPLITUDE = 0.34;
constant float DOUVO_FREQ = 1.15;
constant float DOUVO_ABERR_FREQ = 1.02;
constant float DOUVO_WAVE_SCALE = 0.68;
constant float DOUVO_ABERRATION = 2.85;
constant float DOUVO_THICKNESS = 2.8;
constant float DOUVO_INTENSITY = 2.25;
constant float DOUVO_FALLOFF = 1.32;
constant float DOUVO_EDGE_ENVELOPE = 0.86;
constant float DOUVO_EDGE_MASK = 0.38;
constant float DOUVO_BAND_FILL = 34000.0;
constant float DOUVO_BAND_THICK = 0.082;
constant float DOUVO_SOFTNESS = 2.4;
constant float DOUVO_UNRES_SCALE = 0.12;
constant float DOUVO_MID_ABERRATION = 1.15;
constant float DOUVO_MID_ABERRATION_AMPLITUDE = 0.075;
constant float DOUVO_MID_SOFTNESS = 0.55;
constant float DOUVO_HIGH_ABERRATION = 0.72;
constant float DOUVO_HIGH_ABERRATION_AMPLITUDE = 0.065;
constant float DOUVO_LOW_AMPLITUDE = 9.5;
constant float DOUVO_LOW_INTENSITY = 2.1;

inline float3 douvoWaveSpectral4(int sample) {
    float x = float(sample);
    return clamp(
        float3(abs(x - 3.0) - 1.0, 2.0 - abs(x - 2.0), 2.0 - abs(x - 4.0)),
        float3(0.0),
        float3(1.0)
    );
}

inline float douvoSmoothMin(float a, float b, float k) {
    float safeK = max(k, 1e-4);
    float h = clamp(0.5 + 0.5 * (b - a) / safeK, 0.0, 1.0);
    return mix(b, a, h) - safeK * h * (1.0 - h);
}

float4 douvoWaveMain(
    float2 fragCoord,
    constant DouvoSiriUniforms &u
) {
    float2 r = u.resolution.xy;
    float aspect = r.x / max(r.y, 1.0);
    float2 p = (fragCoord + 0.5) * 2.0 / r - 1.0;
    p.x *= aspect;
    float yScreen = p.y;
    p /= DOUVO_WAVE_SCALE;

    float resolved = clamp(u.resolved, 0.0, 1.0);
    float energy = clamp(u.activity, 0.0, 1.0);
    float activeMix = clamp(u.isActive, 0.0, 1.0);
    float time = u.time;

    // Blend real 3-band voice energy with a subtle organic carrier so sustained
    // vowels remain fluid and quiet pauses retain a refined living breath.
    float idleCarrierLow = 0.16 + 0.10 * sin(time * 1.1) * sin(time * 0.43 + 0.8);
    float idleCarrierMid = 0.12 + 0.08 * sin(time * 1.8 + 1.9) * sin(time * 0.57);
    float idleCarrierHigh = 0.08 + 0.06 * sin(time * 2.7 + 3.4) * sin(time * 0.73 + 1.2);

    float low = clamp(u.low * 0.88 + idleCarrierLow * mix(0.65, 0.35, activeMix), 0.0, 1.2);
    float mid = clamp(u.mid * 0.90 + idleCarrierMid * mix(0.55, 0.30, activeMix), 0.0, 1.2);
    float high = clamp(u.high * 0.92 + idleCarrierHigh * mix(0.45, 0.25, activeMix), 0.0, 1.2);

    float drift = u.wavePhase;
    float xN = p.x / max(aspect, 1.0);
    float env = cos(DOUVO_PI * 0.5 * min(abs(DOUVO_EDGE_ENVELOPE * xN), 1.0));
    env *= env;

    // Smooth transition from a quiet white horizon beam (resolved ~ 0.18)
    // to full multi-spectral prismatic voice waves (resolved -> 1.0).
    float colorReveal = smoothstep(0.18, 0.92, resolved);
    float waveOpen = smoothstep(0.05, 0.85, resolved);

    float baseAmp = DOUVO_AMPLITUDE * mix(0.18, 1.22, mix(0.25, 1.0, energy) * waveOpen);
    float a1 = baseAmp + 0.01 * low * DOUVO_LOW_AMPLITUDE * waveOpen;
    float a2 = a1
        + (mid * DOUVO_MID_ABERRATION_AMPLITUDE + high * DOUVO_HIGH_ABERRATION_AMPLITUDE) * waveOpen;

    float aberration = (DOUVO_ABERRATION * mix(0.12, 1.0, colorReveal)
        + mid * DOUVO_MID_ABERRATION * colorReveal
        + high * DOUVO_HIGH_ABERRATION * colorReveal);

    float thickness = mix(0.055, 0.01 * DOUVO_THICKNESS, waveOpen);
    float intensity = mix(
        0.032,
        0.01 * (DOUVO_INTENSITY + low * DOUVO_LOW_INTENSITY) * mix(0.62, 1.15, energy),
        waveOpen
    );
    float softness = 0.01 * mix(1.3, max(0.2, DOUVO_SOFTNESS + mid * DOUVO_MID_SOFTNESS), waveOpen);

    // Subtle secondary harmonic adds natural vocal richness during active speech.
    float harmonic = 0.18 * high * waveOpen * sin(p.x * (DOUVO_FREQ * 2.15) - drift * 1.35);
    float yMain = (a1 * sin(p.x * DOUVO_FREQ + drift) + harmonic) * env;

    float3 numerator = float3(0.0);
    float3 denominator = float3(0.0);
    float bandFillThickness = max(DOUVO_BAND_THICK, 1e-4);
    float bandAmount = 1e-4 * DOUVO_BAND_FILL * intensity * mix(0.25, 1.0, colorReveal);

    for (int sample = 0; sample < 4; sample++) {
        // When idle (low colorReveal), layers converge to a cool pearlescent white horizon.
        float3 idleTint = mix(float3(0.92, 0.96, 1.0), float3(0.76, 0.88, 1.0), float(sample) / 3.0);
        float3 hue = mix(idleTint, douvoWaveSpectral4(sample), colorReveal);
        denominator += hue;

        float chroma = mix(-aberration, aberration, float(sample) / 3.0);
        float yLayer = a2 * env * sin(p.x * DOUVO_ABERR_FREQ + drift + chroma);
        float distance = abs(p.y - yLayer);

        float line = intensity / (
            sqrt(distance * distance + softness * softness) + thickness
        );

        float lowBand = min(yMain, yLayer);
        float highBand = max(yMain, yLayer);
        float bandDistance = max(0.0, max(p.y - highBand, lowBand - p.y));
        float band = bandAmount / (bandDistance + bandFillThickness);

        numerator += hue * (line + band);
    }

    float3 color = numerator / max(denominator, float3(0.001));

    // Bright optical intersection core along the main carrier wave.
    float mainDistance = abs(p.y - yMain);
    float coreBoost = mix(0.68, 0.56 + 0.30 * energy, waveOpen);
    color += coreBoost * intensity / (
        sqrt(mainDistance * mainDistance + softness * softness) + thickness
    );

    // Subtle pearlescent center horizon gleam when waiting quietly for speech.
    float idleHorizon = (1.0 - colorReveal) * exp(-abs(p.y) * 5.8) * exp(-xN * xN * 2.4);
    color += float3(0.32, 0.37, 0.44) * idleHorizon;

    // Contrast shaping that preserves luminous white-hot intersections.
    color = pow(max(color, float3(0.0)), float3(1.38));

    float edgeT = clamp((abs(yScreen) - 1.0) / (-DOUVO_EDGE_MASK), 0.0, 1.0);
    float edge = edgeT * edgeT * (3.0 - 2.0 * edgeT);
    float gaussian = exp(-pow(xN * DOUVO_FALLOFF, 2.0));
    color *= edge * gaussian;

    color = min(color, float3(1.0));
    float brightness = max(max(color.r, color.g), color.b);
    float alpha = clamp(brightness, 0.0, 1.0);
    return float4(color, alpha);
}

// ---------------------------------------------------------------------------
// 6-Dot Liquid Metaball Thinking Orb (new Siri Thinking aesthetic)
// Smoothly blooms 1 core -> 3 coalescing lobes -> 6 orbiting breathing pearls
// with periodic liquid pair-kisses and a delicate prismatic outer halo.
// ---------------------------------------------------------------------------
inline float douvoThinkingMetaballField(
    float2 p,
    float2 offset,
    thread const float2 (&centers)[6],
    thread const float (&radii)[6],
    float pairBlend,
    float ringBlend
) {
    float field = 1e6;
    for (int pair = 0; pair < 3; pair++) {
        int i0 = pair * 2;
        int i1 = i0 + 1;
        float d0 = length(p + offset - centers[i0]) - radii[i0];
        float d1 = length(p + offset - centers[i1]) - radii[i1];
        float pairDist = douvoSmoothMin(d0, d1, pairBlend);
        field = (pair == 0) ? pairDist : douvoSmoothMin(field, pairDist, ringBlend);
    }
    return field;
}

float4 douvoThinkingMain(
    float2 fragCoord,
    constant DouvoSiriThinkingUniforms &u
) {
    float2 r = u.resolution.xy;
    float minDim = max(min(r.x, r.y), 1.0);
    // Normalized centered coordinates where [-1, 1] fits the inscribed circle.
    float2 p = (fragCoord + 0.5 - 0.5 * r) / (0.5 * minDim);

    float t = u.time * max(u.speed, 0.0);
    float appear = clamp(u.appear, 0.0, 1.0);
    float appearEase = appear * appear * (3.0 - 2.0 * appear);

    // Periodic liquid choreography (4.6s cycle):
    // mostly 6 distinct breathing pearls, briefly kissing into 3 lobes and re-splitting.
    float cyclePhase = fract(t / 4.6);
    float kissWindow = smoothstep(0.60, 0.74, cyclePhase) * (1.0 - smoothstep(0.78, 0.94, cyclePhase));
    // Smooth angular split within each of the 3 pairs:
    // full spread = pi/3 (uniform 6-dot ring); during kiss shrinks toward 0 (3 lobes).
    float pairSplitFactor = appearEase * (1.0 - 0.86 * kissWindow);
    float halfPairAngle = (DOUVO_PI / 6.0) * pairSplitFactor;

    // Ring radius blooms smoothly from 0 (single center pearl) to 0.44,
    // pulsing slightly inward during the 3-lobe kiss for conservation of visual mass.
    float baseRingRadius = 0.44 * appearEase * (1.0 - 0.10 * kissWindow);
    float baseRotation = t * 1.18 + 0.35 * sin(t * 0.72);

    float2 centers[6];
    float radii[6];

    for (int pair = 0; pair < 3; pair++) {
        float pairCenterAngle = float(pair) * (DOUVO_TWO_PI / 3.0) + baseRotation;
        for (int side = 0; side < 2; side++) {
            int idx = pair * 2 + side;
            float signDir = (side == 0) ? -1.0 : 1.0;
            float angle = pairCenterAngle + signDir * halfPairAngle;

            // Traveling staggered breathing wave around the 6 pearls.
            float pulsePhase = t * 2.55 - float(idx) * (DOUVO_TWO_PI / 6.0);
            float breath = 0.5 + 0.5 * sin(pulsePhase);
            float breathEased = breath * breath * (3.0 - 2.0 * breath);

            // Slightly larger radius when merged into 1 or 3 lobes so brightness stays balanced.
            float mergeBoost = 1.0 + 0.24 * (1.0 - appearEase) + 0.16 * kissWindow;
            float radius = mix(0.086, 0.164, breathEased) * mergeBoost;
            float radialBreath = baseRingRadius * (1.0 + 0.045 * (breathEased - 0.5));

            centers[idx] = float2(cos(angle), sin(angle)) * radialBreath;
            radii[idx] = radius;
        }
    }

    // Viscosity smoothly tightens when dots separate and stretches liquid bridges on morph.
    float pairBlend = mix(0.24, 0.135, pairSplitFactor);
    float ringBlend = mix(0.22, 0.085, appearEase);

    // Subtle radial prismatic micro-dispersion on the outer glow edge.
    float distFromCenter = length(p);
    float2 radialDir = distFromCenter > 1e-4 ? (p / distFromCenter) : float2(0.0);
    float chromaShift = 0.016 * appearEase;

    float dR = douvoThinkingMetaballField(p, radialDir * chromaShift, centers, radii, pairBlend, ringBlend);
    float dG = douvoThinkingMetaballField(p, float2(0.0), centers, radii, pairBlend, ringBlend);
    float dB = douvoThinkingMetaballField(p, -radialDir * chromaShift, centers, radii, pairBlend, ringBlend);

    // Crisp luminous white-hot core + soft inverse-power optical bloom.
    float aa = max(2.2 / minDim, 0.012);
    float coreR = 1.0 - smoothstep(-aa, aa * 1.4, dR);
    float coreG = 1.0 - smoothstep(-aa, aa * 1.4, dG);
    float coreB = 1.0 - smoothstep(-aa, aa * 1.4, dB);
    float3 core = float3(coreR, coreG, coreB);

    float glowR = 0.036 / (pow(max(dR, 0.0) + 0.068, 1.65));
    float glowG = 0.036 / (pow(max(dG, 0.0) + 0.068, 1.65));
    float glowB = 0.038 / (pow(max(dB, 0.0) + 0.068, 1.65));
    float3 glow = float3(glowR, glowG, glowB) * float3(0.95, 0.98, 1.06);

    // Soft ambient halo inside the circular pill, cleanly attenuated before the rim.
    float rimMask = 1.0 - smoothstep(0.76, 0.98, distFromCenter);
    float3 color = (core * 0.96 + glow * 0.42) * rimMask;

    // Gentle highlight compression so cores stay crisp without harsh clipping.
    color = color / (1.0 + 0.18 * color);
    color = clamp(color, 0.0, 1.0);

    float alpha = clamp(max(max(color.r, color.g), color.b), 0.0, 1.0);
    return float4(color, alpha);
}

fragment float4 douvoSiriWaveFragment(
    DouvoSiriVertexOut in [[stage_in]],
    constant DouvoSiriUniforms &uniforms [[buffer(0)]]
) {
    float2 fragCoord = float2(in.position.x, uniforms.resolution.y - in.position.y);
    return douvoWaveMain(fragCoord, uniforms);
}

fragment float4 douvoSiriThinkingFragment(
    DouvoSiriVertexOut in [[stage_in]],
    constant DouvoSiriThinkingUniforms &uniforms [[buffer(0)]]
) {
    float2 fragCoord = float2(in.position.x, uniforms.resolution.y - in.position.y);
    return douvoThinkingMain(fragCoord, uniforms);
}
