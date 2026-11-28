// MaxCore unit tests (no framework: plain checks, exit code = failures)
#include "maxcore.h"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>
static int fails = 0, checks = 0;
#define CHECK(c) do { ++checks; if (!(c)) { ++fails; std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #c); } } while (0)
#define NEAR(a, b, e) do { ++checks; if (!(std::fabs((double)(a) - (double)(b)) <= (e))) { ++fails; std::printf("FAIL %s:%d  %s=%g vs %s=%g (tol %g)\n", __FILE__, __LINE__, #a, (double)(a), #b, (double)(b), (double)(e)); } } while (0)
static const double PI = 3.14159265358979323846;

static std::vector<float> ramp(int64_t frames) {             // L = i, R = -i (scaled), every sample unique
    std::vector<float> d((size_t)frames * 2);
    for (int64_t i = 0; i < frames; ++i) { d[(size_t)i * 2] = (float)i / (float)frames; d[(size_t)i * 2 + 1] = -(float)i / (float)frames; }
    return d;
}
static void run(mc_player* p, std::vector<float>& L, std::vector<float>& R, int total, int block = 512) {
    L.assign((size_t)total, 0); R.assign((size_t)total, 0);
    for (int i = 0; i < total; i += block) mc_player_render(p, L.data() + i, R.data() + i, std::min(block, total - i));
}

static void testPeaks() {
    const int64_t N = 100000;
    std::vector<float> d((size_t)N * 2);
    for (int64_t i = 0; i < N; ++i) { d[(size_t)i * 2] = 0.5f * (float)std::sin(i * 0.01); d[(size_t)i * 2 + 1] = 0.25f; }
    d[50000 * 2] = 0.999f; d[70000 * 2] = -0.998f;
    mc_peaks* p = mc_peaks_create(2);
    for (int64_t i = 0; i < N; i += 777) mc_peaks_append(p, d.data() + i * 2, std::min<int64_t>(777, N - i));   // odd chunking
    CHECK(mc_peaks_frames(p) == N);
    float mn[100], mx[100];
    mc_peaks_query(p, nullptr, 0, N, 100, 0, mn, mx);
    // brute force compare (bucket edges land on multiples of 1000 frames; base buckets widen them by < 256)
    for (int b = 0; b < 100; ++b) {
        float lo = 2, hi = -2;
        for (int64_t i = b * 1000; i < (b + 1) * 1000; ++i) { lo = std::min(lo, d[(size_t)i * 2]); hi = std::max(hi, d[(size_t)i * 2]); }
        CHECK(mn[b] <= lo + 1e-6f); CHECK(mx[b] >= hi - 1e-6f);
        if (b != 49 && b != 50 && b != 69 && b != 70) { CHECK(mn[b] >= lo - 0.06f); CHECK(mx[b] <= hi + 0.06f); }
    }
    NEAR(mx[50], 0.999f, 1e-6); NEAR(mn[70], -0.998f, 1e-6);
    mc_peaks_query(p, nullptr, 0, N, 100, 1, mn, mx);
    NEAR(mn[10], 0.25f, 1e-6); NEAR(mx[10], 0.25f, 1e-6);
    mc_peaks_query(p, nullptr, 0, N, 100, -1, mn, mx);
    CHECK(mx[10] >= 0.25f);
    // deep zoom reads the samples exactly
    mc_peaks_query(p, d.data(), 50000, 50010, 10, 0, mn, mx);
    NEAR(mx[0], 0.999f, 1e-6); NEAR(mn[0], 0.999f, 1e-6);
    NEAR(mx[1], d[50001 * 2], 1e-7);
    // past the end = silence, never garbage
    mc_peaks_query(p, d.data(), N - 500, N + 500, 2, 0, mn, mx);
    NEAR(mn[1], 0, 0); NEAR(mx[1], 0, 0);
    // RMS: channel 1 is a constant 0.25, so its RMS is 0.25 everywhere; channel 0 is 0.5 * sine, RMS about 0.354
    float rms[100];
    mc_peaks_query_rms(p, nullptr, 0, N, 100, 1, rms);
    NEAR(rms[10], 0.25f, 1e-4); NEAR(rms[90], 0.25f, 1e-4);
    mc_peaks_query_rms(p, nullptr, 0, N, 100, 0, rms);
    NEAR(rms[40], 0.5f * 0.70710678f, 0.02);
    mc_peaks_query_rms(p, d.data(), 50000, 50010, 10, 1, rms);
    NEAR(rms[3], 0.25f, 1e-6);
    mc_peaks_query_rms(p, d.data(), N - 500, N + 500, 2, 0, rms);
    NEAR(rms[1], 0, 0);
    mc_peaks_free(p);
}

