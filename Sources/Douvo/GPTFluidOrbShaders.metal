#include <metal_stdlib>
using namespace metal;

// Procedural watercolor sky-cloud fluid shader for Douvo's GPT overlay style.
// Smooth quintic gradient FBM + sweeping cumulus horizon + 3-band audio reactivity.

struct DouvoGPTUniforms {
    float2 resolution;
    float2 flow1;
    float2 flow2;
    float time;
    float phase;
    float activity;
    float lowBand;
    float midBand;
    float highBand;
    float isActive;
    float isThinking;
    float rotCos;
    float rotSin;
};

struct DouvoGPTVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex DouvoGPTVertexOut douvoGPTFullscreenVertex(uint vertexID [[vertex_id]]) {
    const float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    DouvoGPTVertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    out.uv = positions[vertexID] * 0.5 + 0.5;
    out.uv.y = 1.0 - out.uv.y;
    return out;
}

static float2 douvoGPTGradHash(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return -1.0 + 2.0 * fract((p3.xx + p3.yz) * p3.zy);
}

static float douvoGPTPerlin(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = dot(douvoGPTGradHash(i + float2(0.0, 0.0)), f - float2(0.0, 0.0));
    float b = dot(douvoGPTGradHash(i + float2(1.0, 0.0)), f - float2(1.0, 0.0));
    float c = dot(douvoGPTGradHash(i + float2(0.0, 1.0)), f - float2(0.0, 1.0));
    float d = dot(douvoGPTGradHash(i + float2(1.0, 1.0)), f - float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 0.5 + 0.5;
}

static float douvoGPTWarpFBM(float2 p) {
    float value = 0.0;
    float amplitude = 0.5714286;
    float2x2 rot = float2x2(0.80, 0.60, -0.60, 0.80);
    for (int octave = 0; octave < 3; ++octave) {
        value += amplitude * douvoGPTPerlin(p);
        p = rot * p * 1.98 + float2(13.7, 29.3);
        amplitude *= 0.5;
    }
    return value;
}

static float douvoGPTCloudFBM(float2 p) {
    float value = 0.0;
    float amplitude = 0.535;
    float2x2 rot = float2x2(0.80, 0.60, -0.60, 0.80);
    for (int octave = 0; octave < 4; ++octave) {
        value += amplitude * douvoGPTPerlin(p);
        p = rot * p * 1.98 + float2(13.7, 29.3);
        amplitude *= 0.5;
    }
    return value;
}

static float douvoGPTWatercolorGrain(float2 p) {
    return (douvoGPTPerlin(p * 18.0) - 0.5) * 0.055
         + (douvoGPTPerlin(p * 42.0) - 0.5) * 0.025;
}

fragment float4 douvoGPTOrbFragment(
    DouvoGPTVertexOut in [[stage_in]],
    constant DouvoGPTUniforms &uniforms [[buffer(0)]]
) {
    float2 resolution = max(uniforms.resolution, float2(1.0));
    float aspect = max(resolution.x / resolution.y, 0.5);
    float2 uv = in.uv;
    float act = clamp(uniforms.activity, 0.0, 1.0);
    float ph = uniforms.phase;
    float thinking = clamp(uniforms.isThinking, 0.0, 1.0);

    float2 p = (uv - 0.5) * float2(min(aspect, 2.6), 1.0);

    // Gentle orbital sway in Thinking mode; calm horizon drift when listening/speaking.
    float cR = uniforms.rotCos;
    float sR = uniforms.rotSin;
    float2 pr = float2(p.x * cR - p.y * sR, p.x * sR + p.y * cR);

    // Subtle spherical-lens UV wrap near edges so clouds curve softly around the orb/capsule.
    float2 normP = p / float2(max(1.0, aspect * 0.5), 1.0);
    float r2 = dot(normP, normP);
    float2 lensP = pr * (1.0 + 0.14 * r2);

    // Dual parallax cloud strata with gentle domain warp for sweeping cumulus billows.
    float2 flow1 = uniforms.flow1;
    float2 flow2 = uniforms.flow2;

    float2 sampleP = lensP * 1.15 + flow1;
    float2 warp = float2(
        douvoGPTWarpFBM(sampleP * 0.85 + flow2) - 0.5,
        douvoGPTWarpFBM(sampleP * 0.85 + float2(4.1, 2.7) - flow1 * 0.7) - 0.5
    );
    float baseCloud = douvoGPTCloudFBM(sampleP + warp * (0.85 + 0.35 * act));
    float puffCloud = douvoGPTCloudFBM(lensP * 1.95 + warp * 0.55 - flow1 * 1.4);

    // Voice-driven billowing horizon crest (low lifts swell, mid drives horizontal ripple).
    float speakWave = (0.04 + 0.17 * act + 0.07 * uniforms.lowBand) * sin(pr.x * 2.4 - ph * 1.45)
                    + (0.02 + 0.07 * uniforms.midBand) * cos(pr.x * 4.2 + ph * 1.1);
    float thinkWave = 0.08 * sin(pr.x * 2.8 + ph * 1.15);
    float voiceWave = mix(speakWave, thinkWave, thinking);

    float horizonY = -0.10 - 0.08 * act + voiceWave + (baseCloud - 0.5) * (0.58 + 0.24 * act);
    float distFromHorizon = pr.y - horizonY;

    float grain = douvoGPTWatercolorGrain(lensP + warp * 0.25);

    float skyMask = 1.0 - smoothstep(-0.34, 0.26, distFromHorizon + grain);
    float crestMask = smoothstep(-0.22, 0.08, distFromHorizon + (puffCloud - 0.5) * 0.28 + grain)
                    * (1.0 - smoothstep(0.18, 0.72, distFromHorizon));
    float underMask = smoothstep(0.14, 0.62, pr.y + (baseCloud - 0.5) * 0.25);

    // Clear azure-cobalt sky palette tuned for crisp contrast on dark macOS desktops.
    float3 zenithCobalt = float3(0.16, 0.34, 0.94);
    float3 midAzure     = float3(0.32, 0.58, 0.99);
    float3 mistBlue     = float3(0.58, 0.76, 1.00);
    float3 sunlitWhite  = float3(0.96, 0.985, 1.00);

    float3 skyCol = mix(midAzure, zenithCobalt, smoothstep(-0.50, -0.02, -pr.y + (baseCloud - 0.5) * 0.25));
    float3 cloudCol = mix(sunlitWhite, mistBlue, underMask * (0.78 - 0.18 * act));
    cloudCol = mix(cloudCol, sunlitWhite, clamp(crestMask * (0.62 + 0.32 * act + 0.15 * uniforms.highBand), 0.0, 1.0));
    float3 color = mix(cloudCol, skyCol, skyMask);
    color = mix(color, sunlitWhite, clamp(puffCloud * act * 0.16, 0.0, 0.22));

    float alpha = 0.96;
    return float4(color * alpha, alpha);
}
