#include <metal_stdlib>
using namespace metal;

// MARK: - Helpers

static inline int reflectCoord(int coord, int limit) {
    if (limit <= 1) return 0;
    if (coord < 0) coord = -coord;
    if (coord >= limit) coord = 2 * limit - 1 - coord;
    return clamp(coord, 0, limit - 1);
}

static inline float4 sampleReflect(texture2d<float, access::read> tex, int x, int y) {
    int w = int(tex.get_width());
    int h = int(tex.get_height());
    return tex.read(uint2(reflectCoord(x, w), reflectCoord(y, h)));
}

// MARK: - Uniform Structs (1:1 layout match with Swift)

struct VAEDeblockUniforms {
    float strength;
    float threshold;
    int phaseX;
    int phaseY;
};

struct VAEFringeUniforms {
    float strength;
    float edgeSensitivity;
    float chromaThreshold;
    float _pad;
};

struct VAEGuidedUniforms {
    float strength;
    float epsilon;
    int radius;
    float _pad;
};

struct AIGrainChromaUniforms {
    float strength;
    float sigmaSpatial;
    float sigmaLuma;
    int radius;
};

struct AIGrainLumaUniforms {
    float strength;
    float filterH;
    float shadowBoost;
    float textureRetention;
};

struct HighFreqUniforms {
    float strength;
    float deringStrength;
    float edgeProtection;
    float fineScaleWeight;
    float detailRestore;
    float _pad0;
    float _pad1;
    float _pad2;
};

struct DiffMapUniforms {
    float amplification;
    float _pad0;
    float _pad1;
    float _pad2;
};

// MARK: - 1. Color Space Conversions (Exact BT.709 Full-Range)

kernel void rgbaToYCbCr(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    float4 rgba = inTex.read(gid);
    float y  = 0.2126f * rgba.r + 0.7152f * rgba.g + 0.0722f * rgba.b;
    float cb = (rgba.b - y) / 1.8556f;
    float cr = (rgba.r - y) / 1.5748f;
    outTex.write(float4(y, cb, cr, rgba.a), gid);
}

kernel void yCbCrToRGBA(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    float4 ycc = inTex.read(gid);
    float y  = clamp(ycc.x, 0.0f, 1.0f);
    float cb = clamp(ycc.y, -0.5f, 0.5f);
    float cr = clamp(ycc.z, -0.5f, 0.5f);

    float r = y + 1.5748f * cr;
    float g = y - 0.18732427f * cb - 0.46812427f * cr;
    float b = y + 1.8556f * cb;

    outTex.write(float4(clamp(r, 0.0f, 1.0f),
                        clamp(g, 0.0f, 1.0f),
                        clamp(b, 0.0f, 1.0f),
                        ycc.w), gid);
}

// MARK: - 2A. VAE 8x8 Latent-Block Adaptive Deblocking (Gather-Only, Race-Free)

static inline float3 computeSeamDelta(float4 p1, float4 p0, float4 q0, float4 q1,
                                      float strength, float threshold) {
    float step = abs(q0.x - p0.x) + 0.5f * (abs(q0.y - p0.y) + abs(q0.z - p0.z));
    float inner = abs(p0.x - p1.x) + abs(q1.x - q0.x);
    if (step >= threshold || inner >= threshold * 1.45f || step <= 1e-4f) {
        return float3(0.0f);
    }
    float w = strength * (1.0f - step / max(threshold, 1e-4f));
    float dY  = 0.25f * (q0.x - p0.x) * w;
    float dCb = 0.32f * (q0.y - p0.y) * w;
    float dCr = 0.32f * (q0.z - p0.z) * w;
    return float3(dY, dCb, dCr);
}