static void testPlayerBitExact() {
    const int64_t N = 48000;
    auto d = ramp(N);
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, d.data(), N, N, 2, 48000, 1.0f);
    mc_player_play(p, 1);
    std::vector<float> L, R; run(p, L, R, 4096);
    // after the 128-sample fade-in the output equals the file bit for bit
    int diff = 0;
    for (int i = 200; i < 4096; ++i) if (L[(size_t)i] != d[(size_t)i * 2] || R[(size_t)i] != d[(size_t)i * 2 + 1]) ++diff;
    CHECK(diff == 0);
    CHECK(L[0] == 0.0f || std::fabs(L[0]) < 1e-3f);
    NEAR(mc_player_position(p), 4096.0 / 48000.0, 1e-9);
    mc_player_free(p);
}

static void testPlayerExactAfterSeekAndAtStart() {
    const int64_t N = 96000;
    std::vector<float> d((size_t)N * 2);
    for (int64_t i = 0; i < N; ++i) { d[(size_t)i * 2] = (float)std::sin(i * 0.37) * 0.7f + 0.1f; d[(size_t)i * 2 + 1] = (float)std::cos(i * 0.11) * 0.5f; }
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, d.data(), N, N, 2, 48000, 1.0f);
    mc_player_play(p, 1);
    std::vector<float> L, R; run(p, L, R, 1024);
    // a track that starts from its beginning has no fade-in: sample 0 is the file's sample 0
    int diff = 0;
    for (int i = 0; i < 1024; ++i) if (L[(size_t)i] != d[(size_t)i * 2] || R[(size_t)i] != d[(size_t)i * 2 + 1]) ++diff;
    CHECK(diff == 0);
    // seek to a time that is not a whole frame: playback continues on whole frames, bit for bit
    mc_player_seek(p, 0.61803398875);
    run(p, L, R, 4096);
    int64_t at = (int64_t)std::llround(mc_player_position(p) * 48000.0);          // frame after the last rendered one
    diff = 0;
    for (int k = 1; k <= 2000; ++k) {                                              // the last 2000 frames, long after the fades
        int64_t f = at - k; size_t o = (size_t)(4096 - k);
        if (L[o] != d[(size_t)f * 2] || R[o] != d[(size_t)f * 2 + 1]) ++diff;
    }
    CHECK(diff == 0);
    NEAR(mc_player_position(p) * 48000.0, std::round(mc_player_position(p) * 48000.0), 1e-6);
    // the same after a loop jump
    mc_player_set_loop(p, 1, 0.2500001, 0.3000001);
    for (int k = 0; k < 40; ++k) run(p, L, R, 512);
    NEAR(mc_player_position(p) * 48000.0, std::round(mc_player_position(p) * 48000.0), 1e-6);
    mc_player_free(p);
}

