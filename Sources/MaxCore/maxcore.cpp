// MaxCore implementation. Standard C++17, no platform headers.
#include "maxcore.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <complex>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <thread>
#include <vector>

namespace {
const double kPi = 3.14159265358979323846;
inline double dbOf(double lin) { return lin > 1e-10 ? 20.0 * std::log10(lin) : -200.0; }
}

// =============================================================== peaks
struct mc_peaks {
    int ch = 2;
    std::mutex m;
    std::vector<float> mn, mx;          // completed buckets, ch values each
    std::vector<float> sq;              // sum of squares per completed bucket, ch values each
    int64_t frames = 0;
    float curMin[8], curMax[8];
    double curSq[8];
    int curCount = 0;
};

mc_peaks* mc_peaks_create(int channels) {
    auto* p = new mc_peaks();
    p->ch = std::max(1, std::min(8, channels));
    for (int c = 0; c < 8; ++c) { p->curMin[c] = 0; p->curMax[c] = 0; p->curSq[c] = 0; }
    return p;
}
void mc_peaks_free(mc_peaks* p) { delete p; }

void mc_peaks_append(mc_peaks* p, const float* d, int64_t frames) {
    if (!p || !d || frames <= 0) return;
    std::lock_guard<std::mutex> g(p->m);
    const int ch = p->ch;
    for (int64_t i = 0; i < frames; ++i) {
        const float* f = d + i * ch;
        if (p->curCount == 0) for (int c = 0; c < ch; ++c) { p->curMin[c] = f[c]; p->curMax[c] = f[c]; p->curSq[c] = 0; }
        else for (int c = 0; c < ch; ++c) {
            if (f[c] < p->curMin[c]) p->curMin[c] = f[c];
            if (f[c] > p->curMax[c]) p->curMax[c] = f[c];
        }
        for (int c = 0; c < ch; ++c) p->curSq[c] += (double)f[c] * f[c];
        if (++p->curCount == MC_PEAK_BASE) {
            for (int c = 0; c < ch; ++c) { p->mn.push_back(p->curMin[c]); p->mx.push_back(p->curMax[c]); p->sq.push_back((float)p->curSq[c]); }
            p->curCount = 0;
        }
    }
    p->frames += frames;
}
int64_t mc_peaks_frames(mc_peaks* p) {
    if (!p) return 0;
    std::lock_guard<std::mutex> g(p->m);
    return p->frames;
}

void mc_peaks_query(mc_peaks* p, const float* samples, int64_t start, int64_t end,
                    int buckets, int channel, float* outMin, float* outMax) {
    if (!p || buckets <= 0 || !outMin || !outMax) return;
    std::lock_guard<std::mutex> g(p->m);
    const int ch = p->ch;
    const int c0 = (channel < 0 || channel >= ch) ? 0 : channel;
    const int c1 = (channel < 0 || channel >= ch) ? ch : channel + 1;
    const int64_t total = p->frames;
    const int64_t done = (int64_t)(p->mn.size() / (size_t)ch);          // completed buckets
    const double span = (double)(end - start) / (double)buckets;
    for (int b = 0; b < buckets; ++b) {
        int64_t f0 = start + (int64_t)std::floor(span * b);
        int64_t f1 = start + (int64_t)std::floor(span * (b + 1));
        if (f1 <= f0) f1 = f0 + 1;
        float lo = 0, hi = 0; bool any = false;
        if (f0 < 0) f0 = 0;
        if (f1 > total) f1 = total;
        if (f1 > f0) {
            const bool direct = samples && (f1 - f0) < 2 * MC_PEAK_BASE;
            if (direct) {
                for (int64_t i = f0; i < f1; ++i)
                    for (int c = c0; c < c1; ++c) {
                        float v = samples[i * ch + c];
                        if (!any) { lo = hi = v; any = true; }
                        else { if (v < lo) lo = v; if (v > hi) hi = v; }
                    }
            } else {
                int64_t k0 = f0 / MC_PEAK_BASE, k1 = (f1 + MC_PEAK_BASE - 1) / MC_PEAK_BASE;
                for (int64_t k = k0; k < k1; ++k) {
                    for (int c = c0; c < c1; ++c) {
                        float a, z;
                        if (k < done) { a = p->mn[(size_t)(k * ch + c)]; z = p->mx[(size_t)(k * ch + c)]; }
                        else if (k == done && p->curCount > 0) { a = p->curMin[c]; z = p->curMax[c]; }
                        else continue;
                        if (!any) { lo = a; hi = z; any = true; }
                        else { if (a < lo) lo = a; if (z > hi) hi = z; }
                    }
                }
            }
        }
        outMin[b] = any ? lo : 0.0f;
        outMax[b] = any ? hi : 0.0f;
    }
}

void mc_peaks_query_rms(mc_peaks* p, const float* samples, int64_t start, int64_t end,
                        int buckets, int channel, float* outRms) {
    if (!p || buckets <= 0 || !outRms) return;
    std::lock_guard<std::mutex> g(p->m);
    const int ch = p->ch;
    const int c0 = (channel < 0 || channel >= ch) ? 0 : channel;
    const int c1 = (channel < 0 || channel >= ch) ? ch : channel + 1;
    const int64_t total = p->frames;
    const int64_t done = (int64_t)(p->sq.size() / (size_t)ch);
    const double span = (double)(end - start) / (double)buckets;
    for (int b = 0; b < buckets; ++b) {
        int64_t f0 = start + (int64_t)std::floor(span * b);
        int64_t f1 = start + (int64_t)std::floor(span * (b + 1));
        if (f1 <= f0) f1 = f0 + 1;
        if (f0 < 0) f0 = 0;
        if (f1 > total) f1 = total;
        double sum = 0; int64_t n = 0;
        if (f1 > f0) {
            const bool direct = samples && (f1 - f0) < 2 * MC_PEAK_BASE;
            if (direct) {
                for (int64_t i = f0; i < f1; ++i)
                    for (int c = c0; c < c1; ++c) { double v = samples[i * ch + c]; sum += v * v; }
                n = f1 - f0;
            } else {
                int64_t k0 = f0 / MC_PEAK_BASE, k1 = (f1 + MC_PEAK_BASE - 1) / MC_PEAK_BASE;
                for (int64_t k = k0; k < k1; ++k) {
                    int64_t cnt = MC_PEAK_BASE;
                    for (int c = c0; c < c1; ++c) {
                        if (k < done) sum += p->sq[(size_t)(k * ch + c)];
                        else if (k == done && p->curCount > 0) { sum += p->curSq[c]; cnt = p->curCount; }
                        else { cnt = 0; break; }
                    }
                    n += cnt;
                }
            }
        }
        outRms[b] = n > 0 ? (float)std::sqrt(sum / ((double)n * (double)(c1 - c0))) : 0.0f;
    }
}

