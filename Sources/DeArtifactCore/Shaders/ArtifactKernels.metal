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
static float poreField(float2 uv, float2 light) {
    float z = 0;
    for (int j=-1;j<=1;j++) for (int i=-1;i<=1;i++) {
        float2 cell = floor(uv)+float2(i,j);
        uint h = uint2(int2(cell)).x*1597334677u ^ uint2(int2(cell)).y*3812015801u;
        h ^= h>>16; h *= 2246822519u; h ^= h>>13;
        float2 centre = cell + .18f + .64f*float2(h&255u,(h>>8)&255u)/255.f;
        float2 d = (uv-centre)*float2(1.13f,.91f);
        float q = dot(d,d);
        // Odd directional component keeps average luminance unchanged.
        float rim = exp(-q*13.f);
        z += ((.25f-2.f*dot(d,light))*rim-exp(-q*52.f))*(.4f+.6f*float(h>>16)/65535.f);
    }
    return z;
}

// Smooth signed value noise. Independent scales avoid a repeating pore lattice.
static float dermis(float2 pos) {
    uint2 a = uint2(int2(floor(pos)));
    uint4 h = (a.x+uint4(0,1,0,1))*1597334677u ^ (a.y+uint4(0,0,1,1))*3812015801u;
    h ^= h>>16; h *= 2246822519u; h ^= h>>13;
    float4 v = float4(h&65535u)/32767.5f-1.f;
    float2 w = smoothstep(0.f,1.f,fract(pos));
    float2 row = mix(v.xz,v.yw,w.x);
    return mix(row.x,row.y,w.y);
}