static void testPlayerPauseSeekNoClick() {
    const int64_t N = 96000;
    std::vector<float> d((size_t)N * 2, 0.8f);                // DC: any jump in gain shows as a step
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, d.data(), N, N, 2, 48000, 1.0f);
    mc_player_play(p, 1);
    std::vector<float> L, R, all;
    run(p, L, R, 2048); all.insert(all.end(), L.begin(), L.end());
    mc_player_play(p, 0); run(p, L, R, 2048); all.insert(all.end(), L.begin(), L.end());
    NEAR(L[2047], 0, 0);
    double before = mc_player_position(p);
    run(p, L, R, 2048); NEAR(mc_player_position(p), before, 1e-12);     // paused: position holds
    mc_player_play(p, 1); run(p, L, R, 2048); all.insert(all.end(), L.begin(), L.end());
    mc_player_seek(p, 1.0); run(p, L, R, 2048); all.insert(all.end(), L.begin(), L.end());
    float maxStep = 0;
    for (size_t i = 1; i < all.size(); ++i) maxStep = std::max(maxStep, std::fabs(all[i] - all[i - 1]));
    CHECK(maxStep <= 0.8f / 128.0f + 1e-5f);                             // never faster than the fade slope
    CHECK(mc_player_position(p) > 1.0 && mc_player_position(p) < 1.05);
    // seek while paused lands exactly
    mc_player_play(p, 0); run(p, L, R, 1024);
    mc_player_seek(p, 0.5); run(p, L, R, 512);
    NEAR(mc_player_position(p), 0.5, 1e-9);
    mc_player_free(p);
}

static void testPlayerLoop() {
    const int64_t N = 480000;
    auto d = ramp(N);
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, d.data(), N, N, 2, 48000, 1.0f);
    mc_player_set_loop(p, 1, 1.0, 1.5);
    mc_player_seek(p, 1.0);
    mc_player_play(p, 1);
    std::vector<float> L, R;
    double maxPos = 0, minPos = 99;
    for (int k = 0; k < 400; ++k) {                                      // ~4.2 s of audio = 8 passes
        run(p, L, R, 512);
        double pos = mc_player_position(p);
        maxPos = std::max(maxPos, pos); minPos = std::min(minPos, pos);
        for (float v : L) CHECK(v <= 1.5f * 48000.0f / N + 1e-4f);       // never plays past B
    }
    CHECK(maxPos <= 1.5 + 1e-6); CHECK(minPos >= 1.0 - 1e-6);
    mc_player_set_loop(p, 0, 0, 0);
    for (int k = 0; k < 100; ++k) run(p, L, R, 512);
    CHECK(mc_player_position(p) > 1.5);                                  // loop off: plays on
    mc_player_free(p);
}

static void testPlayerMonitor() {
    const int64_t N = 48000;
    std::vector<float> d((size_t)N * 2);
    for (int64_t i = 0; i < N; ++i) { d[(size_t)i * 2] = 0.5f; d[(size_t)i * 2 + 1] = -0.25f; }
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, d.data(), N, N, 2, 48000, 1.0f);
    mc_player_play(p, 1);
    std::vector<float> L, R;
    run(p, L, R, 1024);
    mc_player_set_monitor(p, MC_MON_MONO);  run(p, L, R, 512); NEAR(L[500], 0.125f, 1e-6); NEAR(R[500], 0.125f, 1e-6);
    mc_player_set_monitor(p, MC_MON_LEFT);  run(p, L, R, 512); NEAR(L[500], 0.5f, 1e-6);   NEAR(R[500], 0.5f, 1e-6);
    mc_player_set_monitor(p, MC_MON_RIGHT); run(p, L, R, 512); NEAR(L[500], -0.25f, 1e-6); NEAR(R[500], -0.25f, 1e-6);
    mc_player_set_monitor(p, MC_MON_SIDE);  run(p, L, R, 512); NEAR(L[500], 0.375f, 1e-6); NEAR(R[500], 0.375f, 1e-6);
    mc_player_set_monitor(p, MC_MON_STEREO); mc_player_set_volume(p, 0.5f);
    run(p, L, R, 512); NEAR(L[500], 0.25f, 1e-6); NEAR(R[500], -0.125f, 1e-6);
    float a, b; mc_player_meters(p, &a, &b); NEAR(a, 0.5f, 1e-6);
    mc_player_meters(p, &a, &b); NEAR(a, 0.0f, 0);                       // meters reset on read
    mc_player_free(p);
}

