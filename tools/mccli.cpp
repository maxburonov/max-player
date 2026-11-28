// mccli: analyse raw 32-bit float interleaved audio with MaxCore (used by the tests)
//   mccli <file.f32> <sampleRate> <channels>
#include "maxcore.h"
#include <cstdio>
#include <cstdlib>
#include <vector>
int main(int argc, char** argv) {
    if (argc < 4) { std::fprintf(stderr, "usage: mccli file.f32 rate channels\n"); return 2; }
    double rate = std::atof(argv[2]); int ch = std::atoi(argv[3]);
    FILE* f = std::fopen(argv[1], "rb"); if (!f) return 3;
    std::vector<float> d; float buf[8192]; size_t n;
    while ((n = std::fread(buf, sizeof(float), 8192, f)) > 0) d.insert(d.end(), buf, buf + n);
    std::fclose(f);
    int64_t frames = (int64_t)(d.size() / (size_t)ch);
    mc_loud* l = mc_loud_create(ch, rate);
    for (int64_t i = 0; i < frames; i += 10000) mc_loud_feed(l, d.data() + i * ch, (frames - i < 10000 ? frames - i : 10000), ch);
    mc_loudness r = mc_loud_finish(l); mc_loud_free(l);
    double bc = 0, kc = 0;
    double bpm = mc_detect_bpm(d.data(), frames, ch, rate, &bc);
    int key = mc_detect_key(d.data(), frames, ch, rate, &kc);
    std::printf("{\"lufs\":%.3f,\"lra\":%.3f,\"tp\":%.3f,\"peak\":%.3f,\"clipped\":%lld,\"regions\":%d,\"bpm\":%.2f,\"bpmc\":%.2f,\"key\":%d,\"keyname\":\"%s\",\"camelot\":\"%s\",\"keyc\":%.2f}\n",
        r.integratedLUFS, r.loudnessRange, r.truePeakDb, r.samplePeakDb, (long long)r.clippedSamples, r.clipRegions, bpm, bc, key, mc_key_name(key), mc_key_camelot(key), kc);
    return 0;
}