// =============================================================== loudness (BS.1770-4 / EBU R128)
namespace {
struct Biquad {
    double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0, z1 = 0, z2 = 0;
    inline double run(double x) {
        double y = b0 * x + z1;
        z1 = b1 * x - a1 * y + z2;
        z2 = b2 * x - a2 * y;
        return y;
    }
};
const int kTpPhases = 4, kTpTaps = 12;      // 48-tap polyphase interpolator
struct TpFir {
    double h[kTpPhases][kTpTaps];
    TpFir() {
        const int N = kTpPhases * kTpTaps;
        double full[kTpPhases * kTpTaps];
        for (int n = 0; n < N; ++n) {
            double t = (n - (N - 1) / 2.0) / kTpPhases;
            double s = std::fabs(t) < 1e-12 ? 1.0 : std::sin(kPi * t) / (kPi * t);
            double w = 0.5 - 0.5 * std::cos(2.0 * kPi * (n + 0.5) / N);       // Hann
            full[n] = s * w;
        }
        for (int ph = 0; ph < kTpPhases; ++ph) {
            double sum = 0;
            for (int k = 0; k < kTpTaps; ++k) sum += full[ph + kTpPhases * k];
            for (int k = 0; k < kTpTaps; ++k) h[ph][k] = full[ph + kTpPhases * k] / sum;
        }
    }
};
const TpFir& tpFir() { static TpFir f; return f; }
}

struct mc_loud {
    int ch = 2;
    double rate = 48000;
    Biquad shelf[2], hp[2];
    int64_t subLen = 4800, subPos = 0;       // 100 ms
    double subSum = 0;                        // sum of weighted squares in the running sub-block
    std::vector<double> sub;                  // mean square per 100 ms (channels summed)
    double hist[2][kTpTaps];
    int histPos = 0;
    double truePeak = 0, samplePeak = 0;
    int64_t clipped = 0, pos = 0;
    int64_t runStart = -1; int runLen = 0;
    std::vector<int64_t> rs, re;
    std::mutex m;
};

mc_loud* mc_loud_create(int channels, double sampleRate) {
    auto* l = new mc_loud();
    l->ch = std::max(1, std::min(2, channels));
    l->rate = sampleRate > 1000 ? sampleRate : 48000;
    l->subLen = (int64_t)std::llround(l->rate * 0.1);
    for (int c = 0; c < 2; ++c) {
        // stage 1: high shelf (+4 dB above ~1.7 kHz)
        {
            double f0 = 1681.974450955533, G = 3.999843853973347, Q = 0.7071752369554196;
            double K = std::tan(kPi * f0 / l->rate), Vh = std::pow(10.0, G / 20.0), Vb = std::pow(Vh, 0.4996667741545416);
            double a0 = 1.0 + K / Q + K * K;
            Biquad& b = l->shelf[c];
            b.b0 = (Vh + Vb * K / Q + K * K) / a0; b.b1 = 2.0 * (K * K - Vh) / a0; b.b2 = (Vh - Vb * K / Q + K * K) / a0;
            b.a1 = 2.0 * (K * K - 1.0) / a0; b.a2 = (1.0 - K / Q + K * K) / a0;
        }
        // stage 2: high-pass (~38 Hz)
        {
            double f0 = 38.13547087602444, Q = 0.5003270373238773;
            double K = std::tan(kPi * f0 / l->rate), a0 = 1.0 + K / Q + K * K;
            Biquad& b = l->hp[c];
            b.b0 = 1.0; b.b1 = -2.0; b.b2 = 1.0;
            b.a1 = 2.0 * (K * K - 1.0) / a0; b.a2 = (1.0 - K / Q + K * K) / a0;
        }
        for (int k = 0; k < kTpTaps; ++k) l->hist[c][k] = 0;
    }
    return l;
}
void mc_loud_free(mc_loud* l) { delete l; }

void mc_loud_feed(mc_loud* l, const float* d, int64_t frames, int stride) {
    if (!l || !d || frames <= 0) return;
    if (stride < l->ch) stride = l->ch;
    std::lock_guard<std::mutex> g(l->m);
    const TpFir& fir = tpFir();
    for (int64_t i = 0; i < frames; ++i) {
        bool clip = false;
        for (int c = 0; c < l->ch; ++c) {
            double x = d[i * stride + c];
            if (!std::isfinite(x)) x = 0;                 // one bad sample must not poison the filters
            double ax = std::fabs(x);
            if (ax > l->samplePeak) l->samplePeak = ax;
            if (ax >= 0.9999) { clip = true; ++l->clipped; }
            double y = l->hp[c].run(l->shelf[c].run(x));
            l->subSum += y * y;
            // true peak
            l->hist[c][l->histPos] = x;
            for (int ph = 0; ph < kTpPhases; ++ph) {
                double acc = 0; int idx = l->histPos;
                for (int k = 0; k < kTpTaps; ++k) { acc += fir.h[ph][k] * l->hist[c][idx]; idx = idx == 0 ? kTpTaps - 1 : idx - 1; }
                acc = std::fabs(acc);
                if (acc > l->truePeak) l->truePeak = acc;
            }
        }
        l->histPos = (l->histPos + 1) % kTpTaps;
        if (clip) { if (l->runLen == 0) l->runStart = l->pos; ++l->runLen; }
        else if (l->runLen > 0) {
            if (l->runLen >= 2) {
                int64_t gap = (int64_t)(l->rate * 0.05);
                if (!l->re.empty() && l->runStart - l->re.back() < gap) l->re.back() = l->pos;
                else if (l->rs.size() < 4000) { l->rs.push_back(l->runStart); l->re.push_back(l->pos); }
            }
            l->runLen = 0;
        }
        ++l->pos;
        if (++l->subPos == l->subLen) { l->sub.push_back(l->subSum / (double)l->subLen); l->subSum = 0; l->subPos = 0; }
    }
}