kernel void vaeDeblock8x8Horizontal(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant VAEDeblockUniforms&    u      [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int w = int(outTex.get_width());
    int h = int(outTex.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    int x = int(gid.x);
    int y = int(gid.y);
    float4 cur = inTex.read(gid);

    int modX = ((x - u.phaseX) % 8 + 8) % 8;
    float3 delta = float3(0.0f);

    if (modX == 0 && x >= 2 && x + 1 < w) {
        // Right side of seam (q0)
        float4 p1 = inTex.read(uint2(x - 2, y));
        float4 p0 = inTex.read(uint2(x - 1, y));
        float4 q0 = cur;
        float4 q1 = inTex.read(uint2(x + 1, y));
        delta = -computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold);
    } else if (modX == 7 && x >= 1 && x + 2 < w) {
        // Left side of seam (p0)
        float4 p1 = inTex.read(uint2(x - 1, y));
        float4 p0 = cur;
        float4 q0 = inTex.read(uint2(x + 1, y));
        float4 q1 = inTex.read(uint2(x + 2, y));
        delta = computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold);
    } else if (modX == 1 && x >= 3) {
        // Second pixel right of seam (q1)
        float4 p1 = inTex.read(uint2(x - 3, y));
        float4 p0 = inTex.read(uint2(x - 2, y));
        float4 q0 = inTex.read(uint2(x - 1, y));
        float4 q1 = cur;
        delta = -computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold) * float3(0.35f, 0.25f, 0.25f);
    } else if (modX == 6 && x + 3 < w) {
        // Second pixel left of seam (p1)
        float4 p1 = cur;
        float4 p0 = inTex.read(uint2(x + 1, y));
        float4 q0 = inTex.read(uint2(x + 2, y));
        float4 q1 = inTex.read(uint2(x + 3, y));
        delta = computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold) * float3(0.35f, 0.25f, 0.25f);
    }

    outTex.write(float4(cur.xyz + delta, cur.w), gid);
}

kernel void vaeDeblock8x8Vertical(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant VAEDeblockUniforms&    u      [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    int w = int(outTex.get_width());
    int h = int(outTex.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    int x = int(gid.x);
    int y = int(gid.y);
    float4 cur = inTex.read(gid);

    int modY = ((y - u.phaseY) % 8 + 8) % 8;
    float3 delta = float3(0.0f);

    if (modY == 0 && y >= 2 && y + 1 < h) {
        float4 p1 = inTex.read(uint2(x, y - 2));
        float4 p0 = inTex.read(uint2(x, y - 1));
        float4 q0 = cur;
        float4 q1 = inTex.read(uint2(x, y + 1));
        delta = -computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold);
    } else if (modY == 7 && y >= 1 && y + 2 < h) {
        float4 p1 = inTex.read(uint2(x, y - 1));
        float4 p0 = cur;
        float4 q0 = inTex.read(uint2(x, y + 1));
        float4 q1 = inTex.read(uint2(x, y + 2));
        delta = computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold);
    } else if (modY == 1 && y >= 3) {
        float4 p1 = inTex.read(uint2(x, y - 3));
        float4 p0 = inTex.read(uint2(x, y - 2));
        float4 q0 = inTex.read(uint2(x, y - 1));
        float4 q1 = cur;
        delta = -computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold) * float3(0.35f, 0.25f, 0.25f);
    } else if (modY == 6 && y + 3 < h) {
        float4 p1 = cur;
        float4 p0 = inTex.read(uint2(x, y + 1));
        float4 q0 = inTex.read(uint2(x, y + 2));
        float4 q1 = inTex.read(uint2(x, y + 3));
        delta = computeSeamDelta(p1, p0, q0, q1, u.strength, u.threshold) * float3(0.35f, 0.25f, 0.25f);
    }

    outTex.write(float4(cur.xyz + delta, cur.w), gid);
}

// MARK: - 2B. VAE Chroma Fringe & Color-Bleed Neutralizer