// Cubic cheek paths in face coordinates. Evaluate the transverse
// distance analytically so shading stays continuous from root to tip.
static float cheekBand(float2 p, float2 span, float4 heights, float pitch, float sigma,
                       float2 light) {
    float t = saturate((p.x-span.x)/(span.y-span.x));
    float3 a = mix(heights.xyz,heights.yzw,t);
    float2 b = mix(a.xy,a.yz,t);
    float slope = 3.f*(b.y-b.x)/(span.y-span.x);
    float2 n = normalize(float2(-slope,1));
    float distance = (p.y-mix(b.x,b.y,t))*n.y;
    float gap = max(.58f*pitch,3.45f*sigma);
    if (t <= 0 || t >= 1 || abs(distance) > 6.4f*gap) return 0;
    float sum = 0;
    // Eleven tapered strands share the guide but vary in separation and length.
    for (int i=-5; i<=5; ++i) {
        float phase = 2.4f*i+span.x*47.f;
        float shift = i + .14f*sin(phase+4.f*t);
        float d = (distance-gap*shift)/sigma;
        float fade = smoothstep(0.f,.19f+.08f*cos(phase),t)
                   * (1-smoothstep(.72f+.09f*sin(phase),1.f,t));
        sum += fade*(1.f-.085f*abs(i))*d*exp(-.5f*d*d);
    }
    return sum*(.66f+.34f*dot(n,light));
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
    float2 region = float2(0);
    float faceWidth = 0, faceCenter = 0;
    for (int i=0;i<int(u.w);i++) {
        float2 f = (uv-faces[i].xy)/faces[i].zw;
        float face = 1-smoothstep(.39f,.53f,length(f*float2(1.04f,.93f)));
        float eyes = smoothstep(.082f,.146f,length(float2(abs(f.x)-.2f,1.52f*(f.y+.205f))));
        float lips = smoothstep(.12f,.23f,length(float2(f.x,(f.y-.25f)*2)));
        if (face*eyes*lips > skin) {
            skin = face*eyes*lips;
            region = float2(abs(f.x), f.y);
            faceCenter = faces[i].x;
            faceWidth = faces[i].z*float(size.x);
        }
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
        float warm = smoothstep(.001f,.021f,c.z)*(1-smoothstep(.12f,.21f,c.z))
                   * (1-smoothstep(.01f,.06f,c.y))*smoothstep(.06f,.19f,y)*(1-smoothstep(.90f,.99f,y));
        float avg = 0, contrast = 0;
        const float3 rgbY = float3(.2126f,.7152f,.0722f);
        for (int j=-1;j<=1;j++) for (int i=-1;i<=1;i++) {
            uint2 q = uint2(p+int2(i,j));
            avg += dot(original.read(q).rgb,rgbY)/9.f;
            contrast = max(contrast,abs(src.read(q).x-c.x));
        }
        float detail = dot(original.read(id).rgb,rgbY)-avg;
        float gate = skin*warm*(1-smoothstep(.038f,.105f,contrast));
        if (gate > 0) {
            float spacing = 2.3f+4.7f*u.y;
            float depth = 1, coarse = 0, fine = 0;
            if (faceWidth > 0) {
                // Soft zones in normalized Vision face coordinates.
                float nose = 1-smoothstep(.35f,1.f,length((region-float2(0,.055f))/float2(.115f,.15f)));
                float eye = 1-smoothstep(.3f,1.f,length((region-float2(.20f,-.095f))/float2(.16f,.085f)));
                float brow = 1-smoothstep(-.36f,-.23f,region.y);
                float chin = smoothstep(.29f,.41f,region.y)*(1-smoothstep(.13f,.29f,region.x));
                spacing *= clamp(faceWidth/600.f,.45f,2.4f);
                coarse = .85f*nose+.62f*chin;
                fine = .72f*brow+.53f*eye;
                depth = (1.f+.17f*nose+.22f*chin-.20f*brow-.53f*eye)
                      * smoothstep(55.f,240.f,faceWidth);

            }
            spacing = max(2.2f,spacing);
            // Estimate local illumination from opposing luminance samples.
            int r = int(clamp(round(spacing*2),4.f,24.f));
            int2 dx = int2(r,0), dy = int2(0,r);
            float2 grad = float2(
                src.read(uint2(min(p+dx,size-1))).x-src.read(uint2(max(p-dx,0))).x,
                src.read(uint2(min(p+dy,size-1))).x-src.read(uint2(max(p-dy,0))).x);
            float2 light = grad/(.045f+length(grad));
            float2 st = float2(p)/spacing;
            float tint = dermis(st*.24f);
            st += .32f*float2(dermis(st*.61f),dermis(st*.57f+17.f));
            float relief = poreField(st,light);
            // Crossfade fixed grids to prevent stretching near zone boundaries.
            if (coarse > 0)
                relief = mix(relief,poreField(st*.74f+13.f,light),coarse);
            if (fine > 0)
                relief = mix(relief,poreField(st*1.23f+23.f,light),fine);
            float folds = 0;
            if (faceWidth > 0) {
                // region.x is mirrored. Reflect the light into the same coordinates.
                float2 localLight = float2(uv.x < faceCenter ? -light.x : light.x, light.y);
                // One pore core spans about 0.23 of the pore grid spacing.
                float sigma = max(.56f,.115f*spacing)/faceWidth;
                float fan = .48f*cheekBand(region,float2(.189f,.34f),float4(-.16f,-.164f,-.128f,-.14f),.006f,sigma,localLight)
                    + .58f*cheekBand(region,float2(.12f,.304f),float4(-.178f,-.12f,-.071f,-.052f),.007f,sigma,localLight)
                    + cheekBand(region,float2(.069f,.242f),float4(-.183f,-.105f,-.037f,.031f),.006f,sigma,localLight)
                    + cheekBand(region,float2(.079f,.163f),float4(-.146f,-.11f,-.064f,-.026f),.0045f,sigma,localLight);
                // Keep the eye mask intact. Fade only the strands before mid-cheek.
                float falloff = 1.f-smoothstep(-.108f,-.061f,region.y);
                folds = 3.1f*fan*falloff;
                folds *= smoothstep(220.f,530.f,faceWidth);
            }
            float strength = gate*u.x*depth*(1-.65f*smoothstep(.019f,.062f,contrast));
            y += gate*u.x*.38f*clamp(detail,-.025f,.025f)
               + strength*(.032f*relief+.027f*folds+.0025f*tint);
            c.yz += strength*tint*float2(-.0009f,.0025f);
        }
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

// Catmull-Rom resampling: bilinear visibly softens the whole frame when remapped.
// pos is in pixels; an exact pixel center returns that pixel unchanged.
static float4 sampleSharp(texture2d<float,access::sample> src,float2 pos) {
    float2 base = floor(pos-.5f), t = pos-.5f-base;
    float2 w[4] = {t*(-.5f+t*(1.f-.5f*t)), 1.f+t*t*(-2.5f+1.5f*t),
                   t*(.5f+t*(2.f-1.5f*t)), t*t*(-.5f+.5f*t)};
    int2 limit = int2(src.get_width(),src.get_height())-1;
    float4 sum = 0;
    for (int y=0;y<4;y++)
        for (int x=0;x<4;x++)
            sum += src.read(uint2(clamp(int2(base)+int2(x-1,y-1),int2(0),limit)))*w[x].x*w[y].y;
    return sum;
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
    float4 c = sampleSharp(src,pos);
    float4 red = sampleSharp(src,pos+shift), blue = sampleSharp(src,pos-shift);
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

constexpr sampler pixels(coord::pixel, filter::linear, address::clamp_to_edge);
constexpr sampler unitUV(coord::normalized, filter::linear, address::clamp_to_edge);
static float lumin(float3 c) { return dot(c,float3(.2126f,.7152f,.0722f)); }
static float valueAt(texture2d<float,access::sample> src,float2 pos) {
    return lumin(src.sample(pixels,pos).rgb);
}

// u[0]: repeated texture, secondary edges, short loose strands, matte halo
// u[1]: iris, glint, eyelash, face count
kernel void cleanDetails(texture2d<float,access::sample> src [[texture(0)]],
                         texture2d<float,access::write> dst [[texture(1)]],
                         texture2d<float,access::sample> matte [[texture(2)]],
                         constant float4 *u [[buffer(0)]], constant float4 *eyes [[buffer(1)]],
                         uint2 id [[thread_position_in_grid]]) {
    float2 size = float2(dst.get_width(),dst.get_height()), p = float2(id)+.5f;
    if (any(p>=size)) return;
    float4 c = src.sample(pixels,p);
    if (c.a<.999f) { dst.write(c,id); return; }
    float y = lumin(c.rgb), change = 0;
    float mask = matte.sample(unitUV,p/size).r;
    float edge = 4*mask*(1-mask);
    const float2 axes[] = {float2(1,0),float2(0,1),float2(.707f,.707f),float2(-.707f,.707f)};
    float repeated = 0, echo = 0, loose = 0, rim = 0;
    for (int k=0;k<4;k++) {
        float2 n=axes[k], t=float2(-n.y,n.x);
        float a=valueAt(src,p-n), b=valueAt(src,p+n);
        float m=(a+b)*.5f;
        float left=valueAt(src,p-n*3), right=valueAt(src,p+n*3);
        // Weak replica beside a stronger transition; avoid high-contrast main edges.
        float stepSize=abs(a-b);
        float weak=(1-smoothstep(.04f,.13f,stepSize))*smoothstep(.10f,.24f,max(abs(left-a),abs(right-b)));
        float delta=weak*clamp(m-y,-.035f,.035f);
        if (abs(delta)>abs(echo)) echo=delta;
        if (u[0].x>0 && k<2) {
            for (int period=4;period<=16;period*=2) {
                float2 d=n*float(period);
                float va=valueAt(src,p+d), vb=valueAt(src,p-d);
                float err=abs(va-y)+abs(vb-y)+abs(valueAt(src,p+d+n)-b)+abs(valueAt(src,p-d-n)-a);
                float halfMean=.5f*(valueAt(src,p+d*.5f)+valueAt(src,p-d*.5f));
                float amp=abs(y-halfMean);
                float w=(1-smoothstep(.006f,.04f,err))*smoothstep(.008f,.025f,amp)*(1-smoothstep(.045f,.105f,amp));
                float v=(halfMean-y)*w;
                if(abs(v)>abs(repeated)) repeated=v;
            }
        }
        if (edge>.015f) {
            float sides=.5f*(left+right);
            float peak=max(0.f,y-max(left,right));
            rim=max(rim,min(peak,.09f)*smoothstep(.01f,.06f,peak));
            // A detached fine line ends in similar background at BOTH ends.
            float onLine=abs(valueAt(src,p+t*2)-y)+abs(valueAt(src,p-t*2)-y);
            float ends=abs(valueAt(src,p+t*9)-sides)+abs(valueAt(src,p-t*9)-sides);
            float confidence=(1-smoothstep(.03f,.12f,onLine+ends+abs(left-right)))*
                          smoothstep(.028f,.105f,abs(sides-y));
            float v=clamp(sides-y,-.19f,.19f)*confidence;
            if (abs(v)>abs(loose)) loose=v;
        }
    }
    change=.36f*u[0].x*repeated+u[0].y*echo+edge*(u[0].z*loose-u[0].w*rim);
    for(int f=0;f<int(u[1].w);f++) {
        float4 light=eyes[5*f+2], box=eyes[5*f+3], lips=eyes[5*f+4];
        float2 loc=(p-box.xy)/max(box.zw,float2(1));
        if (length(loc)<.5f && u[2].x>0) {
            float cheek=1-smoothstep(.35f,.5f,length(loc));
            float avoidEyes=smoothstep(.06f,.15f,abs(loc.y+.13f));
            float shine=smoothstep(.67f,.95f,y)*(1-smoothstep(.12f,.25f,abs(c.r-c.b)));
            change-=.085f*u[2].x*cheek*avoidEyes*shine*(1-smoothstep(.09f,.23f,loc.y));
        }
        if(lips.z>1 && u[2].y>0) {
            float w=1-smoothstep(.70f,1.08f,length((p-lips.xy)/max(lips.zw,float2(1))));
            if (w>0) {
                float surround=.25f*(valueAt(src,p+float2(1,0))+valueAt(src,p-float2(1,0))
                                  +valueAt(src,p+float2(0,1))+valueAt(src,p-float2(0,1)));
                change+=w*u[2].y*clamp(y-surround,-.055f,.055f);
            }
        }
        for(int side=0;side<2;side++) {
            float4 eye=eyes[5*f+side];
            float2 d=p-eye.xy-.5f;
            float radius=eye.z;
            if (length(d)>radius*3.1f) continue;
            float2 axis=float2(cos(light.w),sin(light.w)), vert=float2(-axis.y,axis.x);
            float2 local=float2(dot(d,axis),dot(d,vert));
            float rho=length(d)/radius;
            float aperture=1-smoothstep(.68f,1.04f,length(local/float2(radius*2.35f,eye.w)));
            float iris=(1-smoothstep(.76f,1.f,rho))*aperture;
            float2 tangent=float2(-d.y,d.x)/max(.5f,length(d));
            float avg=.5f*(valueAt(src,p+tangent)+valueAt(src,p-tangent));
            change+=iris*u[1].x*smoothstep(.22f,.44f,rho)*(1-smoothstep(.52f,.8f,y))*clamp(avg-y,-.08f,.08f);
            if(light.z>.72f && iris>0) {
                float spot=length(d-light.xy*radius)/max(.82f,.19f*radius);
                float target=exp(-spot*spot*1.6f);
                float wrong=smoothstep(.66f,.88f,y)*(1-target);
                change+=u[1].y*iris*(target*max(0.f,light.z-y)-wrong*max(0.f,y-avg)*.8f);
            }
            float arc=-eye.w*(1-.18f*pow(abs(local.x)/radius,2.f));
            float lid=(1-smoothstep(.2f,.85f,abs(local.y-arc)/max(1.f,eye.w)))*
                      (1-smoothstep(1.7f,2.4f,abs(local.x)/radius));
            float across=.5f*(valueAt(src,p-axis)+valueAt(src,p+axis));
            float below=valueAt(src,p+vert*2), above=valueAt(src,p-vert*2);
            float bridge=smoothstep(.04f,.18f,min(below,above)-y);
            change+=u[1].z*lid*(clamp(y-across,-.06f,.06f)+bridge*.055f);
        }
    }
    dst.write(float4(saturate(c.rgb+change),c.a),id);
}

// u[0]: local tone compression, shoulder, toe, defocus
// u[1]: focus distance, focus band, specular gain, directional blur
// u[2]: motion angle, vertical and horizontal keystone, use depth
kernel void sceneOptics(texture2d<float,access::sample> src [[texture(0)]],
                        texture2d<float,access::write> dst [[texture(1)]],
                        texture2d<float,access::sample> depth [[texture(2)]],
                        constant float4 *u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    float2 size=float2(dst.get_width(),dst.get_height()), p=float2(id)+.5f;
    if(any(p>=size)) return;
    float2 v=2*p/size-1;
    float2 k=u[2].zy*.24f;
    float denom=1+dot(v,k);
    p=.5f*size*(1+v*(1-abs(k.x)-abs(k.y))/denom);
    float4 c=src.sample(pixels,p);
    float z=depth.sample(unitUV,p/size).r;
    float off=u[0].w>0 ? smoothstep(u[1].y,u[1].y+.45f,abs(z-u[1].x)) : 1.f;
    float radius=min(size.x,size.y)*.019f*u[0].w*off;
    float extent=min(size.x,size.y)*.016f*u[1].w*off;
    if (radius+extent>.3f) {
        float4 sum=c;
        float total=1;
        float2 dir=float2(cos(u[2].x),sin(u[2].x));
        for(int i=0;i<32;i++) {
            float a=float(i)*2.399963f;
            float2 disk=float2(cos(a),sin(a))*sqrt((float(i)+.5f)/32.f);
            float2 q=p+disk*radius+dir*extent*((float(i)+.5f)/16.f-1.f);
            float4 tap=src.sample(pixels,q);
            float dz=abs(depth.sample(unitUV,q/size).r-z);
            float w=u[0].w>0 ? 1-smoothstep(.035f,.15f,dz) : 1;
            w*=1+u[1].z*4*smoothstep(.7f,.99f,lumin(tap.rgb));
            sum+=tap*w;
            total+=w;
        }
        c=sum/total;
    }
    if (c.a>.999f) {
        float y=lumin(c.rgb);
        float mean=.25f*(valueAt(src,p+float2(6,0))+valueAt(src,p-float2(6,0))+
                         valueAt(src,p+float2(0,6))+valueAt(src,p-float2(0,6)));
        float corr=u[0].x*(1-off*u[0].w)*.38f*clamp(mean-y,-.1f,.1f);
        corr+=u[0].z*.14f*(1-smoothstep(0.f,.44f,y));
        corr-=u[0].y*.13f*smoothstep(.58f,1.f,y);
        if (u[3].x>0) {
            // Trace back towards the light. Shade only the farther side of a depth step.
            float2 dir=float2(cos(u[3].y),sin(u[3].y));
            float occlusion=0;
            for(int j=1;j<=8;j++) {
                float2 q=p-dir*min(size.x,size.y)*.0025f*float(j);
                float rise=depth.sample(unitUV,q/size).r-z;
                occlusion=max(occlusion,smoothstep(.04f,.20f,rise)*(1-float(j)/9.f));
            }
            corr-=y*u[3].x*occlusion*.36f;
        }
        c.rgb=saturate(c.rgb+corr);
    }
    dst.write(c,id);
}

kernel void localRetouch(texture2d<float,access::sample> src [[texture(0)]],
                         texture2d<float,access::write> dst [[texture(1)]],
                         constant float4 *edits [[buffer(0)]], constant uint &count [[buffer(1)]],
                         uint2 id [[thread_position_in_grid]]) {
    float2 size=float2(dst.get_width(),dst.get_height()), p=float2(id)+.5f;
    if(any(p>=size)) return;
    float4 c=src.sample(pixels,p);
    for(uint i=0;i<count;i++) {
        float4 points=edits[i*3], control=edits[i*3+1], shape=edits[i*3+2];
        float radius=control.x*min(size.x,size.y);
        float2 d=p-points.zw*size;
        float2 axis=float2(cos(shape.x),sin(shape.x));
        float2 local=float2(dot(d,axis),dot(d,float2(-axis.y,axis.x)));
        float w=control.y*(1-smoothstep(.44f,1.f,length(local/float2(1,max(.05f,shape.y)))/max(1.f,radius)));
        if(w<=0) continue;
        float4 target=c;
        switch(int(control.z)) {
            case 0: target=src.sample(pixels,points.xy*size+local*float2(shape.w,1)/max(.1f,shape.z)); break;
            case 1: target.rgb*=.42f; break;
            case 2: target.rgb=mix(c.rgb,float3(c.a),.42f); break;
            default:
                target=0;
                for(int j=0;j<16;j++) {
                    float a=float(j)*2.399963f;
                    target+=src.sample(pixels,p+float2(cos(a),sin(a))*sqrt(float(j))*.09f*radius)/16.f;
                }
        }
        c=mix(c,target,w);
    }
    dst.write(c,id);
}

// Even-odd fill with a feathered margin on both sides of the lip tissue.
static bool lipInside(float2 p, device const float2 *points, int count, thread float &edge) {
    bool inside = false;
    float2 a = points[count-1];
    for (int i=0;i<count;i++) {
        float2 b = points[i], ab = b-a;
        float2 delta = p-a;
        float t = saturate(dot(delta,ab)/max(dot(ab,ab),.0001f));
        edge = min(edge,length(delta-t*ab));
        if ((a.y>p.y)!=(b.y>p.y) && delta.x < ab.x*delta.y/ab.y) inside = !inside;
        a = b;
    }
    return inside;
}

// Distorted cell boundaries produce branching folds without parallel stripes.
static float lipFold(float2 uv, float width, float seed) {
    float2 q = float2(uv.x*(1.f+.3f*uv.y*uv.y), uv.y+1.25f*uv.x*uv.x);
    q += float2(.023f,.048f)*float2(dermis(q*float2(12,4)+seed),dermis(q*float2(8,5)-seed));
    float2 st = q*float2(31,7.5f)+seed;
    float first = 9, second = 9;
    for (int y=-1;y<=1;++y) for (int x=-1;x<=1;++x) {
        float2 cell = floor(st)+float2(x,y);
        float2 center = cell+.5f+.44f*float2(dermis(cell),dermis(cell+31.f));
        float dist = distance(center,st);
        second = min(second,max(first,dist));
        first = min(first,dist);
    }
    float d = (second-first)/max(.115f,22.f/width);
    float profile = .38f*exp(-2.f*(d-1.55f)*(d-1.55f))-exp(-d*d);
    float fade = smoothstep(-.42f,.52f,dermis(st*1.24f+21.f));
    return profile*fade*(.48f+.52f*smoothstep(-.08f,.16f,uv.y));
}

kernel void lipDetail(texture2d<float,access::sample> src [[texture(0)]],
                      texture2d<float,access::write> dst [[texture(1)]],
                      device const float2 *records [[buffer(0)]],
                      constant float4 *settings [[buffer(1)]],
                      uint2 id [[thread_position_in_grid]]) {
    if (id.x>=src.get_width() || id.y>=src.get_height()) return;
    float4 original = src.read(id), c = original;
    if (c.w < .999f) { dst.write(c,id); return; }
    constexpr sampler linearPixel(coord::pixel, address::clamp_to_edge, filter::linear);
    float4 u = settings[0], v = settings[1];
    float2 p = float2(id)+.5f;
    int cursor = 0;
    for (int i=0;i<int(u.y);++i) {
        float2 lo = records[cursor], hi = records[cursor+1];
        int2 counts = int2(records[cursor+2]);
        float2 stats = records[cursor+3];
        float seed = stats.y;
        device const float2 *rim = records+cursor+4;
        cursor += 4+counts.x+counts.y;
        float2 extent = hi-lo;
        float scale = extent.x/500.f;
        float feather = max(1.f,8.f*scale);
        if (any(p<lo-3*feather) || any(p>hi+3*feather)) continue;
        float2 uv = (p-lo)/extent-.5f;
        float outer = 1e4f, inner = 1e4f;
        bool inside = lipInside(p,rim,counts.x,outer);
        if (lipInside(p,rim+counts.x,counts.y,inner)) continue;
        if (!inside && outer>3*feather) continue;
        float protect = smoothstep(.5f,feather*1.6f,inner)*smoothstep(42.f,110.f,extent.x);
        float tissue = inside ? smoothstep(0.f,feather,outer) : 0.f;
        float2 pos = p;
        // A small localized corner shift and one softened Cupid's bow peak.
        float corner = smoothstep(.19f,.45f,uv.x);
        float peak = exp(-100.f*(uv.x+.12f)*(uv.x+.12f))*smoothstep(.1f,.4f,-uv.y);
        float envelope = inside ? 1.f : 1.f-smoothstep(0.f,3*feather,outer);
        pos.y -= u.z*scale*(3.f*corner+2.f*peak)*envelope*protect;
        c = src.sample(linearPixel,pos);
        float2 dx = float2(max(1.f,3.f*scale),0), dy = dx.yx;
        float4 a = src.sample(linearPixel,pos-dx), b = src.sample(linearPixel,pos+dx);
        float4 avg = .25f*(a+b+src.sample(linearPixel,pos-dy)+src.sample(linearPixel,pos+dy));
        float patch = dermis(uv*float2(13,4)+seed);
        float mask = protect*tissue*smoothstep(.04f,.17f,c.x);
        float preserve = 1.f-.68f*smoothstep(.02f,.22f,uv.y)*(1.f-smoothstep(.04f,.23f,abs(uv.x)));
        float neighbor = min(src.sample(linearPixel,pos-3.f*dx).x,src.sample(linearPixel,pos+3.f*dx).x);
        float darken = max(0.f,c.x-min(neighbor,min(a.x,b.x)));
        c.x -= smoothstep(stats.x,stats.x+.045f,c.x)*mask*u.w*darken*preserve*smoothstep(-.6f,.35f,patch);
        float fold = lipFold(uv,extent.x,seed);
        if (extent.x<300.f) {
            float2 sub = float2(.33f/extent.x,0);
            fold = (fold+lipFold(uv-sub,extent.x,seed)+lipFold(uv+sub,extent.x,seed))/3.f;
        }
        float smoothArea = 1.f-.8f*smoothstep(.008f,.04f,abs(c.x-avg.x));
        c.x += smoothArea*mask*v.x*(.059f*fold+.018f*dermis(uv*float2(43,14)+seed));
        float interior = outer/max(outer+inner,.01f);
        float colorMask = mask*smoothstep(0.f,1.8f*feather,outer);
        c.yz *= 1.f-colorMask*v.y;
        c.y += colorMask*v.y*.017f*dermis(uv*float2(6,3)-seed);
        c.z += colorMask*v.y*(.058f*(interior-.5f)+.025f*patch);
        float edgeMix = protect*v.z*(1.f-smoothstep(0.f,2*feather,outer));
        c.xyz = mix(c.xyz,avg.xyz,edgeMix*smoothstep(-.35f,.48f,patch));
        if (!inside && uv.y<0.f) c.x += .03f*edgeMix;
        break;
    }
    if (v.w>0.f) {
        uint h = id.x*1597334677u ^ id.y*3812015801u ^ uint(records[3].y*1024.f);
        h ^= h>>16; h *= 2246822519u; h ^= h>>13;
        float gaussian = sqrt(-2.f*log((float(h&65535u)+1.f)/65537.f))*cos(float(h>>16)*.0000958738f);
        c.x += gaussian*v.w*.04f*min(c.x,1.f-c.x);
    }
    c.x = saturate(c.x);
    dst.write(float4(mix(original.xyz,c.xyz,u.x),original.w),id);
}

// D65 CIELAB, with sRGB transfer on either side of the pipeline's BT.709 YCbCr.
static float3 skinLab(float3 c) {
    float3 rgb = saturate(float3(c.x+1.5748f*c.z,c.x-.187324f*c.y-.468124f*c.z,c.x+1.8556f*c.y));
    float3 l = select(rgb/12.92f,powr((rgb+.055f)/1.055f,float3(2.4f)),rgb>.04045f);
    float3 xyz = float3(dot(l,float3(.4124564f,.3575761f,.1804375f))/.95047f,
                        dot(l,float3(.2126729f,.7151522f,.072175f)),
                        dot(l,float3(.0193339f,.119192f,.9503041f))/1.08883f);
    float3 f = select(7.787037f*xyz+16.f/116.f,powr(xyz,float3(1.f/3.f)),xyz>.00885645f);
    return float3(116.f*f.y-16.f,500.f*(f.x-f.y),200.f*(f.y-f.z));
}

static float3 skinYCC(float3 lab) {
    float3 f = (lab.x+16.f)/116.f+float3(lab.y/500.f,0,-lab.z/200.f);
    float3 xyz = select((f-16.f/116.f)/7.787037f,f*f*f,f>.20689655f)*float3(.95047f,1,1.08883f);
    float3 l = saturate(float3(dot(xyz,float3(3.2404542f,-1.5371385f,-.4985314f)),
                               dot(xyz,float3(-.969266f,1.8760108f,.041556f)),
                               dot(xyz,float3(.0556434f,-.2040259f,1.0572252f))));
    float3 rgb = select(12.92f*l,1.055f*powr(l,float3(1.f/2.4f))-.055f,l>.0031308f);
    float y = dot(rgb,float3(.2126f,.7152f,.0722f));
    return float3(y,(rgb.b-y)/1.8556f,(rgb.r-y)/1.5748f);
}

kernel void clearSkin(texture2d<float,access::read> src [[texture(0)]],
                      texture2d<float,access::write> dst [[texture(1)]],
                      texture2d<float,access::read> excluded [[texture(2)]],
                      texture2d<float,access::sample> person [[texture(3)]],
                      constant float2 &u [[buffer(0)]], constant float4 *boxes [[buffer(1)]],
                      uint2 id [[thread_position_in_grid]]) {
    int2 size = int2(src.get_width(),src.get_height()), p = int2(id);
    if (any(p>=size)) return;
    float4 c = src.read(id);
    dst.write(c,id);
    float protection = excluded.read(id).r;
    if (c.w<.999f || protection>=1.f) return;
    float2 uv = (float2(id)+.5f)/float2(size);
    float mask = 0, width = 0;
    for (int i=0;i<int(u.y);++i) {
        float2 f = (uv-boxes[i].xy)/boxes[i].zw;
        float weight = 1-smoothstep(.36f,.49f,length(f*float2(1.09f,.96f)));
        if (weight>mask) { mask=weight; width=boxes[i].z*size.x; }
    }
    if (mask<=0) return;
    constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
    mask *= smoothstep(.18f,.8f,person.sample(s,uv).r)*smoothstep(.002f,.026f,c.z)
          * (1-smoothstep(.02f,.075f,c.y))*smoothstep(.04f,.17f,c.x)*(1-smoothstep(.86f,.99f,c.x));
    if (mask<=0) return;
    float3 lab = skinLab(c.xyz);
    float2 chroma = 0, gradient = 0;
    float total = 0, norm = 0;
    int stepPx = max(1,int(round(width*.006f)));
    for (int j=-2;j<=2;++j) for (int i=-2;i<=2;++i) {
        int2 delta = int2(i,j);
        uint2 q = uint2(clamp(p+delta*stepPx,int2(0),size-1));
        float w = exp(-.32f*dot(float2(delta),float2(delta)));
        w *= 1.f-excluded.read(q).r;
        norm += w;
        float3 neighbor = skinLab(src.read(q).xyz);
        float3 diff = neighbor-lab;
        gradient += w*float2(delta)*diff.x;
        w *= exp(-.009f*diff.x*diff.x-.006f*dot(diff.yz,diff.yz));
        chroma += w*neighbor.yz;
        total += w;
    }
    // Preserve the center pixel's lightness detail. Only chroma is averaged.
    float edge = length(gradient)/norm;
    float mid = saturate(lab.x*.01f);
    mid = 4.f*mid*(1.f-mid);
    lab.yz = mix(lab.yz,chroma/total,.78f);
    lab.x += 4.3f*mid*mid;
    lab.y += 1.65f*smoothstep(.75f,4.f,edge)*(1-smoothstep(8.f,18.f,edge))*mid;
    mask *= 1.f-protection;
    dst.write(float4(mix(c.xyz,skinYCC(lab),mask*u.x),c.w),id);
}

// MARK: - Whole-Image Periodic Pattern Removal

struct PeriodicDemodParams {
    uint width; uint height; uint D; uint cw; uint ch; uint pad;
    float2 f0;   // the line
    float2 f1;   // background beside it
    float2 f2;   // background on the other side
};

/// One thread per D×D cell: sums (plane − smooth)·e^{-iθ} for three frequencies, plus the pixel count.
kernel void periodicDemod(
    texture2d<float, access::read> plane [[texture(0)]],
    texture2d<float, access::read> smooth [[texture(1)]],
    device float *cells [[buffer(0)]],
    constant PeriodicDemodParams &p [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.cw || gid.y >= p.ch) return;
    float a0r = 0, a0i = 0, a1r = 0, a1i = 0, a2r = 0, a2i = 0, n = 0;
    uint x0 = gid.x * p.D, y0 = gid.y * p.D;
    uint x1 = min(x0 + p.D, p.width), y1 = min(y0 + p.D, p.height);
    for (uint y = y0; y < y1; y++) {
        for (uint x = x0; x < x1; x++) {
            float v = plane.read(uint2(x, y)).r - smooth.read(uint2(x, y)).r;
            float2 pos = float2(x, y);
            float c, s;
            s = sincos(6.28318530718f * fract(dot(p.f0, pos)), c); a0r += v * c; a0i -= v * s;
            s = sincos(6.28318530718f * fract(dot(p.f1, pos)), c); a1r += v * c; a1i -= v * s;
            s = sincos(6.28318530718f * fract(dot(p.f2, pos)), c); a2r += v * c; a2i -= v * s;
            n += 1;
        }
    }
    device float *o = cells + (gid.y * p.cw + gid.x) * 7;
    o[0] = a0r; o[1] = a0i; o[2] = a1r; o[3] = a1i; o[4] = a2r; o[5] = a2i; o[6] = n;
}

struct PeriodicSynthParams {
    uint width; uint height; uint cw; uint ch;
    float D; float factor;
    float2 f;
};

/// plane −= factor·Re(c·e^{iθ}), with the local amplitude c interpolated between cell centres.
kernel void periodicSynth(
    texture2d<float, access::read_write> plane [[texture(0)]],
    device const float2 *amp [[buffer(0)]],
    constant PeriodicSynthParams &p [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= p.width || gid.y >= p.height) return;
    float gx = clamp((float(gid.x) + 0.5f) / p.D - 0.5f, 0.0f, float(p.cw - 1));
    float gy = clamp((float(gid.y) + 0.5f) / p.D - 0.5f, 0.0f, float(p.ch - 1));
    uint x0 = uint(gx), y0 = uint(gy);
    uint x1 = min(x0 + 1, p.cw - 1), y1 = min(y0 + 1, p.ch - 1);
    float tx = gx - float(x0), ty = gy - float(y0);
    float2 c = mix(mix(amp[y0 * p.cw + x0], amp[y0 * p.cw + x1], tx),
                   mix(amp[y1 * p.cw + x0], amp[y1 * p.cw + x1], tx), ty);
    float cs;
    float sn = sincos(6.28318530718f * fract(dot(p.f, float2(gid))), cs);
    float v = plane.read(gid).r;
    plane.write(float4(v - p.factor * (c.x * cs - c.y * sn)), gid);
}
