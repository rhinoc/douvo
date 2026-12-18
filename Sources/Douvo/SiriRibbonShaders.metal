// Siri 27 wave & 6-dot metaball thinking shaders for Douvo.
// Wave dispersion architecture adapted from Will Suo's Siri27SiriAnimation (MIT License).
// 6-dot metaball thinking SDF & state morphing written cleanly for Douvo's Metal overlay.

#include <metal_stdlib>
using namespace metal;

struct DouvoSiriUniforms {
    float2 resolution;
    float wavePhase;
    float colorReveal;
    float a1;
    float a2;
    float aberration;
    float thickness;
    float intensity;
    float softnessSq;
    float bandAmount;
    float harmonicAmp;
    float coreBoost;
    float aspect;
    float invMaxAspect;
    float padding;
};

struct DouvoSiriThinkingUniforms {
    float2 resolution;
    float pairBlend;
    float ringBlend;
    float2 centers[6];
    float radii[6];
    float chromaShift;
    float aa;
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
constant float DOUVO_FREQ = 1.15;
constant float DOUVO_ABERR_FREQ = 1.02;
constant float DOUVO_WAVE_SCALE = 0.68;
constant float DOUVO_FALLOFF = 1.32;
constant float DOUVO_EDGE_ENVELOPE = 0.86;
constant float DOUVO_EDGE_MASK = 0.38;
constant float DOUVO_BAND_THICK = 0.082;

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
    float2 p = (fragCoord + 0.5) * 2.0 / r - 1.0;
    p.x *= u.aspect;
    float yScreen = p.y;
    p /= DOUVO_WAVE_SCALE;

    float drift = u.wavePhase;
    float colorReveal = u.colorReveal;
    float xN = p.x * u.invMaxAspect;
    float env = cos(DOUVO_PI * 0.5 * min(abs(DOUVO_EDGE_ENVELOPE * xN), 1.0));
    env *= env;

    // Subtle secondary harmonic adds natural vocal richness during active speech.
    float harmonic = u.harmonicAmp * sin(p.x * (DOUVO_FREQ * 2.15) - drift * 1.35);
    float yMain = (u.a1 * sin(p.x * DOUVO_FREQ + drift) + harmonic) * env;

    float3 numerator = float3(0.0);
    float3 denominator = float3(0.0);
    float bandFillThickness = max(DOUVO_BAND_THICK, 1e-4);

    for (int sample = 0; sample < 4; sample++) {
        // When idle (low colorReveal), layers converge to a cool pearlescent white horizon.
        float sampleFrac = float(sample) * (1.0 / 3.0);
        float3 idleTint = mix(float3(0.92, 0.96, 1.0), float3(0.76, 0.88, 1.0), sampleFrac);
        float3 hue = mix(idleTint, douvoWaveSpectral4(sample), colorReveal);
        denominator += hue;

        float chroma = mix(-u.aberration, u.aberration, sampleFrac);
        float yLayer = u.a2 * env * sin(p.x * DOUVO_ABERR_FREQ + drift + chroma);
        float distance = abs(p.y - yLayer);

        float line = u.intensity / (
            sqrt(distance * distance + u.softnessSq) + u.thickness
        );

        float lowBand = min(yMain, yLayer);
        float highBand = max(yMain, yLayer);
        float bandDistance = max(0.0, max(p.y - highBand, lowBand - p.y));
        float band = u.bandAmount / (bandDistance + bandFillThickness);

        numerator += hue * (line + band);
    }

    float3 color = numerator / max(denominator, float3(0.001));

    // Bright optical intersection core along the main carrier wave.
    float mainDistance = abs(p.y - yMain);
    color += u.coreBoost * u.intensity / (
        sqrt(mainDistance * mainDistance + u.softnessSq) + u.thickness
    );

    // Subtle pearlescent center horizon gleam when waiting quietly for speech.
    float idleHorizon = (1.0 - colorReveal) * exp(-abs(p.y) * 5.8) * exp(-xN * xN * 2.4);
    color += float3(0.32, 0.37, 0.44) * idleHorizon;

    // Contrast shaping that preserves luminous white-hot intersections.
    color = pow(max(color, float3(0.0)), float3(1.38));

    float edgeT = clamp((abs(yScreen) - 1.0) / (-DOUVO_EDGE_MASK), 0.0, 1.0);
    float edge = edgeT * edgeT * (3.0 - 2.0 * edgeT);
    float xFalloff = xN * DOUVO_FALLOFF;
    float gaussian = exp(-(xFalloff * xFalloff));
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
    constant DouvoSiriThinkingUniforms &u
) {
    float2 q = p + offset;
    float field = 1e6;
    for (int pair = 0; pair < 3; pair++) {
        int i0 = pair * 2;
        int i1 = i0 + 1;
        float d0 = length(q - u.centers[i0]) - u.radii[i0];
        float d1 = length(q - u.centers[i1]) - u.radii[i1];
        float pairDist = douvoSmoothMin(d0, d1, u.pairBlend);
        field = (pair == 0) ? pairDist : douvoSmoothMin(field, pairDist, u.ringBlend);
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

    float distFromCenter = length(p);
    if (distFromCenter > 0.99) {
        return float4(0.0);
    }

    // Subtle radial prismatic micro-dispersion on the outer glow edge.
    float2 radialDir = distFromCenter > 1e-4 ? (p / distFromCenter) : float2(0.0);
    float2 chromaOffset = radialDir * u.chromaShift;

    float dR = douvoThinkingMetaballField(p, chromaOffset, u);
    float dG = douvoThinkingMetaballField(p, float2(0.0), u);
    float dB = douvoThinkingMetaballField(p, -chromaOffset, u);

    // Crisp luminous white-hot core + soft inverse-power optical bloom.
    float aa = u.aa;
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