kernel void vaeChromaFringeRemove(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant VAEFringeUniforms&     u      [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    int x = int(gid.x);
    int y = int(gid.y);
    float4 cur = inTex.read(gid);

    // Measure local luminance contrast around pixel (fringes occur at high-contrast edges)
    float lL = sampleReflect(inTex, x - 1, y).x;
    float lR = sampleReflect(inTex, x + 1, y).x;
    float lU = sampleReflect(inTex, x, y - 1).x;
    float lD = sampleReflect(inTex, x, y + 1).x;
    float lumaGrad = sqrt((lR - lL) * (lR - lL) + (lD - lU) * (lD - lU));

    float edgeMask = smoothstep(0.03f, max(0.04f, 0.24f - 0.14f * u.edgeSensitivity), lumaGrad);
    if (edgeMask <= 1e-4f || u.strength <= 1e-4f) {
        outTex.write(cur, gid);
        return;
    }

    // Gather edge-aligned neighborhood chroma statistics (preferring lower-chroma & same-side luma)
    float sumCb = 0.0f, sumCr = 0.0f, wSum = 0.0f;
    float minSat = 10.0f;
    float2 calmChroma = cur.yz;

    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            float4 n = sampleReflect(inTex, x + dx, y + dy);
            float dY = abs(n.x - cur.x);
            float sat = length(n.yz);
            // Weight pixels with matching luminance AND lower spurious saturation higher
            float wt = exp(-float(dx * dx + dy * dy) / 6.0f)
                     * exp(-(dY * dY) / 0.008f)
                     / (1.0f + sat * 4.0f);
            sumCb += n.y * wt;
            sumCr += n.z * wt;
            wSum += wt;

            if (dY < 0.09f && sat < minSat) {
                minSat = sat;
                calmChroma = n.yz;
            }
        }
    }

    float2 avgChroma = float2(sumCb, sumCr) / max(wSum, 1e-5f);
    float2 targetChroma = mix(avgChroma, calmChroma, 0.35f);

    // Only neutralize anomalous chromatic overshoot relative to local consensus
    float fringeDiff = length(cur.yz - targetChroma);
    float fringeGate = smoothstep(u.chromaThreshold * 0.4f, max(u.chromaThreshold, 0.015f), fringeDiff);

    float blend = clamp(u.strength * edgeMask * fringeGate, 0.0f, 0.95f);
    float2 cleanChroma = mix(cur.yz, targetChroma, blend);

    outTex.write(float4(cur.x, cleanChroma.x, cleanChroma.y, cur.w), gid);
}

// MARK: - 2C. VAE Guided Micro-Squiggle Smoothing (Edge-Preserving He Guided Filter)

kernel void vaeGuidedMicroSmooth(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant VAEGuidedUniforms&     u      [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    int x = int(gid.x);
    int y = int(gid.y);
    float4 cur = inTex.read(gid);

    int r = clamp(u.radius, 1, 4);
    float3 mean = float3(0.0f);
    float meanY2 = 0.0f;
    float count = 0.0f;

    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            float3 s = sampleReflect(inTex, x + dx, y + dy).xyz;
            mean += s;
            meanY2 += s.x * s.x;
            count += 1.0f;
        }
    }

    mean /= count;
    float varY = max(0.0f, meanY2 / count - mean.x * mean.x);

    // Guided filter linear coefficient a = var / (var + eps)
    // Low variance (flat / VAE worms) -> a -> 0 (smooth toward mean)
    // High variance (real edges) -> a -> 1 (preserve original)
    float a = varY / (varY + max(u.epsilon, 1e-6f));
    float3 guided = a * cur.xyz + (1.0f - a) * mean;

    float3 blended = mix(cur.xyz, guided, clamp(u.strength, 0.0f, 1.0f));
    outTex.write(float4(blended, cur.w), gid);
}

// MARK: - 3A. AI Grain Removal — Luma-Guided Chroma Joint Bilateral

