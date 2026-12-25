/*
 * DeArtifact Studio — Quantitative DSP Verification Harness
 * Mirrors the exact float32 math of:
 *   1. FFTCheckerboardProcessor (2D Radix-2 FFT + Adaptive Notch Filter)
 *   2. VAE Artifact Removal (8x8 Deblocking + Chroma Fringe + Guided Smooth)
 *   3. AI Grain Removal (Luma-Guided Chroma Joint Bilateral + Patch NLM)
 *   4. High-Frequency Artifact & Ringing Suppression (Structure Tensor Coherence + Anti-Ringing)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdint.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static inline float clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline int clampi(int v, int lo, int hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline int reflect_idx(int i, int n) {
    if (i < 0) i = -i;
    if (i >= n) i = 2 * n - 1 - i;
    return clampi(i, 0, n - 1);
}

typedef struct {
    float r, g, b;
} RGB;

typedef struct {
    float y, cb, cr;
} YCbCr;

static inline YCbCr rgb_to_ycbcr(RGB c) {
    float y = 0.2126f * c.r + 0.7152f * c.g + 0.0722f * c.b;
    float cb = (c.b - y) / 1.8556f;
    float cr = (c.r - y) / 1.5748f;
    YCbCr out = { y, cb, cr };
    return out;
}

static inline RGB ycbcr_to_rgb(YCbCr c) {
    float r = c.y + 1.5748f * c.cr;
    float g = c.y - 0.18732427f * c.cb - 0.46812427f * c.cr;
    float b = c.y + 1.8556f * c.cb;
    RGB out = { clampf(r, 0.0f, 1.0f), clampf(g, 0.0f, 1.0f), clampf(b, 0.0f, 1.0f) };
    return out;
}

// 1D Radix-2 Cooley-Tukey FFT (matches vDSP_fft2d_zip convention)
static void fft1d(float *re, float *im, int n, int inverse) {
    int j = 0;
    for (int i = 1; i < n; i++) {
        int bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            float tr = re[i]; re[i] = re[j]; re[j] = tr;
            float ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }
    for (int len = 2; len <= n; len <<= 1) {
        double ang = 2.0 * M_PI / len * (inverse ? 1.0 : -1.0);
        float wlen_r = (float)cos(ang);
        float wlen_i = (float)sin(ang);
        for (int i = 0; i < n; i += len) {
            float wr = 1.0f, wi = 0.0f;
            int half = len >> 1;
            for (int k = 0; k < half; k++) {
                float ur = re[i + k], ui = im[i + k];
                float vr = re[i + k + half] * wr - im[i + k + half] * wi;
                float vi = re[i + k + half] * wi + im[i + k + half] * wr;
                re[i + k] = ur + vr;
                im[i + k] = ui + vi;
                re[i + k + half] = ur - vr;
                im[i + k + half] = ui - vi;
                float nwr = wr * wlen_r - wi * wlen_i;
                wi = wr * wlen_i + wi * wlen_r;
                wr = nwr;
            }
        }
    }
}

static void fft2d(float *re, float *im, int w, int h, int inverse) {
    // Rows
    for (int y = 0; y < h; y++) {
        fft1d(re + y * w, im + y * w, w, inverse);
    }
    // Columns
    float *col_r = (float *)malloc(sizeof(float) * h);
    float *col_i = (float *)malloc(sizeof(float) * h);
    for (int x = 0; x < w; x++) {
        for (int y = 0; y < h; y++) {
            col_r[y] = re[y * w + x];
            col_i[y] = im[y * w + x];
        }
        fft1d(col_r, col_i, h, inverse);
        for (int y = 0; y < h; y++) {
            re[y * w + x] = col_r[y];
            im[y * w + x] = col_i[y];
        }
    }
    free(col_r);
    free(col_i);
    if (inverse) {
        float scale = 1.0f / (float)(w * h);
        for (int i = 0; i < w * h; i++) {
            re[i] *= scale;
            im[i] *= scale;
        }
    }
}

// Stage 1: 2D FFT Adaptive Notch Checkerboard Removal (single plane)
static int fft_remove_checkerboard_plane(float *plane, int w, int h,
                                         float strength, float sensitivity,
                                         float notch_sigma, float *nyquist_before,
                                         float *nyquist_after) {
    int n = w * h;
    float *re = (float *)calloc(n, sizeof(float));
    float *im = (float *)calloc(n, sizeof(float));
    memcpy(re, plane, sizeof(float) * n);

    fft2d(re, im, w, h, 0);

    // Centered log-magnitude spectrum
    float *mag = (float *)malloc(sizeof(float) * n);
    int hw = w / 2, hh = h / 2;
    for (int y = 0; y < h; y++) {
        int sy = (y + hh) % h;
        for (int x = 0; x < w; x++) {
            int sx = (x + hw) % w;
            float r = re[y * w + x];
            float ii = im[y * w + x];
            mag[sy * w + sx] = logf(1.0f + sqrtf(r * r + ii * ii));
        }
    }

    if (nyquist_before) {
        // Measure corner (Nyquist, Nyquist) peak at centered (0, 0)
        *nyquist_before = mag[0];
    }

    // Build multiplicative notch mask in centered coordinates
    float *mask = (float *)malloc(sizeof(float) * n);
    for (int i = 0; i < n; i++) mask[i] = 1.0f;

    float min_r = 0.14f * (float)(w < h ? w : h) * 0.5f;
    float z_thresh = 4.2f - 2.2f * clampf(sensitivity, 0.0f, 1.0f); // 2.0 .. 4.2 sigma
    int peaks_found = 0;
    int win = 5;

    for (int cy = 0; cy < h; cy++) {
        for (int cx = 0; cx < w; cx++) {
            float dy = (float)(cy - hh);
            float dx = (float)(cx - hw);
            float dist = sqrtf(dx * dx + dy * dy);
            if (dist < min_r) continue;
            // Protect natural horizontal/vertical DC axes near center (within +/-2px of axis unless harmonic)
            int on_axis = (fabsf(dx) <= 1.5f || fabsf(dy) <= 1.5f);
            float val = mag[cy * w + cx];

            // Compute local neighborhood ring mean & std (excluding 3x3 center)
            double sum = 0.0, sum2 = 0.0;
            int cnt = 0;
            for (int oy = -win; oy <= win; oy++) {
                for (int ox = -win; ox <= win; ox++) {
                    if (abs(ox) <= 1 && abs(oy) <= 1) continue;
                    int ny = (cy + oy + h) % h;
                    int nx = (cx + ox + w) % w;
                    float v = mag[ny * w + nx];
                    sum += v;
                    sum2 += (double)v * v;
                    cnt++;
                }
            }
            float mean = (float)(sum / cnt);
            float var = (float)(sum2 / cnt - (double)mean * mean);
            float sd = sqrtf(var > 1e-6f ? var : 1e-6f);
            float z = (val - mean) / sd;

            // Slight boost for known checkerboard harmonic loci (N/2, N/4, N/8)
            int is_harmonic = ((cx % (w / 4) == 0 || cx == 0) && (cy % (h / 4) == 0 || cy == 0));
            float req_z = is_harmonic ? (z_thresh * 0.8f) : (on_axis ? z_thresh * 1.45f : z_thresh);

            if (z > req_z && val > mean + 0.65f) {
                peaks_found++;
                int rad = (int)ceilf(notch_sigma * 3.0f);
                float inv2s2 = 1.0f / (2.0f * notch_sigma * notch_sigma);
                for (int oy = -rad; oy <= rad; oy++) {
                    for (int ox = -rad; ox <= rad; ox++) {
                        int ny = (cy + oy + h) % h;
                        int nx = (cx + ox + w) % w;
                        float d2 = (float)(ox * ox + oy * oy);
                        float g = 1.0f - strength * expf(-d2 * inv2s2);
                        if (g < mask[ny * w + nx]) mask[ny * w + nx] = g;
                    }
                }
            }
        }
    }

    // Enforce conjugate symmetry on mask and apply to FFT
    for (int y = 0; y < h; y++) {
        int sy = (y + hh) % h;
        for (int x = 0; x < w; x++) {
            int sx = (x + hw) % w;
            int csy = (h - sy) % h;
            int csx = (w - sx) % w;
            float m = fminf(mask[sy * w + sx], mask[csy * w + csx]);
            re[y * w + x] *= m;
            im[y * w + x] *= m;
        }
    }

    if (nyquist_after) {
        float r = re[hh * w + hw];
        float ii = im[hh * w + hw];
        *nyquist_after = logf(1.0f + sqrtf(r * r + ii * ii));
    }

    fft2d(re, im, w, h, 1);
    for (int i = 0; i < n; i++) {
        plane[i] = re[i];
    }

    free(re); free(im); free(mag); free(mask);
    return peaks_found;
}

// Stage 2A: VAE 8x8 Latent-Block Adaptive Deblocking
static void vae_deblock_8x8(const YCbCr *in, YCbCr *out, int w, int h, float strength, float threshold) {
    // Horizontal pass across x % 8 == 0 seams, then vertical across y % 8 == 0 seams
    YCbCr *tmp = (YCbCr *)malloc(sizeof(YCbCr) * w * h);
    memcpy(tmp, in, sizeof(YCbCr) * w * h);

    for (int y = 0; y < h; y++) {
        for (int x = 8; x < w; x += 8) {
            YCbCr p1 = in[y * w + x - 2];
            YCbCr p0 = in[y * w + x - 1];
            YCbCr q0 = in[y * w + x];
            YCbCr q1 = in[y * w + x + 1];

            float step = fabsf(q0.y - p0.y) + 0.5f * (fabsf(q0.cb - p0.cb) + fabsf(q0.cr - p0.cr));
            float inner = fabsf(p0.y - p1.y) + fabsf(q1.y - q0.y);
            if (step < threshold && inner < threshold * 1.4f && step > 1e-4f) {
                float w_blk = strength * (1.0f - step / threshold);
                float dY  = 0.25f * (q0.y - p0.y) * w_blk;
                float dCb = 0.30f * (q0.cb - p0.cb) * w_blk;
                float dCr = 0.30f * (q0.cr - p0.cr) * w_blk;
                tmp[y * w + x - 1].y  += dY;  tmp[y * w + x].y  -= dY;
                tmp[y * w + x - 1].cb += dCb; tmp[y * w + x].cb -= dCb;
                tmp[y * w + x - 1].cr += dCr; tmp[y * w + x].cr -= dCr;
                tmp[y * w + x - 2].y  += dY * 0.35f; tmp[y * w + x + 1].y -= dY * 0.35f;
            }
        }
    }

    memcpy(out, tmp, sizeof(YCbCr) * w * h);
    for (int y = 8; y < h; y += 8) {
        for (int x = 0; x < w; x++) {
            YCbCr p1 = tmp[(y - 2) * w + x];
            YCbCr p0 = tmp[(y - 1) * w + x];
            YCbCr q0 = tmp[y * w + x];
            YCbCr q1 = tmp[(y + 1) * w + x];

            float step = fabsf(q0.y - p0.y) + 0.5f * (fabsf(q0.cb - p0.cb) + fabsf(q0.cr - p0.cr));
            float inner = fabsf(p0.y - p1.y) + fabsf(q1.y - q0.y);
            if (step < threshold && inner < threshold * 1.4f && step > 1e-4f) {
                float w_blk = strength * (1.0f - step / threshold);
                float dY  = 0.25f * (q0.y - p0.y) * w_blk;
                float dCb = 0.30f * (q0.cb - p0.cb) * w_blk;
                float dCr = 0.30f * (q0.cr - p0.cr) * w_blk;
                out[(y - 1) * w + x].y  += dY;  out[y * w + x].y  -= dY;
                out[(y - 1) * w + x].cb += dCb; out[y * w + x].cb -= dCb;
                out[(y - 1) * w + x].cr += dCr; out[y * w + x].cr -= dCr;
                out[(y - 2) * w + x].y  += dY * 0.35f; out[(y + 1) * w + x].y -= dY * 0.35f;
            }
        }
    }
    free(tmp);
}

// Stage 3A: Luma-Guided Chroma Joint Bilateral Filter (AI Color Grain)
static void ai_grain_chroma_bilateral(const YCbCr *in, YCbCr *out, int w, int h,
                                      float strength, float sigma_s, float sigma_y) {
    int rad = (int)ceilf(sigma_s * 2.0f);
    if (rad < 1) rad = 1;
    if (rad > 5) rad = 5;
    float inv2ss = 1.0f / (2.0f * sigma_s * sigma_s);
    float inv2sy = 1.0f / (2.0f * sigma_y * sigma_y);

    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            YCbCr c = in[y * w + x];
            float sumCb = 0.0f, sumCr = 0.0f, wSum = 0.0f;
            for (int dy = -rad; dy <= rad; dy++) {
                int ny = reflect_idx(y + dy, h);
                for (int dx = -rad; dx <= rad; dx++) {
                    int nx = reflect_idx(x + dx, w);
                    YCbCr n = in[ny * w + nx];
                    float dY = n.y - c.y;
                    float wt = expf(-(float)(dx * dx + dy * dy) * inv2ss - (dY * dY) * inv2sy);
                    sumCb += n.cb * wt;
                    sumCr += n.cr * wt;
                    wSum += wt;
                }
            }
            float fCb = sumCb / fmaxf(wSum, 1e-6f);
            float fCr = sumCr / fmaxf(wSum, 1e-6f);
            out[y * w + x].y = c.y;
            out[y * w + x].cb = c.cb + (fCb - c.cb) * strength;
            out[y * w + x].cr = c.cr + (fCr - c.cr) * strength;
        }
    }
}

// Stage 3B: Luma Fast 3x3 Patch NLM in 7x7 Search Window
static void ai_grain_luma_nlm(const YCbCr *in, YCbCr *out, int w, int h, float strength, float h_param) {
    float inv_h2 = 1.0f / fmaxf(h_param * h_param * 9.0f, 1e-6f);
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            float sumY = 0.0f, wSum = 0.0f;
            for (int sy = -3; sy <= 3; sy++) {
                for (int sx = -3; sx <= 3; sx++) {
                    float dist2 = 0.0f;
                    for (int py = -1; py <= 1; py++) {
                        int ay = reflect_idx(y + py, h);
                        int by = reflect_idx(y + sy + py, h);
                        for (int px = -1; px <= 1; px++) {
                            int ax = reflect_idx(x + px, w);
                            int bx = reflect_idx(x + sx + px, w);
                            float d = in[ay * w + ax].y - in[by * w + bx].y;
                            dist2 += d * d;
                        }
                    }
                    float wt = expf(-dist2 * inv_h2);
                    int cy = reflect_idx(y + sy, h);
                    int cx = reflect_idx(x + sx, w);
                    sumY += in[cy * w + cx].y * wt;
                    wSum += wt;
                }
            }
            YCbCr c = in[y * w + x];
            float denY = sumY / fmaxf(wSum, 1e-6f);
            out[y * w + x].y = c.y + (denY - c.y) * strength;
            out[y * w + x].cb = c.cb;
            out[y * w + x].cr = c.cr;
        }
    }
}

// Stage 4: Structure-Tensor Coherence High-Frequency Shrinkage & Anti-Ringing
static void high_freq_suppress(const YCbCr *in, YCbCr *out, int w, int h,
                               float strength, float dering_strength, float edge_protect) {
    float *gx = (float *)calloc(w * h, sizeof(float));
    float *gy = (float *)calloc(w * h, sizeof(float));
    float *coherence = (float *)calloc(w * h, sizeof(float));

    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            int xm = reflect_idx(x - 1, w), xp = reflect_idx(x + 1, w);
            int ym = reflect_idx(y - 1, h), yp = reflect_idx(y + 1, h);
            gx[y * w + x] = 0.5f * (in[y * w + xp].y - in[y * w + xm].y);
            gy[y * w + x] = 0.5f * (in[yp * w + x].y - in[ym * w + x].y);
        }
    }

    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            float jxx = 0.0f, jxy = 0.0f, jyy = 0.0f;
            for (int dy = -2; dy <= 2; dy++) {
                int ny = reflect_idx(y + dy, h);
                for (int dx = -2; dx <= 2; dx++) {
                    int nx = reflect_idx(x + dx, w);
                    float a = gx[ny * w + nx], b = gy[ny * w + nx];
                    jxx += a * a; jxy += a * b; jyy += b * b;
                }
            }
            float trace = jxx + jyy;
            float diff = jxx - jyy;
            float disc = sqrtf(diff * diff + 4.0f * jxy * jxy);
            float coh = (disc * disc) / (trace * trace + 1e-5f);
            coherence[y * w + x] = clampf(coh, 0.0f, 1.0f);
        }
    }

    // 3x3 binomial low-pass to isolate finest high-frequency detail band
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            YCbCr c = in[y * w + x];
            float lp = 0.0f;
            float minN = 1.0f, maxN = 0.0f;
            static const float kw[3] = { 0.25f, 0.5f, 0.25f };
            for (int dy = -1; dy <= 1; dy++) {
                int ny = reflect_idx(y + dy, h);
                for (int dx = -1; dx <= 1; dx++) {
                    int nx = reflect_idx(x + dx, w);
                    float nyv = in[ny * w + nx].y;
                    lp += nyv * kw[dy + 1] * kw[dx + 1];
                    if (dx != 0 || dy != 0) {
                        if (nyv < minN) minN = nyv;
                        if (nyv > maxN) maxN = nyv;
                    }
                }
            }
            float hf = c.y - lp;
            float coh = coherence[y * w + x];
            // Strong attenuation on incoherent HF fizz, preserve coherent edges
            float suppress = strength * (1.0f - edge_protect * coh);
            float y_clean = lp + hf * (1.0f - clampf(suppress, 0.0f, 0.95f));

            // Anti-ringing soft clamp against 8-neighbor envelope
            float clamped = clampf(y_clean, minN, maxN);
            y_clean = y_clean + (clamped - y_clean) * dering_strength * (1.0f - 0.5f * coh);

            out[y * w + x].y = clampf(y_clean, 0.0f, 1.0f);
            out[y * w + x].cb = c.cb;
            out[y * w + x].cr = c.cr;
        }
    }

    free(gx); free(gy); free(coherence);
}

static float psnr_rgb(const RGB *a, const RGB *b, int n) {
    double mse = 0.0;
    for (int i = 0; i < n; i++) {
        double dr = a[i].r - b[i].r;
        double dg = a[i].g - b[i].g;
        double db = a[i].b - b[i].b;
        mse += (dr * dr + dg * dg + db * db) / 3.0;
    }
    mse /= n;
    if (mse < 1e-12) return 99.0f;
    return (float)(10.0 * log10(1.0 / mse));
}

// Deterministic pseudo-random normal
static uint32_t rng_state = 1337u;
static float rand_uniform(void) {
    rng_state = rng_state * 1664525u + 1013904223u;
    return (float)(rng_state >> 8) / 16777216.0f;
}
static float rand_normal(void) {
    float u1 = fmaxf(rand_uniform(), 1e-6f);
    float u2 = rand_uniform();
    return sqrtf(-2.0f * logf(u1)) * cosf(2.0f * (float)M_PI * u2);
}

int main(void) {
    const int W = 128, H = 128, N = W * H;
    RGB *clean = (RGB *)malloc(sizeof(RGB) * N);
    RGB *corrupted = (RGB *)malloc(sizeof(RGB) * N);
    RGB *restored = (RGB *)malloc(sizeof(RGB) * N);
    YCbCr *bufA = (YCbCr *)malloc(sizeof(YCbCr) * N);
    YCbCr *bufB = (YCbCr *)malloc(sizeof(YCbCr) * N);

    // Build synthetic photographic-like clean image (smooth sky gradient + sharp circle + diagonal ramp)
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            float fx = (float)x / W, fy = (float)y / H;
            float r = 0.25f + 0.45f * fx;
            float g = 0.30f + 0.35f * fy;
            float b = 0.45f + 0.30f * (1.0f - fx);
            float dx = x - 64.0f, dy = y - 64.0f;
            if (dx * dx + dy * dy < 28.0f * 28.0f) {
                r = 0.82f - 0.15f * fy;
                g = 0.55f + 0.10f * fx;
                b = 0.35f;
            }
            clean[y * W + x] = (RGB){ r, g, b };
        }
    }

    // Test 0: Verify lossless BT.709 RGB <-> YCbCr round-trip
    float max_rt_err = 0.0f;
    for (int i = 0; i < N; i++) {
        RGB rt = ycbcr_to_rgb(rgb_to_ycbcr(clean[i]));
        float e = fmaxf(fabsf(rt.r - clean[i].r), fmaxf(fabsf(rt.g - clean[i].g), fabsf(rt.b - clean[i].b)));
        if (e > max_rt_err) max_rt_err = e;
    }
    printf("[Test 0] BT.709 RGB<->YCbCr max round-trip error: %.2e %s\n",
           max_rt_err, max_rt_err < 1e-5f ? "PASS" : "FAIL");

    // Test 1: Checkerboard 2x2 + 4x4 periodic artifacts
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            float chk = ((x + y) % 2 == 0 ? 1.0f : -1.0f) * 0.06f
                      + ((x % 4 == 0 && y % 4 == 0) ? 0.04f : -0.01f);
            RGB c = clean[y * W + x];
            corrupted[y * W + x] = (RGB){
                clampf(c.r + chk, 0.0f, 1.0f),
                clampf(c.g + chk, 0.0f, 1.0f),
                clampf(c.b + chk, 0.0f, 1.0f)
            };
        }
    }
    float psnr_chk_in = psnr_rgb(clean, corrupted, N);
    float *planeY = (float *)malloc(sizeof(float) * N);
    for (int i = 0; i < N; i++) {
        bufA[i] = rgb_to_ycbcr(corrupted[i]);
        planeY[i] = bufA[i].y;
    }
    float nyq_b = 0, nyq_a = 0;
    int peaks = fft_remove_checkerboard_plane(planeY, W, H, 0.95f, 0.65f, 2.2f, &nyq_b, &nyq_a);
    for (int i = 0; i < N; i++) {
        bufA[i].y = clampf(planeY[i], 0.0f, 1.0f);
        restored[i] = ycbcr_to_rgb(bufA[i]);
    }
    float psnr_chk_out = psnr_rgb(clean, restored, N);
    float nyq_lin_ratio = expm1f(nyq_a) / fmaxf(expm1f(nyq_b), 1e-6f);
    printf("[Test 1] Checkerboard FFT Notch: peaks=%d | Nyquist amp %.1f%% retained | PSNR %.2f dB -> %.2f dB (+%.2f dB) %s\n",
           peaks, nyq_lin_ratio * 100.0f, psnr_chk_in, psnr_chk_out, psnr_chk_out - psnr_chk_in,
           (psnr_chk_out - psnr_chk_in > 5.0f && nyq_lin_ratio < 0.15f) ? "PASS" : "FAIL");

    // Test 2: VAE 8x8 latent block seams
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            float bx = (float)((x / 8) % 2 ? 0.025f : -0.025f);
            float by = (float)((y / 8) % 2 ? 0.020f : -0.020f);
            RGB c = clean[y * W + x];
            corrupted[y * W + x] = (RGB){
                clampf(c.r + bx + by, 0.0f, 1.0f),
                clampf(c.g + bx * 0.8f + by, 0.0f, 1.0f),
                clampf(c.b + bx + by * 0.8f, 0.0f, 1.0f)
            };
        }
    }
    // Measure boundary discontinuity energy before vs after
    for (int i = 0; i < N; i++) bufA[i] = rgb_to_ycbcr(corrupted[i]);
    double seam_before = 0.0, seam_after = 0.0;
    for (int y = 0; y < H; y++)
        for (int x = 8; x < W; x += 8)
            seam_before += fabsf(bufA[y * W + x].y - bufA[y * W + x - 1].y);
    vae_deblock_8x8(bufA, bufB, W, H, 0.90f, 0.15f);
    for (int y = 0; y < H; y++)
        for (int x = 8; x < W; x += 8)
            seam_after += fabsf(bufB[y * W + x].y - bufB[y * W + x - 1].y);
    printf("[Test 2] VAE 8x8 Deblock: seam discontinuity %.2f -> %.2f (%.1f%% reduced) %s\n",
           seam_before, seam_after, 100.0 * (1.0 - seam_after / seam_before),
           seam_after < seam_before * 0.72 ? "PASS" : "FAIL");

    // Test 3: AI Grain (luma + heavy chroma color-speckle noise)
    for (int i = 0; i < N; i++) {
        YCbCr ycc = rgb_to_ycbcr(clean[i]);
        ycc.y  = clampf(ycc.y  + rand_normal() * 0.035f, 0.0f, 1.0f);
        ycc.cb = clampf(ycc.cb + rand_normal() * 0.045f, -0.5f, 0.5f);
        ycc.cr = clampf(ycc.cr + rand_normal() * 0.045f, -0.5f, 0.5f);
        corrupted[i] = ycbcr_to_rgb(ycc);
        bufA[i] = rgb_to_ycbcr(corrupted[i]);
    }
    float psnr_grain_in = psnr_rgb(clean, corrupted, N);
    ai_grain_chroma_bilateral(bufA, bufB, W, H, 0.92f, 2.2f, 0.08f);
    ai_grain_luma_nlm(bufB, bufA, W, H, 0.85f, 0.055f);
    for (int i = 0; i < N; i++) restored[i] = ycbcr_to_rgb(bufA[i]);
    float psnr_grain_out = psnr_rgb(clean, restored, N);
    printf("[Test 3] AI Grain (Chroma Bilateral + Luma NLM): PSNR %.2f dB -> %.2f dB (+%.2f dB) %s\n",
           psnr_grain_in, psnr_grain_out, psnr_grain_out - psnr_grain_in,
           (psnr_grain_out - psnr_grain_in > 5.0f) ? "PASS" : "FAIL");

    // Test 4: High-Frequency Fizz / Oversharpening Ringing
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            float hf_noise = ((x % 2 == 0) ? 1.0f : -1.0f) * rand_uniform() * 0.055f;
            RGB c = clean[y * W + x];
            corrupted[y * W + x] = (RGB){
                clampf(c.r + hf_noise, 0.0f, 1.0f),
                clampf(c.g + hf_noise, 0.0f, 1.0f),
                clampf(c.b + hf_noise, 0.0f, 1.0f)
            };
            bufA[y * W + x] = rgb_to_ycbcr(corrupted[y * W + x]);
        }
    }
    float psnr_hf_in = psnr_rgb(clean, corrupted, N);
    high_freq_suppress(bufA, bufB, W, H, 0.85f, 0.70f, 0.75f);
    for (int i = 0; i < N; i++) restored[i] = ycbcr_to_rgb(bufB[i]);
    float psnr_hf_out = psnr_rgb(clean, restored, N);
    printf("[Test 4] High-Freq Coherence Suppress + Dering: PSNR %.2f dB -> %.2f dB (+%.2f dB) %s\n",
           psnr_hf_in, psnr_hf_out, psnr_hf_out - psnr_hf_in,
           (psnr_hf_out - psnr_hf_in > 4.0f) ? "PASS" : "FAIL");

    free(clean); free(corrupted); free(restored);
    free(bufA); free(bufB); free(planeY);
    return 0;
}