namespace {
// a clipped stretch that runs up to the end of the audio has no following clean sample to close it
void closeOpenRun(mc_loud* l) {
    if (l->runLen >= 2) {
        int64_t gap = (int64_t)(l->rate * 0.05);
        if (!l->re.empty() && l->runStart - l->re.back() < gap) l->re.back() = l->pos;
        else if (l->rs.size() < 4000) { l->rs.push_back(l->runStart); l->re.push_back(l->pos); }
    }
    l->runLen = 0;
}
}

mc_loudness mc_loud_finish(mc_loud* l) {
    mc_loudness r{};
    r.integratedLUFS = -200; r.loudnessRange = 0; r.truePeakDb = -200; r.samplePeakDb = -200;
    if (!l) return r;
    std::lock_guard<std::mutex> g(l->m);
    closeOpenRun(l);
    r.truePeakDb = dbOf(std::max(l->truePeak, l->samplePeak));
    r.samplePeakDb = dbOf(l->samplePeak);
    r.clippedSamples = l->clipped;
    r.clipRegions = (int32_t)l->rs.size();
    const auto& s = l->sub;
    auto loud = [](double ms) { return ms > 1e-12 ? -0.691 + 10.0 * std::log10(ms) : -200.0; };
    // integrated: 400 ms blocks, 100 ms hop
    std::vector<double> blocks;
    for (size_t i = 0; i + 4 <= s.size(); ++i) blocks.push_back((s[i] + s[i + 1] + s[i + 2] + s[i + 3]) / 4.0);
    if (blocks.empty() && !s.empty()) { double a = 0; for (double v : s) a += v; blocks.push_back(a / s.size()); }
    {
        double sum = 0; int n = 0;
        for (double b : blocks) if (loud(b) > -70.0) { sum += b; ++n; }
        if (n > 0) {
            double rel = loud(sum / n) - 10.0;
            double sum2 = 0; int n2 = 0;
            for (double b : blocks) { double lb = loud(b); if (lb > -70.0 && lb > rel) { sum2 += b; ++n2; } }
            if (n2 > 0) r.integratedLUFS = loud(sum2 / n2);
        }
    }
    // loudness range: 3 s blocks, 100 ms hop, gates -70 absolute and -20 relative, 10th..95th percentile
    {
        std::vector<double> st;
        for (size_t i = 0; i + 30 <= s.size(); ++i) { double a = 0; for (int k = 0; k < 30; ++k) a += s[i + k]; st.push_back(a / 30.0); }
        double sum = 0; int n = 0;
        for (double b : st) if (loud(b) > -70.0) { sum += b; ++n; }
        if (n > 1) {
            double rel = loud(sum / n) - 20.0;
            std::vector<double> v;
            for (double b : st) { double lb = loud(b); if (lb > -70.0 && lb > rel) v.push_back(lb); }
            if (v.size() > 1) {
                std::sort(v.begin(), v.end());
                double lo = v[(size_t)std::llround(0.10 * (v.size() - 1))], hi = v[(size_t)std::llround(0.95 * (v.size() - 1))];
                r.loudnessRange = hi - lo;
            }
        }
    }
    return r;
}

int mc_loud_clip_regions(mc_loud* l, int64_t* starts, int64_t* ends, int max) {
    if (!l || !starts || !ends || max <= 0) return 0;
    std::lock_guard<std::mutex> g(l->m);
    closeOpenRun(l);
    int n = (int)std::min<size_t>((size_t)max, l->rs.size());
    for (int i = 0; i < n; ++i) { starts[i] = l->rs[(size_t)i]; ends[i] = l->re[(size_t)i]; }
    return n;
}

// =============================================================== FFT + shared helpers
namespace {
void fft(std::vector<std::complex<double>>& a) {
    const size_t n = a.size();
    for (size_t i = 1, j = 0; i < n; ++i) {
        size_t bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) std::swap(a[i], a[j]);
    }
    for (size_t len = 2; len <= n; len <<= 1) {
        double ang = -2.0 * kPi / (double)len;
        std::complex<double> wl(std::cos(ang), std::sin(ang));
        for (size_t i = 0; i < n; i += len) {
            std::complex<double> w(1, 0);
            for (size_t j = 0; j < len / 2; ++j) {
                auto u = a[i + j], v = a[i + j + len / 2] * w;
                a[i + j] = u + v; a[i + j + len / 2] = u - v;
                w *= wl;
            }
        }
    }
}
// mono mix of the middle `maxSeconds`, decimated to about 11 kHz (box average); returns the new rate
double monoDecimated(const float* d, int64_t frames, int ch, double rate, double maxSeconds, std::vector<float>& out) {
    out.clear();
    if (!d || frames <= 0 || ch <= 0 || !(rate > 0) || !std::isfinite(rate) || rate > 1e7) return 0;
    int D = (int)std::llround(rate / 11025.0); if (D < 1) D = 1;
    int64_t want = (int64_t)(maxSeconds * rate);
    int64_t start = 0, len = frames;
    if (frames > want) { start = (frames - want) / 2; len = want; }
    out.reserve((size_t)(len / D + 1));
    for (int64_t i = start; i + D <= start + len; i += D) {
        double acc = 0;
        for (int k = 0; k < D; ++k) { const float* f = d + (i + k) * ch; for (int c = 0; c < ch; ++c) acc += f[c]; }
        out.push_back((float)(acc / (D * ch)));
    }
    return rate / D;
}
}