kernel void aiGrainChromaJointBilateral(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant AIGrainChromaUniforms& u      [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    int x = int(gid.x);
    int y = int(gid.y);
    float4 cur = inTex.read(gid);

    int r = clamp(u.radius, 1, 6);
    float inv2ss = 1.0f / max(2.0f * u.sigmaSpatial * u.sigmaSpatial, 1e-4f);
    float inv2sy = 1.0f / max(2.0f * u.sigmaLuma * u.sigmaLuma, 1e-5f);

    float2 sumC = float2(0.0f);
    float wSum = 0.0f;

    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            float4 n = sampleReflect(inTex, x + dx, y + dy);
            float dY = n.x - cur.x;
            float w = exp(-float(dx * dx + dy * dy) * inv2ss - (dY * dY) * inv2sy);
            sumC += n.yz * w;
            wSum += w;
        }
    }

    float2 smoothC = sumC / max(wSum, 1e-5f);
    float2 outC = mix(cur.yz, smoothC, clamp(u.strength, 0.0f, 1.0f));
    outTex.write(float4(cur.x, outC.x, outC.y, cur.w), gid);
}

// MARK: - 3B. AI Grain Removal — Fast GPU 3x3 Patch Non-Local Means (Luminance)

kernel void aiGrainLumaNLM(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant AIGrainLumaUniforms&   u      [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    int x = int(gid.x);
    int y = int(gid.y);
    float4 cur = inTex.read(gid);

    // Shadow-adaptive filter strength: diffusion grain accumulates disproportionately in shadows
    float shadowFactor = 1.0f + u.shadowBoost * pow(1.0f - clamp(cur.x, 0.0f, 1.0f), 1.6f);
    float hEff = max(u.filterH * shadowFactor, 0.002f);
    float invH2 = 1.0f / (hEff * hEff * 9.0f);

    // Preload 3x3 center patch in registers for high GPU throughput
    float centerPatch[9];
    int idx = 0;
    for (int py = -1; py <= 1; py++) {
        for (int px = -1; px <= 1; px++) {
            centerPatch[idx++] = sampleReflect(inTex, x + px, y + py).x;
        }
    }

    float sumY = 0.0f;
    float wSum = 0.0f;
    float maxWeight = 0.0f;

    // 7x7 search window
    for (int sy = -3; sy <= 3; sy++) {
        for (int sx = -3; sx <= 3; sx++) {
            if (sx == 0 && sy == 0) continue;

            float dist2 = 0.0f;
            int pIdx = 0;
            for (int py = -1; py <= 1; py++) {
                for (int px = -1; px <= 1; px++) {
                    float ny = sampleReflect(inTex, x + sx + px, y + sy + py).x;
                    float d = centerPatch[pIdx++] - ny;
                    dist2 += d * d;
                }
            }

            float w = exp(-dist2 * invH2);
            float candY = sampleReflect(inTex, x + sx, y + sy).x;
            sumY += candY * w;
            wSum += w;
            maxWeight = max(maxWeight, w);
        }
    }

    // Center pixel weight set to maxWeight (classic Buades NLM avoids self-bias)
    float wCenter = max(maxWeight, 0.05f);
    sumY += cur.x * wCenter;
    wSum += wCenter;

    float denoisedY = sumY / max(wSum, 1e-5f);

    // Optional organic micro-texture retention (prevents waxy skin/foliage)
    float residual = cur.x - denoisedY;
    float detailKeep = clamp(u.textureRetention, 0.0f, 0.6f);
    float finalY = mix(cur.x, denoisedY + residual * detailKeep, clamp(u.strength, 0.0f, 1.0f));

    outTex.write(float4(clamp(finalY, 0.0f, 1.0f), cur.y, cur.z, cur.w), gid);
}

// MARK: - 4A. Structure Tensor Precomputation (Sobel Gradients -> Jxx, Jxy, Jyy, |grad|)

kernel void structureTensorCompute(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    int x = int(gid.x);
    int y = int(gid.y);

    float tl = sampleReflect(inTex, x - 1, y - 1).x;
    float tc = sampleReflect(inTex, x,     y - 1).x;
    float tr = sampleReflect(inTex, x + 1, y - 1).x;
    float ml = sampleReflect(inTex, x - 1, y    ).x;
    float mr = sampleReflect(inTex, x + 1, y    ).x;
    float bl = sampleReflect(inTex, x - 1, y + 1).x;
    float bc = sampleReflect(inTex, x,     y + 1).x;
    float br = sampleReflect(inTex, x + 1, y + 1).x;

    float gx = (-tl - 2.0f * ml - bl + tr + 2.0f * mr + br) * 0.25f;
    float gy = (-tl - 2.0f * tc - tr + bl + 2.0f * bc + br) * 0.25f;

    outTex.write(float4(gx * gx, gx * gy, gy * gy, sqrt(gx * gx + gy * gy)), gid);
}

// MARK: - 4B. High-Frequency Artifact Suppression, Anti-Ringing & Coherent Detail Restore

kernel void highFreqSuppressAndDering(
    texture2d<float, access::read>  inTex     [[texture(0)]],
    texture2d<float, access::read>  tensorTex [[texture(1)]],
    texture2d<float, access::write> outTex    [[texture(2)]],
    constant HighFreqUniforms&      u         [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    int x = int(gid.x);
    int y = int(gid.y);
    float4 cur = inTex.read(gid);

    // 1. Smooth structure tensor over 5x5 Gaussian-like window to get directional coherence
    float jxx = 0.0f, jxy = 0.0f, jyy = 0.0f, gradSum = 0.0f;
    float wTensor = 0.0f;
    for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
            float wt = exp(-float(dx * dx + dy * dy) / 4.5f);
            float4 t = sampleReflect(tensorTex, x + dx, y + dy);
            jxx += t.x * wt;
            jxy += t.y * wt;
            jyy += t.z * wt;
            gradSum += t.w * wt;
            wTensor += wt;
        }
    }
    jxx /= wTensor; jxy /= wTensor; jyy /= wTensor; gradSum /= wTensor;

    float trace = jxx + jyy;
    float diff  = jxx - jyy;
    float disc  = sqrt(diff * diff + 4.0f * jxy * jxy);
    float coherence = clamp((disc * disc) / (trace * trace + 1e-5f), 0.0f, 1.0f);
    // Boost coherence confidence only when gradient is above noise floor
    float structureConf = coherence * smoothstep(0.015f, 0.08f, gradSum);

    // 2. Two-scale A-Trous low-pass decomposition (stride 1 = finest HF, stride 2 = mid-HF)
    const float kw[3] = { 0.25f, 0.5f, 0.25f };
    float lp1 = 0.0f;
    float minN = 1.0f, maxN = 0.0f;

    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            float ny = sampleReflect(inTex, x + dx, y + dy).x;
            lp1 += ny * kw[dy + 1] * kw[dx + 1];
            if (dx != 0 || dy != 0) {
                minN = min(minN, ny);
                maxN = max(maxN, ny);
            }
        }
    }

    float lp2 = 0.0f;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            float ny = sampleReflect(inTex, x + dx * 2, y + dy * 2).x;
            lp2 += ny * kw[dy + 1] * kw[dx + 1];
        }
    }

    float d1 = cur.x - lp1;   // 1-2px ultra-high-frequency fizz / crunch
    float d2 = lp1 - lp2;     // 2-4px fine micro-contrast / overshoot

    // 3. Coherence-guided soft shrinkage
    float protect = clamp(u.edgeProtection * structureConf, 0.0f, 0.92f);
    float atten1 = clamp(u.strength * (1.0f - protect), 0.0f, 0.96f);
    float atten2 = clamp(u.strength * (1.0f - u.fineScaleWeight) * 0.65f * (1.0f - protect), 0.0f, 0.85f);

    float yClean = lp2 + d2 * (1.0f - atten2) + d1 * (1.0f - atten1);

    // 4. Anti-ringing clamp against 8-neighbor local envelope (eliminates CFG halos)
    if (u.deringStrength > 1e-4f) {
        float clamped = clamp(yClean, minN, maxN);
        float overshoot = abs(yClean - clamped);
        float ringGate = smoothstep(0.004f, 0.045f, overshoot);
        float deringMix = clamp(u.deringStrength * (1.0f - 0.35f * structureConf) * (0.4f + 0.6f * ringGate), 0.0f, 0.95f);
        yClean = mix(yClean, clamped, deringMix);
    }

    // 5. Optional coherent micro-clarity restoration (restores crispness only along real edges)
    if (u.detailRestore > 1e-4f) {
        float edgeDetail = d2 * structureConf;
        yClean += edgeDetail * u.detailRestore * 0.75f;
    }

    outTex.write(float4(clamp(yClean, 0.0f, 1.0f), cur.y, cur.z, cur.w), gid);
}