static void testPlayerGaplessAndEnd() {
    const int64_t N = 10000;
    std::vector<float> a((size_t)N * 2), b((size_t)N * 2);
    for (int64_t i = 0; i < N; ++i) { a[(size_t)i * 2] = a[(size_t)i * 2 + 1] = 0.25f; b[(size_t)i * 2] = b[(size_t)i * 2 + 1] = 0.75f; }
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, a.data(), N, N, 2, 48000, 1.0f);
    mc_player_set_track(p, MC_SLOT_NEXT, b.data(), N, N, 2, 48000, 1.0f);
    mc_player_play(p, 1);
    std::vector<float> L, R; run(p, L, R, 16384, 480);
    // sample-accurate hand-over: sample N-1 is the first file, sample N the second, no gap and no fade
    NEAR(L[(size_t)N - 1], 0.25f, 0); NEAR(L[(size_t)N], 0.75f, 0); NEAR(L[(size_t)N + 1], 0.75f, 0);
    CHECK(mc_player_take_event(p) == MC_EVENT_ADVANCED);
    NEAR(mc_player_position(p), (16384.0 - N) / 48000.0, 1e-9);
    run(p, L, R, 8192, 480);
    CHECK(mc_player_take_event(p) == MC_EVENT_ENDED);
    CHECK(mc_player_is_playing(p) == 0);
    NEAR(L[8000], 0, 0);
    // crossfade: energy stays level (equal power) and ends on the next track
    mc_player_set_track(p, MC_SLOT_A, a.data(), N, N, 2, 48000, 1.0f);
    mc_player_set_track(p, MC_SLOT_NEXT, b.data(), N, N, 2, 48000, 1.0f);
    mc_player_set_crossfade(p, 0.05);                                    // 2400 frames
    mc_player_play(p, 1);
    run(p, L, R, 12000, 480);
    NEAR(L[5000], 0.25f, 1e-6);
    CHECK(L[8800] > 0.25f && L[8800] < 0.95f);
    NEAR(L[(size_t)N + 10], 0.75f, 1e-6);
    CHECK(mc_player_take_event(p) == MC_EVENT_ADVANCED);
    NEAR(mc_player_position(p), (12000.0 - N + 2400.0) / 48000.0, 2e-4);  // the next track is already 2400 frames in
    mc_player_free(p);
}

static void testPlayerABAndResample() {
    const int64_t NA = 48000, NB = 44100;
    std::vector<float> a((size_t)NA * 2, 0.2f), b((size_t)NB * 2);
    for (int64_t i = 0; i < NB; ++i) { float v = (float)std::sin(2 * PI * 441.0 * i / 44100.0); b[(size_t)i * 2] = b[(size_t)i * 2 + 1] = v; }
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, a.data(), NA, NA, 2, 48000, 1.0f);
    mc_player_set_track(p, MC_SLOT_B, b.data(), NB, NB, 2, 44100, 0.5f);
    mc_player_play(p, 1);
    std::vector<float> L, R; run(p, L, R, 9600);
    NEAR(L[9000], 0.2f, 1e-6);
    mc_player_set_active(p, MC_SLOT_B);
    run(p, L, R, 9600);
    CHECK(mc_player_active(p) == MC_SLOT_B);
    // B continues at the same time (0.2 s + the fades), resampled: a 441 Hz sine at half gain
    double pos = mc_player_position(p);
    NEAR(pos, 0.4, 0.01);
    double err = 0;
    // fit: output sample k (k from the end of the block) equals 0.5*sin(2*pi*441*t)
    for (int k = 2000; k < 9600; ++k) {
        double t = pos - (9600 - k) / 48000.0;
        err = std::max(err, std::fabs(L[(size_t)k] - 0.5 * std::sin(2 * PI * 441.0 * t)));
    }
    CHECK(err < 0.01);
    mc_player_set_active(p, MC_SLOT_A); run(p, L, R, 4800);
    CHECK(mc_player_active(p) == MC_SLOT_A); NEAR(L[4000], 0.2f, 1e-6);
    NEAR(mc_player_position(p), 0.5, 0.012);
    // clearing B while it is active falls back to A
    mc_player_set_active(p, MC_SLOT_B); run(p, L, R, 2400);
    mc_player_set_track(p, MC_SLOT_B, nullptr, 0, 0, 2, 44100, 1.0f);
    run(p, L, R, 2400);
    CHECK(mc_player_active(p) == MC_SLOT_A); NEAR(L[2000], 0.2f, 1e-6);
    mc_player_free(p);
}