// =============================================================== tempo
double mc_detect_bpm(const float* d, int64_t frames, int ch, double rate, double* confidence) {
    if (confidence) *confidence = 0;
    std::vector<float> x;
    double sr = monoDecimated(d, frames, ch, rate, 120.0, x);
    const int N = 512, H = 128;
    if (sr <= 0 || x.size() < (size_t)(N * 8)) return 0;
    const double fr = sr / H;
    std::vector<double> win(N);
    for (int i = 0; i < N; ++i) win[i] = 0.5 - 0.5 * std::cos(2.0 * kPi * i / N);
    std::vector<std::complex<double>> buf(N);
    std::vector<double> prev(N / 2, 0.0), onset, onsetLow;
    const int lowBins = std::max(3, (int)(220.0 / (sr / N)));          // the bass drum lives below ~200 Hz
    for (size_t p = 0; p + N <= x.size(); p += H) {
        for (int i = 0; i < N; ++i) buf[i] = std::complex<double>(x[p + i] * win[i], 0.0);
        fft(buf);
        double flux = 0, low = 0;
        for (int k = 1; k < N / 2; ++k) {
            double m = std::log1p(100.0 * std::abs(buf[k]));
            double df = m - prev[k];
            if (df > 0) { flux += df; if (k <= lowBins) low += df; }
            prev[k] = m;
        }
        onset.push_back(flux);
        onsetLow.push_back(low);
    }
    const size_t T = onset.size();
    if (T < 200) return 0;
    onset[0] = 0; onsetLow[0] = 0;
    // remove the slow trend (0.5 s moving average), keep the positive part
    auto detrend = [&](std::vector<double>& o) {
        int w = (int)(fr * 0.25);
        std::vector<double> o2(T);
        double run = 0; int cnt = 0; size_t lo = 0, hi = 0;
        for (size_t t = 0; t < T; ++t) {
            size_t wantHi = std::min(T, t + (size_t)w + 1), wantLo = t > (size_t)w ? t - (size_t)w : 0;
            while (hi < wantHi) { run += o[hi++]; ++cnt; }
            while (lo < wantLo) { run -= o[lo++]; --cnt; }
            double v = o[t] - run / std::max(1, cnt);
            o2[t] = v > 0 ? v : 0;
        }
        o.swap(o2);
    };
    detrend(onset); detrend(onsetLow);
    // autocorrelation up to 8 beats of the slowest tempo; the low band is added with extra weight, because the
    // bass drum marks the beat while hi-hats repeat on every subdivision
    const int maxLag = std::min((int)T - 1, (int)(fr * 60.0 / 55.0 * 4.0) + 2);
    std::vector<double> ac((size_t)maxLag + 1, 0.0);
    bool anyOnsets = false;
    auto autocorr = [&](const std::vector<double>& o, double weight) {
        double e = 0; for (double v : o) e += v * v;
        e /= (double)T;
        if (e <= 1e-6) return;                       // no onsets in this band (a held tone, silence)
        anyOnsets = true;
        for (int lag = 1; lag <= maxLag; ++lag) {
            double a = 0;
            for (size_t t = 0; t + (size_t)lag < T; ++t) a += o[t] * o[t + (size_t)lag];
            ac[(size_t)lag] += weight * a / (double)(T - (size_t)lag) / e;
        }
    };
    autocorr(onset, 1.0);
    autocorr(onsetLow, 1.5);
    if (!anyOnsets) return 0;
    // Catmull-Rom between lags: a straight line would pull every maximum onto the lag grid
    auto acAt = [&](double lag) -> double {
        if (lag < 1 || lag >= maxLag) return 0;
        int i = (int)lag; double f = lag - i;
        double p1 = ac[(size_t)i], p2 = ac[(size_t)i + 1];
        double p0 = i >= 2 ? ac[(size_t)i - 1] : p1, p3 = i + 2 <= maxLag ? ac[(size_t)i + 2] : p2;
        return p1 + 0.5 * f * (p2 - p0 + f * (2 * p0 - 5 * p1 + 4 * p2 - p3 + f * (3 * (p1 - p2) + p3 - p0)));
    };
    auto score = [&](double bpm) -> double {
        double L = fr * 60.0 / bpm;
        double s = acAt(L) + 0.8 * acAt(2 * L) + 0.6 * acAt(3 * L) + 0.5 * acAt(4 * L);
        double o = std::log2(bpm / 120.0) / 0.9;
        return s * std::exp(-0.5 * o * o);
    };
    double best = 0, bestScore = -1, total = 0; int n = 0;
    for (double bpm = 60.0; bpm <= 200.0; bpm += 0.5) {
        double s = score(bpm); total += s; ++n;
        if (s > bestScore) { bestScore = s; best = bpm; }
    }
    if (bestScore <= 0) return 0;
    // A strong repetition at a third of the beat (which straight time does not have) means the comb locked on
    // 2/3 or 4/3 of the tempo (fast tracks, sixteenth hi-hats): try the two real candidates.
    {
        double L = fr * 60.0 / best;
        auto localMax = [&](double lag) { double m = 0; for (double o = -0.6; o <= 0.6; o += 0.2) m = std::max(m, acAt(lag + o)); return m; };
        if (L / 3.0 >= 2.0 && localMax(L / 3.0) > 0.5 * localMax(L)) {
            double cands[2] = { best * 1.5, best * 0.75 };
            double cb = 0, cs = -1;
            for (double c : cands) {
                if (c < 60.0 || c > 200.0) continue;
                double bestLocal = -1, at = c;
                for (double b = c - 1.5; b <= c + 1.5; b += 0.25) { double sc = score(b); if (sc > bestLocal) { bestLocal = sc; at = b; } }
                if (bestLocal > cs) { cs = bestLocal; cb = at; }
            }
            // only when the candidate explains the rhythm about as well: compound time (6/8, 12/8) really has thirds
            if (cs > 0.9 * bestScore) best = cb;
        }
    }
    double fine = best, fineScore = -1;
    for (double bpm = best - 0.75; bpm <= best + 0.75; bpm += 0.01) {
        double L = fr * 60.0 / bpm;
        double s = acAt(L) + acAt(2 * L) + acAt(3 * L) + acAt(4 * L);
        if (s > fineScore) { fineScore = s; fine = bpm; }
    }
    if (confidence) {
        double mean = total / std::max(1, n);
        double c = mean > 0 ? (bestScore / mean - 1.0) / 4.0 : 0;
        *confidence = std::max(0.0, std::min(1.0, c));
    }
    return fine;
}

