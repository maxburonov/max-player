// MaxCore - portable core of Max Player (standard C++17 inside, plain C API outside).
// Waveform peaks, loudness (ITU-R BS.1770-4), true peak, clipping, tempo, key, WAV writing,
// and the real-time render (loop, monitor modes, A/B, gapless, crossfade).
#ifndef MAXCORE_H
#define MAXCORE_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

// ---------------------------------------------------------------- peaks
typedef struct mc_peaks mc_peaks;
#define MC_PEAK_BASE 256                    // frames per stored bucket
mc_peaks* mc_peaks_create(int channels);
void      mc_peaks_free(mc_peaks*);
// append decoded audio (interleaved, `channels` per frame); may be called while another thread queries
void      mc_peaks_append(mc_peaks*, const float* interleaved, int64_t frames);
int64_t   mc_peaks_frames(mc_peaks*);
// min/max of the frame range [start,end) split into `buckets` columns.
// channel: -1 all channels together, 0..n-1 one channel. `samples` (the same interleaved audio, or NULL)
// is read directly when a column covers fewer than 2 stored buckets, so deep zoom stays exact.
void      mc_peaks_query(mc_peaks*, const float* samples, int64_t start, int64_t end,
                         int buckets, int channel, float* outMin, float* outMax);

// RMS (root of the mean square, all chosen channels together) of the same columns; the body of the waveform.
void      mc_peaks_query_rms(mc_peaks*, const float* samples, int64_t start, int64_t end,
                             int buckets, int channel, float* outRms);

// ---------------------------------------------------------------- loudness
typedef struct {
    double integratedLUFS;   // -inf (as -200) when silent
    double loudnessRange;    // LU
    double truePeakDb;       // dBTP (4x oversampled)
    double samplePeakDb;     // dBFS
    int64_t clippedSamples;
    int32_t clipRegions;
} mc_loudness;
typedef struct mc_loud mc_loud;
// `channels` analysed channels (1 or 2); feed with `stride` values per frame (first `channels` are used)
mc_loud*    mc_loud_create(int channels, double sampleRate);
void        mc_loud_feed(mc_loud*, const float* interleaved, int64_t frames, int stride);
mc_loudness mc_loud_finish(mc_loud*);
// clipped stretches found so far, as frame ranges; returns how many were written (<= max)
int         mc_loud_clip_regions(mc_loud*, int64_t* starts, int64_t* ends, int max);
void        mc_loud_free(mc_loud*);

// ---------------------------------------------------------------- tempo and key
// both read interleaved audio with `channels` per frame; confidence 0..1 (may be NULL)
double      mc_detect_bpm(const float* interleaved, int64_t frames, int channels, double sampleRate, double* confidence);
// 0..11 = C..B major, 12..23 = C..B minor, -1 = unknown
int         mc_detect_key(const float* interleaved, int64_t frames, int channels, double sampleRate, double* confidence);
const char* mc_key_name(int key);        // "F# minor"
const char* mc_key_camelot(int key);     // "11A"

// ---------------------------------------------------------------- WAV writing
// bits: 16, 24 (integer PCM) or 32 (float). Returns 0 on success.
int mc_write_wav(const char* path, const float* interleaved, int64_t frames, int channels, double sampleRate, int bits);

// ---------------------------------------------------------------- player (real-time render)
typedef struct mc_player mc_player;
enum { MC_SLOT_A = 0, MC_SLOT_B = 1, MC_SLOT_NEXT = 2 };
enum { MC_MON_STEREO = 0, MC_MON_MONO = 1, MC_MON_LEFT = 2, MC_MON_RIGHT = 3, MC_MON_SIDE = 4 };
enum { MC_EVENT_NONE = 0, MC_EVENT_ENDED = 1, MC_EVENT_ADVANCED = 2 };

mc_player* mc_player_create(void);
void   mc_player_free(mc_player*);
void   mc_player_set_rate(mc_player*, double engineSampleRate);
// data must stay valid until the slot is replaced or cleared (pass NULL data to clear).
// `available` = frames decoded so far (the render waits at that edge instead of ending).
void   mc_player_set_track(mc_player*, int slot, const float* data, int64_t frames, int64_t available,
                           int channels, double sampleRate, float gain);
void   mc_player_set_available(mc_player*, int slot, int64_t frames, int64_t totalFrames);
void   mc_player_set_gain(mc_player*, int slot, float gain);
void   mc_player_play(mc_player*, int playing);
int    mc_player_is_playing(mc_player*);
void   mc_player_seek(mc_player*, double seconds);
double mc_player_position(mc_player*);              // seconds in the active track
void   mc_player_set_loop(mc_player*, int enabled, double a, double b);
void   mc_player_set_monitor(mc_player*, int mode);
void   mc_player_set_active(mc_player*, int slot);  // A/B switch at the same time position
int    mc_player_active(mc_player*);
void   mc_player_set_volume(mc_player*, float linear);
void   mc_player_set_crossfade(mc_player*, double seconds);
// fills n frames of left/right; safe to call from the audio thread (no locks that block, no allocation)
void   mc_player_render(mc_player*, float* outL, float* outR, int n);
void   mc_player_meters(mc_player*, float* peakL, float* peakR);   // peak since the last call
int    mc_player_take_event(mc_player*);

#ifdef __cplusplus
}
#endif
#endif