static void testPlayerBuffering() {
    const int64_t N = 48000;
    std::vector<float> d((size_t)N * 2, 0.3f);
    mc_player* p = mc_player_create();
    mc_player_set_rate(p, 48000);
    mc_player_set_track(p, MC_SLOT_A, d.data(), N, 1000, 2, 48000, 1.0f);      // only 1000 frames decoded so far
    mc_player_play(p, 1);
    std::vector<float> L, R; run(p, L, R, 4096);
    NEAR(L[900], 0.3f, 1e-6); NEAR(L[3000], 0, 0);
    CHECK(mc_player_is_playing(p) == 1);                                       // waits, does not end
    NEAR(mc_player_position(p), 1000.0 / 48000.0, 1e-9);
    mc_player_set_available(p, MC_SLOT_A, N, N);
    run(p, L, R, 4096); NEAR(L[4000], 0.3f, 1e-6);
    CHECK(mc_player_take_event(p) == MC_EVENT_NONE);
    // no track at all: silence, no crash
    mc_player* q = mc_player_create(); mc_player_play(q, 1); run(q, L, R, 1024); NEAR(L[100], 0, 0); mc_player_free(q);
    mc_player_free(p);
}

static void testWav() {
    const int64_t N = 1000;
    std::vector<float> d((size_t)N * 2);
    for (int64_t i = 0; i < N * 2; ++i) d[(size_t)i] = (float)std::sin(i * 0.1) * 0.9f;
    for (int bits : { 16, 24, 32 }) {
        char path[64]; std::snprintf(path, sizeof path, "/tmp/mc_test_%d.wav", bits);
        CHECK(mc_write_wav(path, d.data(), N, 2, 44100, bits) == 0);
        FILE* f = std::fopen(path, "rb"); CHECK(f != nullptr); if (!f) continue;
        unsigned char h[44]; CHECK(std::fread(h, 1, 44, f) == 44);
        CHECK(std::memcmp(h, "RIFF", 4) == 0 && std::memcmp(h + 8, "WAVEfmt ", 8) == 0 && std::memcmp(h + 36, "data", 4) == 0);
        uint32_t dataBytes = h[40] | (h[41] << 8) | (h[42] << 16) | ((uint32_t)h[43] << 24);
        CHECK(dataBytes == (uint32_t)(N * 2 * bits / 8));
        CHECK((h[20] | (h[21] << 8)) == (bits == 32 ? 3 : 1));
        std::fseek(f, 0, SEEK_END); CHECK(std::ftell(f) == (long)(44 + dataBytes)); std::fclose(f);
    }
    CHECK(mc_write_wav("/nonexistent_dir/x.wav", d.data(), N, 2, 44100, 16) != 0);
    CHECK(mc_write_wav("/tmp/x.wav", d.data(), N, 2, 44100, 20) != 0);
}