// =============================================================== key
namespace {
const char* kNames[24] = { "C major", "C# major", "D major", "D# major", "E major", "F major", "F# major", "G major",
                           "G# major", "A major", "A# major", "B major",
                           "C minor", "C# minor", "D minor", "D# minor", "E minor", "F minor", "F# minor", "G minor",
                           "G# minor", "A minor", "A# minor", "B minor" };
const char* kCamelot[24] = { "8B", "3B", "10B", "5B", "12B", "7B", "2B", "9B", "4B", "11B", "6B", "1B",
                             "5A", "12A", "7A", "2A", "9A", "4A", "11A", "6A", "1A", "8A", "3A", "10A" };
}
const char* mc_key_name(int key) { return (key >= 0 && key < 24) ? kNames[key] : ""; }
const char* mc_key_camelot(int key) { return (key >= 0 && key < 24) ? kCamelot[key] : ""; }

int mc_detect_key(const float* d, int64_t frames, int ch, double rate, double* confidence) {
    if (confidence) *confidence = 0;
    std::vector<float> x;
    double sr = monoDecimated(d, frames, ch, rate, 180.0, x);
    const int N = 8192, H = 4096;
    if (sr <= 0 || x.size() < (size_t)(N * 2)) return -1;
    std::vector<double> win(N);
    for (int i = 0; i < N; ++i) win[i] = 0.5 - 0.5 * std::cos(2.0 * kPi * i / N);
    std::vector<std::complex<double>> buf(N);
    double chroma[12] = { 0 };
    std::vector<int> pc(N / 2, -1);
    std::vector<double> wt(N / 2, 0.0);          // how close the bin sits to the centre of its semitone
    for (int k = 1; k < N / 2; ++k) {
        double f = k * sr / N;
        if (f < 55.0 || f > 1760.0) continue;
        double m = 69.0 + 12.0 * std::log2(f / 440.0);
        int midi = (int)std::llround(m);
        double off = std::fabs(m - midi);        // 0..0.5 semitone
        pc[(size_t)k] = ((midi % 12) + 12) % 12;
        double c = std::cos(off * kPi);          // 1 at the centre, 0 at the edge
        wt[(size_t)k] = c * c;
    }
    std::vector<double> mag(N / 2);
    double eAll = 0, eBand = 0, eTonal = 0;
    for (size_t p = 0; p + N <= x.size(); p += H) {
        for (int i = 0; i < N; ++i) buf[i] = std::complex<double>(x[p + i] * win[i], 0.0);
        fft(buf);
        for (int k = 0; k < N / 2; ++k) {
            mag[(size_t)k] = std::abs(buf[k]);
            double e = mag[(size_t)k] * mag[(size_t)k];
            eAll += e; if (pc[(size_t)k] >= 0) eBand += e;
        }
        // tonal peaks only: a local maximum that stands well above the spectrum around it
        // (drums and noise make many small peaks; they must not be counted as notes)
        const int W = 24;
        double run = 0; int lo = 0, hi = 0;
        for (int k = 2; k < N / 2 - 1; ++k) {
            int wantLo = std::max(1, k - W), wantHi = std::min(N / 2, k + W + 1);
            while (hi < wantHi) run += mag[(size_t)hi++];
            while (lo < wantLo) run -= mag[(size_t)lo++];
            if (pc[(size_t)k] < 0) continue;
            double m = mag[(size_t)k], local = run / (double)(hi - lo);
            if (m > mag[(size_t)k - 1] && m >= mag[(size_t)k + 1] && m > 3.0 * local) {
                chroma[pc[(size_t)k]] += std::sqrt(m - local) * wt[(size_t)k];
                eTonal += m * m;
            }
        }
    }
    double total = 0; for (double v : chroma) total += v;
    if (total <= 1e-9) return -1;
    // no key for material without notes (noise, DC, drums alone): the peaks must carry real energy
    if (!(eBand > 1e-7 * eAll) || !(eTonal > 0.04 * eBand)) return -1;
    // key profiles after Sha'ath (2011), tuned on popular and electronic music
    static const double maj[12] = { 6.6, 2.0, 3.5, 2.3, 4.6, 4.0, 2.5, 5.2, 2.4, 3.7, 2.3, 3.4 };
    static const double min_[12] = { 6.5, 2.7, 3.5, 5.4, 2.6, 3.5, 2.5, 5.2, 4.0, 2.7, 4.3, 3.2 };
    auto corr = [&](const double* prof, int root) {
        double mx = 0, my = 0;
        for (int i = 0; i < 12; ++i) { mx += chroma[i]; my += prof[i]; }
        mx /= 12; my /= 12;
        double sxy = 0, sxx = 0, syy = 0;
        for (int i = 0; i < 12; ++i) {
            double a = chroma[(i + root) % 12] - mx, b = prof[i] - my;
            sxy += a * b; sxx += a * a; syy += b * b;
        }
        return (sxx > 0 && syy > 0) ? sxy / std::sqrt(sxx * syy) : 0.0;
    };
    int best = -1; double bs = -2, second = -2;
    for (int k = 0; k < 24; ++k) {
        double c = corr(k < 12 ? maj : min_, k % 12);
        if (c > bs) { second = bs; bs = c; best = k; }
        else if (c > second) second = c;
    }
    if (confidence) *confidence = std::max(0.0, std::min(1.0, (bs - second) * 4.0 + (bs > 0 ? bs * 0.5 : 0)));
    return best;
}