// MARK: - 5. Diagnostic Visual Difference Heatmap

kernel void computeDiffMap(
    texture2d<float, access::read>  origTex [[texture(0)]],
    texture2d<float, access::read>  procTex [[texture(1)]],
    texture2d<float, access::write> outTex  [[texture(2)]],
    constant DiffMapUniforms&       u       [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;

    float4 a = origTex.read(gid);
    float4 b = procTex.read(gid);
    float3 d = abs(a.rgb - b.rgb);
    float mag = clamp(max(max(d.r, d.g), d.b) * u.amplification, 0.0f, 1.0f);

    // Dark-indigo -> electric-cyan -> amber -> bright-white diagnostic palette
    float3 c0 = float3(0.04f, 0.05f, 0.09f);
    float3 c1 = float3(0.08f, 0.56f, 0.88f);
    float3 c2 = float3(0.98f, 0.52f, 0.14f);
    float3 c3 = float3(1.00f, 0.96f, 0.88f);

    float3 col;
    if (mag < 0.35f) {
        col = mix(c0, c1, mag / 0.35f);
    } else if (mag < 0.72f) {
        col = mix(c1, c2, (mag - 0.35f) / 0.37f);
    } else {
        col = mix(c2, c3, (mag - 0.72f) / 0.28f);
    }

    outTex.write(float4(col, 1.0f), gid);
}

// Opposite samples must agree across the candidate defect. A continuous
// line through the centre vetoes repair along its matching direction.
kernel void photoRepair(texture2d<float, access::read> src [[texture(0)]],
                        texture2d<float, access::write> dst [[texture(1)]],
                        constant float4 &amount [[buffer(0)]],
                        uint2 id [[thread_position_in_grid]]) {
    int2 size = int2(src.get_width(), src.get_height());
    int2 p = int2(id);
    if (any(p >= size)) return;
    float4 c = src.read(id);
    if (c.w < 0.999f) { dst.write(c,id); return; }
    const int2 dirs[] = {int2(1,0),int2(0,1),int2(1,1),int2(1,-1)};
    float3 result = c.xyz;
    float best = 0;
    float3 correction = 0;
    float3 sum = 0;
    float weight = 0;
    for (int r = 2; r <= 8; r *= 2) {
        float3 ring = 0;
        float scatter = 0, nearest = 1;
        for (int k = 0; k < 4; ++k) {
            int2 d = dirs[k]*r;
            float4 a = src.read(uint2(clamp(p+d, int2(0), size-1)));
            float4 b = src.read(uint2(clamp(p-d, int2(0), size-1)));
            if (min(a.w,b.w) < 0.999f) { scatter = 1; continue; }
            float3 mid = (a.xyz+b.xyz)*0.5f;
            float gap = distance(a.xyz,b.xyz);
            scatter = max(scatter, gap);
            nearest = min(nearest,distance(mid,c.xyz));
            ring += mid*0.25f;
            float w = (1-smoothstep(0.012f,0.055f,gap)) *
                      (1-smoothstep(0.012f,0.05f,distance(mid,c.xyz)));
            sum += mid*w;
            weight += w;
        }
        float diff = distance(ring,c.xyz);
        float confidence = smoothstep(0.009f,0.028f,nearest) *
            (1-smoothstep(0.012f,0.048f,scatter)) *
            (1-smoothstep(0.075f,0.15f,diff));
        if (confidence > best) { best = confidence; correction = ring-c.xyz; }
    }
    result += correction*best*amount.x;
    if (weight > 0) {
        float3 avg = sum/weight;
        float flat = smoothstep(2.f,9.f,weight);
        result.x = mix(result.x,avg.x,amount.y*flat*(1-smoothstep(0.006f,0.024f,abs(avg.x-c.x))));
        result.yz = mix(result.yz,avg.yz,amount.z*flat);
    }
    // Stable monochrome dither, tapered near black and white.
    uint n = id.x*1597334677u + id.y*3812015801u;
    n ^= n >> 16; n *= 2246822519u; n ^= n >> 13;
    float noise = (float(n & 255u)+float((n>>8)&255u)-255.f)/255.f;
    result.x += noise * amount.w * 0.022f * saturate(4.f*c.x*(1.f-c.x));
    dst.write(float4(result,c.w),id);
}

// Jittered pore centres with a dark depression and a shallow raised rim.
static float poreField(float2 uv) {
    float z = 0;
    for (int j=-1;j<=1;j++) for (int i=-1;i<=1;i++) {
        float2 cell = floor(uv)+float2(i,j);
        uint h = uint2(int2(cell)).x*1597334677u ^ uint2(int2(cell)).y*3812015801u;
        h ^= h>>16; h *= 2246822519u; h ^= h>>13;
        float2 centre = cell + .18f + .64f*float2(h&255u,(h>>8)&255u)/255.f;
        float2 d = (uv-centre)*float2(1.13f,.91f);
        float q = dot(d,d);
        z += (.25f*exp(-q*13.f)-exp(-q*52.f))*(.4f+.6f*float(h>>16)/65535.f);
    }
    return z;
}

kernel void portraitDetail(texture2d<float,access::read> src [[texture(0)]],
                           texture2d<float,access::write> dst [[texture(1)]],
                           texture2d<float,access::read> original [[texture(2)]],
                           constant float4 &u [[buffer(0)]],
                           texture2d<float,access::sample> subject [[texture(3)]],
                           constant float4 *faces [[buffer(1)]],
                           uint2 id [[thread_position_in_grid]]) {
    int2 size = int2(src.get_width(),src.get_height()), p = int2(id);
    if (any(p>=size)) return;
    float4 c = src.read(id);
    if (c.w<.999f || any(p<5) || any(p>=size-5)) { dst.write(c,id); return; }
    float2 uv = (float2(p)+.5f)/float2(size);
    float skin = u.w<0 ? 1.f : 0.f, hair = skin;
    for (int i=0;i<int(u.w);i++) {
        float2 f = (uv-faces[i].xy)/faces[i].zw;
        float face = 1-smoothstep(.39f,.53f,length(f*float2(1.04f,.93f)));
        float eyes = smoothstep(.075f,.16f,length(float2(abs(f.x)-.2f,f.y+.13f)));
        float lips = smoothstep(.12f,.23f,length(float2(f.x,(f.y-.25f)*2)));
        skin = max(skin,face*eyes*lips);
        float halo = 1-smoothstep(.68f,1.05f,length((f+float2(0,.12f))*float2(1,.68f)));
        hair = max(hair,halo*(1-face));
    }
    if (u.w>0) {
        constexpr sampler maskSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float person = smoothstep(.16f,.8f,subject.sample(maskSampler,uv).r);
        skin *= person;
        hair *= person;
    }
    float y = c.x;
    if (skin*u.x>0) {
        float warm = smoothstep(.001f,.035f,c.z)*(1-smoothstep(.12f,.21f,c.z))
                   * (1-smoothstep(.01f,.06f,c.y))*smoothstep(.06f,.19f,y)*(1-smoothstep(.83f,.98f,y));
        float avg = 0, contrast = 0;
        const float3 rgbY = float3(.2126f,.7152f,.0722f);
        for (int j=-1;j<=1;j++) for (int i=-1;i<=1;i++) {
            uint2 q = uint2(p+int2(i,j));
            avg += dot(original.read(q).rgb,rgbY)/9.f;
            contrast = max(contrast,abs(src.read(q).x-c.x));
        }
        float detail = dot(original.read(id).rgb,rgbY)-avg;
        float relief = poreField(float2(p)/(2.3f+4.7f*u.y));
        float gate = skin*warm*(1-smoothstep(.025f,.09f,contrast));
        y += gate*u.x*(.65f*clamp(detail,-.025f,.025f)+.067f*relief);
    }
    if (hair*u.z>0) {
        // Match a ridge on both sides of a gap, including diagonal strands.
        const int2 axes[] = {int2(3,0),int2(3,1),int2(2,2),int2(1,3),
                             int2(0,3),int2(-1,3),int2(-2,2),int2(-3,1)};
        float strongest = 0, delta = 0;
        for (int k=0;k<8;k++) {
            int2 t = axes[k], n = int2(round(float2(-t.y,t.x)*.58f));
            int2 a = p-t, b = p+t;
            float l = src.read(uint2(a)).x, r = src.read(uint2(b)).x;
            float dl = l-.5f*(src.read(uint2(a+n)).x+src.read(uint2(a-n)).x);
            float dr = r-.5f*(src.read(uint2(b+n)).x+src.read(uint2(b-n)).x);
            if (dl*dr<=0) continue;
            float ridge = min(abs(dl),abs(dr))*(1-smoothstep(.02f,.11f,abs(l-r)));
            if (ridge>strongest) {
                strongest = ridge;
                float crossY = .5f*(src.read(uint2(p+n)).x+src.read(uint2(p-n)).x);
                float target = .5f*(l+r);
                float agreement = 1-smoothstep(.035f,.14f,abs(crossY-(target-.5f*(dl+dr))));
                delta = agreement*(target-c.x+.16f*(dl+dr)*.5f);
            }
        }
        y += hair*u.z*smoothstep(.012f,.065f,strongest)*clamp(delta,-.14f,.14f);
    }
    dst.write(float4(y,c.yzw),id);
}

kernel void lensRender(texture2d<float,access::sample> src [[texture(0)]],
                       texture2d<float,access::write> dst [[texture(1)]],
                       constant float4 &u [[buffer(0)]],
                       uint2 id [[thread_position_in_grid]]) {
    float2 size = float2(dst.get_width(),dst.get_height());
    if (any(float2(id)>=size)) return;
    constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 v = float2(id)+.5f-size*.5f;
    float r2 = 4.f*dot(v,v)/dot(size,size);
    float k = -.09f*u.x;
    float2 pos = size*.5f + v*(1-k*r2)/(1-min(k,0.f));
    float2 shift = v*r2*u.z*.003f;
    float4 c = src.sample(s,pos);
    float4 red = src.sample(s,pos+shift), blue = src.sample(s,pos-shift);
    c.r = red.r; c.b = blue.b;
    float blur = u.w*r2;
    float2 dx = float2(1.6f*blur,0), dy = dx.yx;
    float4 around = .25f*(src.sample(s,pos+dx)+src.sample(s,pos-dx)
                        +src.sample(s,pos+dy)+src.sample(s,pos-dy));
    c = mix(c,around,.7f*blur);
    // Approximate cos^4 light loss, encoded for a display gamma near 2.2.
    c.rgb *= pow(1.f+u.y*r2*.85f,-2.f/2.2f);
    dst.write(float4(clamp(c.rgb,0.f,c.a),c.a),id);
}