static void testLoudnessBasics() {
    // BS.1770: a 997 Hz sine at -20 dBFS in both channels of a stereo file reads -20 + 3.01 - 0.691 + 0.69.. = about -17 LUFS
    // reference value used by EBU test material: stereo -23 dBFS sine 1 kHz -> -23.0 LUFS (R128 calibration tone)
    const double rate = 48000; const int64_t N = 48000 * 20;
    std::vector<float> d((size_t)N * 2);
    double amp = std::pow(10.0, -23.0 / 20.0);
    for (int64_t i = 0; i < N; ++i) { float v = (float)(amp * std::sin(2 * PI * 1000.0 * i / rate)); d[(size_t)i * 2] = d[(size_t)i * 2 + 1] = v; }
    mc_loud* l = mc_loud_create(2, rate); mc_loud_feed(l, d.data(), N, 2); mc_loudness r = mc_loud_finish(l); mc_loud_free(l);
    NEAR(r.integratedLUFS, -23.0, 0.1);
    NEAR(r.samplePeakDb, -23.0, 0.01); NEAR(r.truePeakDb, -23.0, 0.05);
    CHECK(r.clippedSamples == 0 && r.clipRegions == 0); NEAR(r.loudnessRange, 0, 0.1);
    // one channel only: 3 dB lower
    for (int64_t i = 0; i < N; ++i) d[(size_t)i * 2 + 1] = 0;
    l = mc_loud_create(2, rate); mc_loud_feed(l, d.data(), N, 2); r = mc_loud_finish(l); mc_loud_free(l);
    NEAR(r.integratedLUFS, -26.01, 0.1);
    // mono analysis of the left channel out of a 2-value stride gives the same
    l = mc_loud_create(1, rate); mc_loud_feed(l, d.data(), N, 2); r = mc_loud_finish(l); mc_loud_free(l);
    NEAR(r.integratedLUFS, -26.01, 0.1);
    // silence
    std::fill(d.begin(), d.end(), 0.0f);
    l = mc_loud_create(2, rate); mc_loud_feed(l, d.data(), N, 2); r = mc_loud_finish(l); mc_loud_free(l);
    CHECK(r.integratedLUFS <= -100);
    // inter-sample peak: fs/4 sine with 45 degree phase has sample peaks 3 dB under the true peak
    for (int64_t i = 0; i < N; ++i) { float v = (float)(0.5 * std::sin(2 * PI * 0.25 * i + PI / 4)); d[(size_t)i * 2] = d[(size_t)i * 2 + 1] = v; }
    l = mc_loud_create(2, rate); mc_loud_feed(l, d.data(), N, 2); r = mc_loud_finish(l); mc_loud_free(l);
    NEAR(r.samplePeakDb, 20 * std::log10(0.5 * std::sin(PI / 4)), 0.01);
    NEAR(r.truePeakDb, 20 * std::log10(0.5), 0.3);
    // clipping: two flat-topped stretches far apart = 2 regions; a single full-scale sample is not a region
    std::fill(d.begin(), d.end(), 0.1f);
    for (int64_t i = 10000; i < 10050; ++i) d[(size_t)i * 2] = 1.0f;
    for (int64_t i = 200000; i < 200020; ++i) d[(size_t)i * 2 + 1] = -1.0f;
    d[400000 * 2] = 1.0f;
    l = mc_loud_create(2, rate); mc_loud_feed(l, d.data(), N, 2); r = mc_loud_finish(l);
    CHECK(r.clipRegions == 2); CHECK(r.clippedSamples == 71);
    int64_t s[8], e[8]; int n = mc_loud_clip_regions(l, s, e, 8); mc_loud_free(l);
    CHECK(n == 2); CHECK(s[0] == 10000 && e[0] == 10050); CHECK(s[1] == 200000 && e[1] == 200020);
}