// =============================================================== WAV
int mc_write_wav(const char* path, const float* d, int64_t frames, int ch, double rate, int bits) {
    if (!path || !d || frames < 0 || ch < 1 || (bits != 16 && bits != 24 && bits != 32)) return -1;
    FILE* f = std::fopen(path, "wb");
    if (!f) return -2;
    const uint32_t bytesPer = (uint32_t)(bits / 8), blockAlign = bytesPer * (uint32_t)ch;
    const uint64_t dataBytes64 = (uint64_t)frames * blockAlign;
    if (dataBytes64 > 0xFFFFFF00ull) { std::fclose(f); std::remove(path); return -3; }
    const uint32_t dataBytes = (uint32_t)dataBytes64;
    auto w32 = [&](uint32_t v) { unsigned char b[4] = { (unsigned char)v, (unsigned char)(v >> 8), (unsigned char)(v >> 16), (unsigned char)(v >> 24) }; std::fwrite(b, 1, 4, f); };
    auto w16 = [&](uint16_t v) { unsigned char b[2] = { (unsigned char)v, (unsigned char)(v >> 8) }; std::fwrite(b, 1, 2, f); };
    std::fwrite("RIFF", 1, 4, f); w32(36 + dataBytes + (dataBytes & 1u)); std::fwrite("WAVE", 1, 4, f);
    std::fwrite("fmt ", 1, 4, f); w32(16); w16(bits == 32 ? 3 : 1); w16((uint16_t)ch);
    w32((uint32_t)std::llround(rate)); w32((uint32_t)std::llround(rate) * blockAlign); w16((uint16_t)blockAlign); w16((uint16_t)bits);
    std::fwrite("data", 1, 4, f); w32(dataBytes);
    std::vector<unsigned char> buf; buf.reserve(65536 * 4);
    const int64_t total = frames * ch;
    for (int64_t i = 0; i < total; ) {
        buf.clear();
        int64_t n = std::min<int64_t>(16384, total - i);
        for (int64_t k = 0; k < n; ++k) {
            float v = d[i + k];
            if (bits == 32) {
                uint32_t u; std::memcpy(&u, &v, 4);
                buf.push_back((unsigned char)u); buf.push_back((unsigned char)(u >> 8)); buf.push_back((unsigned char)(u >> 16)); buf.push_back((unsigned char)(u >> 24));
            } else if (bits == 24) {
                double s = std::max(-1.0, std::min(1.0, (double)v)) * 8388607.0;
                int32_t q = (int32_t)std::llround(s);
                buf.push_back((unsigned char)q); buf.push_back((unsigned char)(q >> 8)); buf.push_back((unsigned char)(q >> 16));
            } else {
                double s = std::max(-1.0, std::min(1.0, (double)v)) * 32767.0;
                int16_t q = (int16_t)std::llround(s);
                buf.push_back((unsigned char)q); buf.push_back((unsigned char)(q >> 8));
            }
        }
        if (std::fwrite(buf.data(), 1, buf.size(), f) != buf.size()) { std::fclose(f); std::remove(path); return -4; }
        i += n;
    }
    if ((dataBytes & 1u) != 0) std::fputc(0, f);          // RIFF chunks are padded to an even length
    bool bad = std::ferror(f) != 0;
    if (std::fclose(f) != 0) bad = true;
    if (bad) { std::remove(path); return -4; }
    return 0;
}

// =============================================================== player
namespace {
struct Track {
    const float* d = nullptr;
    int64_t frames = 0, avail = 0, cap = 0;     // cap: frames the buffer can hold (never read past it)
    int ch = 2;
    double rate = 48000;
    float gain = 1;
};
const int kFade = 128;                       // samples of the click-free fade
inline void fetch(const Track& t, double pos, float& l, float& r) {
    int64_t i = (int64_t)pos;
    if (i < 0) i = 0;
    if (i >= t.avail) { l = r = 0; return; }
    double fr = pos - (double)i;
    const float* a = t.d + i * t.ch;
    float l0 = a[0], r0 = t.ch > 1 ? a[1] : a[0];
    if (fr > 1e-9 && i + 1 < t.avail) {
        const float* b = a + t.ch;
        float l1 = b[0], r1 = t.ch > 1 ? b[1] : b[0];
        l0 = (float)(l0 + (l1 - l0) * fr); r0 = (float)(r0 + (r1 - r0) * fr);
    }
    l = l0 * t.gain; r = r0 * t.gain;
}
}

struct mc_player {
    std::atomic_flag lock = ATOMIC_FLAG_INIT;
    Track t[3];
    int active = 0;
    double engineRate = 48000;
    double pos = 0;                          // frames in the active track
    double nextPos = 0; bool xfActive = false;
    float g = 0;                             // fade envelope
    float volNow = -1;                       // volume as applied (moves to the target in small steps: no zipper noise)
    bool pendingJump = false; double jumpTo = 0; int jumpSlot = -1;
    std::atomic<double> posSec{0};
    std::atomic<int> playing{0};
    std::atomic<double> seekReq{-1};
    std::atomic<int> switchReq{-1};
    std::atomic<int> loopOn{0};
    std::atomic<double> loopA{0}, loopB{0};
    std::atomic<int> monitor{0};
    std::atomic<float> volume{1};
    std::atomic<double> xfade{0};
    std::atomic<int> event{0};
    std::atomic<float> pkL{0}, pkR{0};
    std::atomic<int> activeOut{0};
    // decode progress arrives here without taking the lock (the render applies it at the top of a block)
    std::atomic<int64_t> pendAvail[3], pendTotal[3];
    bool startClean = false;                 // a fresh track at its very start plays without the fade-in
    mc_player() { for (int i = 0; i < 3; ++i) { pendAvail[i] = -1; pendTotal[i] = -1; } }
    void acquire() { while (lock.test_and_set(std::memory_order_acquire)) std::this_thread::yield(); }
    void release() { lock.clear(std::memory_order_release); }
};