static void testReviewFindings() {
    // a hand-over and an end inside one tick are both reported, hand-over first
    {
        std::vector<float> a(4000 * 2, 0.25f), b(100 * 2, 0.5f);
        mc_player* p = mc_player_create(); mc_player_set_rate(p, 48000);
        mc_player_set_track(p, MC_SLOT_A, a.data(), 4000, 4000, 2, 48000, 1.0f);
        mc_player_set_track(p, MC_SLOT_NEXT, b.data(), 100, 100, 2, 48000, 1.0f);
        mc_player_play(p, 1);
        std::vector<float> L, R; run(p, L, R, 8192);
        CHECK(mc_player_take_event(p) == MC_EVENT_ADVANCED);
        CHECK(mc_player_take_event(p) == MC_EVENT_ENDED);
        CHECK(mc_player_take_event(p) == MC_EVENT_NONE);
        mc_player_free(p);
    }
    // a seek during the fade of an A/B switch keeps the switch; a too-short B is refused; B running out returns to A
    {
        std::vector<float> a(96000 * 2, 0.2f), b(48000 * 2, 0.6f);
        mc_player* p = mc_player_create(); mc_player_set_rate(p, 48000);
        mc_player_set_track(p, MC_SLOT_A, a.data(), 96000, 96000, 2, 48000, 1.0f);
        mc_player_set_track(p, MC_SLOT_B, b.data(), 48000, 48000, 2, 48000, 1.0f);
        mc_player_play(p, 1);
        std::vector<float> L, R; run(p, L, R, 1024);
        mc_player_set_active(p, MC_SLOT_B); run(p, L, R, 64);
        mc_player_seek(p, 0.5); run(p, L, R, 2048);
        CHECK(mc_player_active(p) == MC_SLOT_B); NEAR(L[2000], 0.6f, 1e-6);
        CHECK(mc_player_position(p) > 0.5 && mc_player_position(p) < 0.56);
        for (int k = 0; k < 60; ++k) run(p, L, R, 512);                          // B (1 s) runs out
        CHECK(mc_player_active(p) == MC_SLOT_A); CHECK(mc_player_is_playing(p) == 1); NEAR(L[500], 0.2f, 1e-6);
        CHECK(mc_player_take_event(p) == MC_EVENT_NONE);
        CHECK(mc_player_position(p) > 1.0);
        mc_player_set_active(p, MC_SLOT_B); run(p, L, R, 1024);                  // past the end of B: stay on A
        CHECK(mc_player_active(p) == MC_SLOT_A); NEAR(L[1000], 0.2f, 1e-6);
        mc_player_free(p);
    }
    // a total larger than the buffer is never believed; a volume change is a ramp, not a step
    {
        std::vector<float> a(1000 * 2, 0.5f);
        mc_player* p = mc_player_create(); mc_player_set_rate(p, 48000);
        mc_player_set_track(p, MC_SLOT_A, a.data(), 1000, 1000, 2, 48000, 1.0f);
        mc_player_set_available(p, MC_SLOT_A, 5000000, 5000000);
        mc_player_play(p, 1);
        std::vector<float> L, R; run(p, L, R, 4096);
        CHECK(mc_player_take_event(p) == MC_EVENT_ENDED); NEAR(L[999], 0.5f, 1e-6); NEAR(L[1000], 0, 0);
        std::vector<float> d(48000 * 2, 0.8f);
        mc_player_set_track(p, MC_SLOT_A, d.data(), 48000, 48000, 2, 48000, 1.0f);
        mc_player_play(p, 1); run(p, L, R, 1024);
        mc_player_set_volume(p, 0.25f); run(p, L, R, 1024);
        float step = 0; for (size_t i = 1; i < L.size(); ++i) step = std::max(step, std::fabs(L[i] - L[i - 1]));
        CHECK(step <= 0.8f / 256.0f + 1e-6f); NEAR(L[1000], 0.2f, 1e-6);
        mc_player_set_volume(p, 1.0f); run(p, L, R, 1024); NEAR(L[1000], 0.8f, 0);  // back to exactly unity
        mc_player_free(p);
    }
    // a clipped stretch that reaches the end of the audio is a region; a NaN sample does not poison the meter
    {
        const int64_t N = 48000 * 4;
        std::vector<float> d((size_t)N * 2, 0.1f);
        for (int64_t i = N - 500; i < N; ++i) d[(size_t)i * 2] = 1.0f;
        mc_loud* l = mc_loud_create(2, 48000); mc_loud_feed(l, d.data(), N, 2);
        int64_t s[4], e[4]; CHECK(mc_loud_clip_regions(l, s, e, 4) == 1); CHECK(s[0] == N - 500 && e[0] == N);
        mc_loudness r = mc_loud_finish(l); CHECK(r.clipRegions == 1); mc_loud_free(l);
        std::fill(d.begin(), d.end(), 0.1f);
        for (int64_t i = 0; i < N; ++i) d[(size_t)i * 2] = d[(size_t)i * 2 + 1] = (float)(0.1 * std::sin(i * 0.13));
        l = mc_loud_create(2, 48000); mc_loud_feed(l, d.data(), N, 2); double clean = mc_loud_finish(l).integratedLUFS; mc_loud_free(l);
        d[1000] = std::nanf("");
        l = mc_loud_create(2, 48000); mc_loud_feed(l, d.data(), N, 2); double dirty = mc_loud_finish(l).integratedLUFS; mc_loud_free(l);
        NEAR(dirty, clean, 0.05);
    }
    // no key for noise or DC, no crash on a NaN sample rate
    {
        const int64_t N = 44100 * 20;
        std::vector<float> d((size_t)N * 2);
        uint32_t seed = 12345;
        for (auto& v : d) { seed = seed * 1664525u + 1013904223u; v = ((seed >> 8) & 0xffff) / 65535.0f - 0.5f; }
        CHECK(mc_detect_key(d.data(), N, 2, 44100, nullptr) == -1);
        std::fill(d.begin(), d.end(), 0.5f);
        CHECK(mc_detect_key(d.data(), N, 2, 44100, nullptr) == -1);
        CHECK(mc_detect_bpm(d.data(), N, 2, 44100, nullptr) == 0);
        CHECK(mc_detect_bpm(d.data(), N, 2, std::nan(""), nullptr) == 0);
        CHECK(mc_detect_key(d.data(), N, 2, std::nan(""), nullptr) == -1);
    }
    // an odd-sized data chunk gets its pad byte
    {
        std::vector<float> d(3, 0.5f);
        CHECK(mc_write_wav("/tmp/mc_test_odd.wav", d.data(), 3, 1, 44100, 24) == 0);
        FILE* f = std::fopen("/tmp/mc_test_odd.wav", "rb"); CHECK(f != nullptr);
        if (f) { std::fseek(f, 0, SEEK_END); CHECK(std::ftell(f) == 44 + 9 + 1); std::fclose(f); }
    }
}

static void testKeyNames() {
    CHECK(std::strcmp(mc_key_name(18), "F# minor") == 0); CHECK(std::strcmp(mc_key_camelot(18), "11A") == 0);
    CHECK(std::strcmp(mc_key_name(0), "C major") == 0);   CHECK(std::strcmp(mc_key_camelot(0), "8B") == 0);
    CHECK(std::strcmp(mc_key_camelot(21), "8A") == 0);    CHECK(std::strcmp(mc_key_name(-1), "") == 0);
    CHECK(mc_detect_key(nullptr, 0, 2, 48000, nullptr) == -1); CHECK(mc_detect_bpm(nullptr, 0, 2, 48000, nullptr) == 0);
}

int main() {
    testPeaks(); testPlayerBitExact(); testPlayerExactAfterSeekAndAtStart(); testPlayerPauseSeekNoClick(); testPlayerLoop(); testPlayerMonitor();
    testPlayerGaplessAndEnd(); testPlayerABAndResample(); testPlayerBuffering(); testWav(); testLoudnessBasics(); testReviewFindings(); testKeyNames();
    std::printf("%d checks, %d failed\n", checks, fails);
    return fails ? 1 : 0;
}