mc_player* mc_player_create(void) { return new mc_player(); }
void mc_player_free(mc_player* p) { delete p; }
void mc_player_set_rate(mc_player* p, double r) { if (!p || r < 1000) return; p->acquire(); p->engineRate = r; p->release(); }

void mc_player_set_track(mc_player* p, int slot, const float* data, int64_t frames, int64_t available,
                         int channels, double rate, float gain) {
    if (!p || slot < 0 || slot > 2) return;
    p->acquire();
    Track& t = p->t[slot];
    t.d = data; t.frames = data ? frames : 0; t.cap = t.frames; t.avail = data ? std::max<int64_t>(0, std::min(available, frames)) : 0;
    t.ch = channels < 1 ? 1 : channels; t.rate = rate > 1000 ? rate : 48000; t.gain = gain;
    p->pendAvail[slot] = -1; p->pendTotal[slot] = -1;
    if (slot == MC_SLOT_A) {
        if (p->active != MC_SLOT_B || !p->t[MC_SLOT_B].d) { p->active = MC_SLOT_A; p->activeOut = 0; }
        if (p->active == MC_SLOT_A) { p->pos = 0; p->posSec = 0; p->g = 0; p->startClean = true; }
        p->xfActive = false; p->nextPos = 0; p->pendingJump = false; p->seekReq = -1; p->switchReq = -1;
    }
    if (slot == MC_SLOT_B && !data && p->active == MC_SLOT_B) {
        p->active = MC_SLOT_A; p->activeOut = 0; p->pos = std::round(p->posSec.load() * p->t[MC_SLOT_A].rate); p->g = 0;
    }
    if (slot == MC_SLOT_NEXT) { p->xfActive = false; p->nextPos = 0; }
    p->release();
}
void mc_player_set_available(mc_player* p, int slot, int64_t frames, int64_t total) {
    if (!p || slot < 0 || slot > 2) return;
    // no lock: the audio thread must never lose a block to a progress update
    if (total > 0) p->pendTotal[slot] = total;
    p->pendAvail[slot] = frames < 0 ? 0 : frames;
}
void mc_player_set_gain(mc_player* p, int slot, float gain) {
    if (!p || slot < 0 || slot > 2 || !std::isfinite(gain)) return;
    p->acquire(); p->t[slot].gain = gain; p->release();
}
void mc_player_play(mc_player* p, int playing) { if (p) p->playing = playing ? 1 : 0; }
int mc_player_is_playing(mc_player* p) { return p ? p->playing.load() : 0; }
void mc_player_seek(mc_player* p, double s) { if (p) { if (!(s >= 0) || !std::isfinite(s)) s = 0; p->seekReq = s; p->posSec = s; } }
double mc_player_position(mc_player* p) { return p ? p->posSec.load() : 0; }
void mc_player_set_loop(mc_player* p, int on, double a, double b) {
    if (!p) return;
    if (b < a) std::swap(a, b);
    p->loopA = a; p->loopB = b; p->loopOn = on ? 1 : 0;
}
void mc_player_set_monitor(mc_player* p, int mode) { if (p) p->monitor = mode; }
void mc_player_set_active(mc_player* p, int slot) { if (p && (slot == 0 || slot == 1)) p->switchReq = slot; }
int mc_player_active(mc_player* p) { return p ? p->activeOut.load() : 0; }
void mc_player_set_volume(mc_player* p, float v) { if (p) p->volume = (v >= 0 && std::isfinite(v)) ? v : 0; }
void mc_player_set_crossfade(mc_player* p, double s) { if (p) p->xfade = s < 0 ? 0 : s; }
void mc_player_meters(mc_player* p, float* l, float* r) {
    if (!p) return;
    float a = p->pkL.exchange(0), b = p->pkR.exchange(0);
    if (l) *l = a; if (r) *r = b;
}
// events are kept as bits so that a hand-over and an end inside the same tick are both delivered (hand-over first)
int mc_player_take_event(mc_player* p) {
    if (!p) return 0;
    int e = p->event.load();
    if (e & 2) { p->event.fetch_and(~2); return MC_EVENT_ADVANCED; }
    if (e & 1) { p->event.fetch_and(~1); return MC_EVENT_ENDED; }
    return 0;
}

void mc_player_render(mc_player* p, float* outL, float* outR, int n) {
    if (!outL || !outR || n <= 0) return;
    std::memset(outL, 0, sizeof(float) * (size_t)n);
    std::memset(outR, 0, sizeof(float) * (size_t)n);
    if (!p) return;
    if (p->lock.test_and_set(std::memory_order_acquire)) return;        // being reconfigured: one silent block
    for (int s = 0; s < 3; ++s) {
        int64_t tot = p->pendTotal[s].exchange(-1), av = p->pendAvail[s].exchange(-1);
        Track& t = p->t[s];
        if (!t.d) continue;
        if (tot > 0) { t.frames = std::min(tot, t.cap); if (t.avail > t.frames) t.avail = t.frames; }
        if (av >= 0) t.avail = std::min(av, t.frames);
    }
    {
        double s = p->seekReq.exchange(-1);
        if (s >= 0) {
            // a seek during the fade of an A/B switch keeps the switch
            int target = (p->pendingJump && p->jumpSlot >= 0) ? p->jumpSlot : p->active;
            p->pendingJump = true; p->jumpTo = s * p->t[target].rate;
        }
        int sw = p->switchReq.exchange(-1);
        if (sw >= 0 && sw != p->active && p->t[sw].d) {
            int from = (p->pendingJump && p->jumpSlot >= 0) ? p->jumpSlot : p->active;
            double sec = p->pendingJump ? p->jumpTo / p->t[from].rate : p->pos / p->t[p->active].rate;
            // the other file is shorter than this position: stay where we are
            if (sec * p->t[sw].rate < (double)p->t[sw].frames - 1) { p->pendingJump = true; p->jumpSlot = sw; p->jumpTo = sec * p->t[sw].rate; }
        } else if (sw >= 0 && sw == p->active && p->pendingJump && p->jumpSlot >= 0) {
            // switched back before the switch happened
            p->jumpTo = p->jumpTo / p->t[p->jumpSlot].rate * p->t[sw].rate; p->jumpSlot = -1;
        }
    }
    bool play = p->playing.load() != 0;
    const int mon = p->monitor.load();
    const float vol = p->volume.load();
    const bool loop = p->loopOn.load() != 0;
    const double la = p->loopA.load(), lb = p->loopB.load();
    const double xfSec = p->xfade.load();
    const float fstep = 1.0f / kFade;
    if (p->volNow < 0) p->volNow = vol;
    const float vstep = 1.0f / 256.0f;
    float pkL = 0, pkR = 0;
    for (int i = 0; i < n; ++i) {
        Track* c = &p->t[p->active];
        const float target = (play && !p->pendingJump && c->d) ? 1.0f : 0.0f;
        if (p->startClean) {
            // the first samples of a file are part of the file: no fade-in when a track starts from its beginning
            if (target > 0 && p->pos == 0 && p->g == 0) p->g = 1.0f;
            if (target > 0 || p->pendingJump) p->startClean = false;
        }
        if (p->g < target) p->g = std::min(target, p->g + fstep);
        else if (p->g > target) p->g = std::max(target, p->g - fstep);
        if (p->g <= 0.0f) {
            if (p->pendingJump) {
                if (p->jumpSlot >= 0) { p->active = p->jumpSlot; p->activeOut = p->active; }
                c = &p->t[p->active];
                // whole frames: with equal rates the samples then pass through untouched (no interpolation)
                p->pos = std::round(std::max(0.0, std::min(p->jumpTo, (double)c->frames)));
                p->pendingJump = false; p->jumpSlot = -1; p->xfActive = false; p->nextPos = 0;
                continue;
            }
            if (!play) break;
        }
        if (!c->d) continue;
        const double step = c->rate / p->engineRate;
        if (loop && !p->pendingJump) {
            double a = la * c->rate, b = std::min(lb * c->rate, (double)c->frames);
            if (b - a > c->rate * 0.02 && p->pos >= b - kFade * step && p->pos < b + c->rate) {
                p->pendingJump = true; p->jumpSlot = -1; p->jumpTo = a;
            }
        }
        if (p->pos >= (double)c->frames) {
            Track& nx = p->t[MC_SLOT_NEXT];
            if (p->active == MC_SLOT_A && nx.d) {
                double carry = p->xfActive ? p->nextPos : (p->pos - (double)c->frames) / c->rate * nx.rate;
                p->t[MC_SLOT_A] = nx; nx = Track();
                p->pos = carry; p->xfActive = false; p->nextPos = 0;
                p->event.fetch_or(2);
                c = &p->t[MC_SLOT_A];
                if (p->pos >= (double)c->frames) continue;
            } else if (p->active == MC_SLOT_B && p->t[MC_SLOT_A].d && !p->pendingJump) {
                // the compare file ran out: carry on with A at the same time instead of ending
                p->pendingJump = true; p->jumpSlot = MC_SLOT_A; p->jumpTo = p->pos / c->rate * p->t[MC_SLOT_A].rate;
                continue;
            } else if (p->pendingJump) {
                continue;
            } else {
                p->pos = (double)c->frames;
                p->playing = 0; play = false; p->g = 0;
                p->event.fetch_or(1);
                break;
            }
        }
        if (p->pos >= (double)c->avail) continue;                       // still decoding: wait here
        float l, r;
        fetch(*c, p->pos, l, r);
        const double stepNow = c->rate / p->engineRate;
        if (p->active == MC_SLOT_A && xfSec > 0 && !loop && p->t[MC_SLOT_NEXT].d) {
            const Track& nx = p->t[MC_SLOT_NEXT];
            double xf = std::min(xfSec * c->rate, (double)c->frames * 0.5);
            double left = (double)c->frames - p->pos;
            // only when the next track is decoded far enough: a crossfade must not skip its beginning
            const bool ready = p->xfActive ? (double)nx.avail > p->nextPos + 1
                                           : nx.avail >= std::min(nx.frames, (int64_t)(xf / c->rate * nx.rate) + 1);
            if (left <= xf && xf > 1 && ready) {
                p->xfActive = true;
                double w = 1.0 - left / xf;
                float nl, nr; fetch(nx, p->nextPos, nl, nr);
                float ga = (float)std::cos(w * kPi * 0.5), gb = (float)std::sin(w * kPi * 0.5);
                l = l * ga + nl * gb; r = r * ga + nr * gb;
                p->nextPos += nx.rate / p->engineRate;
            }
        }
        switch (mon) {
            case MC_MON_MONO:  { float m = 0.5f * (l + r); l = r = m; break; }
            case MC_MON_LEFT:  r = l; break;
            case MC_MON_RIGHT: l = r; break;
            case MC_MON_SIDE:  { float s = 0.5f * (l - r); l = r = s; break; }
            default: break;
        }
        if (p->volNow < vol) p->volNow = std::min(vol, p->volNow + vstep);
        else if (p->volNow > vol) p->volNow = std::max(vol, p->volNow - vstep);
        const float gg = p->g * p->volNow;
        l *= gg; r *= gg;
        outL[i] = l; outR[i] = r;
        float al = std::fabs(l), ar = std::fabs(r);
        if (al > pkL) pkL = al; if (ar > pkR) pkR = ar;
        p->pos += stepNow;
    }
    {
        const Track& c = p->t[p->active];
        // a seek that has not been applied yet keeps reporting its target
        if (!p->pendingJump || p->jumpSlot >= 0) p->posSec = c.rate > 0 ? p->pos / c.rate : 0;
    }
    if (pkL > p->pkL.load()) p->pkL = pkL;
    if (pkR > p->pkR.load()) p->pkR = pkR;
    p->release();
}
