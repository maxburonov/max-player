#!/usr/bin/env python3
"""MaxCore against outside references.
Loudness / true peak: ffmpeg's ebur128 filter (libebur128-style implementation) on synthetic music.
Tempo / key: synthetic tracks whose tempo and key are known by construction.
Usage: python3 Tests/core/reference_tests.py /path/to/mccli
"""
import json, os, re, subprocess, sys, tempfile
import numpy as np

CLI = sys.argv[1] if len(sys.argv) > 1 else "/tmp/mcb/mccli"
TMP = tempfile.mkdtemp(prefix="mcref_")
fails = 0

def check(name, ok, detail=""):
    global fails
    print(("ok   " if ok else "FAIL ") + name + ("  " + detail if detail else ""))
    if not ok: fails += 1

NOTE = {"C":0,"C#":1,"D":2,"D#":3,"E":4,"F":5,"F#":6,"G":7,"G#":8,"A":9,"A#":10,"B":11}
def hz(midi): return 440.0 * 2 ** ((midi - 69) / 12)

def song(sr, bpm, root, minor, seconds, seed=1, level=0.5):
    """kick on every beat, snare on 2 and 4, hats on eighths, bass + triads over I-IV-V-I (i-iv-v-i... with major V in minor)"""
    rng = np.random.default_rng(seed)
    n = int(sr * seconds); t = np.arange(n) / sr
    beat = 60.0 / bpm
    x = np.zeros(n)
    ph = (t % beat) / beat
    x += 0.9 * np.sin(2 * np.pi * 45 * np.sqrt(ph) * 0.9) * np.exp(-ph * 7)
    bi = (t // beat).astype(int)
    x += 0.5 * rng.uniform(-1, 1, n) * np.exp(-ph * 9) * (bi % 2 == 1)
    ph8 = (t % (beat / 2)) / (beat / 2)
    x += 0.12 * rng.uniform(-1, 1, n) * np.exp(-ph8 * 14)
    scale = [0, 2, 3, 5, 7, 8, 10] if minor else [0, 2, 4, 5, 7, 9, 11]
    degs = [0, 3, 4, 0]
    bar = beat * 4
    h = np.zeros(n)
    for b in range(int(seconds / bar) + 1):
        d = degs[b % 4]
        a, e = int(b * bar * sr), min(n, int((b + 1) * bar * sr))
        if a >= n: break
        tt = t[a:e] - b * bar
        tri = [scale[d], scale[(d + 2) % 7] + (12 if d + 2 >= 7 else 0), scale[(d + 4) % 7] + (12 if d + 4 >= 7 else 0)]
        if minor and d == 4: tri[1] = tri[0] + 4          # dominant with the leading tone
        env = np.minimum(1, tt * 30) * np.exp(-tt * 0.6)
        for k, semi in enumerate(tri):
            f = hz(48 + root + semi)
            for harm, g in ((1, 1.0), (2, 0.5), (3, 0.25)):
                h[a:e] += 0.12 * g * env * np.sin(2 * np.pi * f * harm * tt)
        fb = hz(36 + root + scale[d])
        h[a:e] += 0.35 * np.sin(2 * np.pi * fb * tt) * np.minimum(1, ((tt % beat) / beat) * 3 + 0.3)
        # a little melody on scale tones
        for q in range(8):
            a2, e2 = a + int(q * beat / 2 * sr), min(e, a + int((q + 1) * beat / 2 * sr))
            if a2 >= e2: continue
            deg = int(rng.integers(0, 7)); f = hz(60 + root + scale[deg]); t2 = np.arange(e2 - a2) / sr
            h[a2:e2] += 0.08 * np.sin(2 * np.pi * f * t2) * np.exp(-t2 * 5)
    x = x * 0.6 + h
    x = np.tanh(x * 1.2) * level
    st = np.stack([x, np.roll(x, 7) * 0.9], axis=1)
    return st.astype(np.float32)

def write_raw(a, name):
    p = os.path.join(TMP, name); a.astype("<f4").tofile(p); return p

def mccli(path, sr, ch=2):
    return json.loads(subprocess.check_output([CLI, path, str(sr), str(ch)]))

def ffmpeg_ebur(path, sr, ch=2):
    out = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-f", "f32le", "-ar", str(sr), "-ac", str(ch), "-i", path,
                          "-af", "ebur128=peak=true", "-f", "null", "-"], capture_output=True, text=True).stderr
    tail = out[out.rindex("Summary:"):]
    I = float(re.search(r"I:\s+(-?[\d.]+) LUFS", tail).group(1))
    LRA = float(re.search(r"LRA:\s+(-?[\d.]+) LU", tail).group(1))
    TP = float(re.search(r"Peak:\s+(-?[\d.]+) dBFS", tail).group(1))
    return I, LRA, TP

# ---------------------------------------------------------------- loudness against ffmpeg
for sr, level, seed in ((48000, 0.5, 1), (44100, 0.9, 2), (96000, 0.2, 3), (48000, 0.05, 4)):
    a = song(sr, 120, 0, False, 40, seed, level)
    # dynamics: a quiet middle so the gates and LRA have something to do
    n = len(a); a[n // 3: n // 2] *= 0.25
    p = write_raw(a, f"l_{sr}_{seed}.f32")
    mine = mccli(p, sr); I, LRA, TP = ffmpeg_ebur(p, sr)
    check(f"LUFS {sr} Hz level {level}", abs(mine["lufs"] - I) <= 0.1, f"core {mine['lufs']:.2f} ffmpeg {I:.2f}")
    check(f"LRA  {sr} Hz level {level}", abs(mine["lra"] - LRA) <= 1.0, f"core {mine['lra']:.2f} ffmpeg {LRA:.2f}")
    check(f"TP   {sr} Hz level {level}", abs(mine["tp"] - TP) <= 0.3, f"core {mine['tp']:.2f} ffmpeg {TP:.2f}")

# ---------------------------------------------------------------- tempo
for bpm in (80, 90, 100, 110, 120, 124, 128, 140, 150):
    a = song(44100, bpm, 9, True, 45, bpm)
    r = mccli(write_raw(a, f"b_{bpm}.f32"), 44100)
    check(f"BPM {bpm}", abs(r["bpm"] - bpm) <= 0.5, f"core {r['bpm']:.2f} conf {r['bpmc']:.2f}")
a = song(44100, 174, 9, True, 45, 174)
r = mccli(write_raw(a, "b_174.f32"), 44100)
check("BPM 174 (or its half)", min(abs(r["bpm"] - 174), abs(r["bpm"] - 87)) <= 0.5, f"core {r['bpm']:.2f}")

# ---------------------------------------------------------------- key
NAMES = ["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
for root in range(12):
    for minor in (False, True):
        a = song(44100, 110, root, minor, 40, 100 + root)
        r = mccli(write_raw(a, f"k_{root}_{int(minor)}.f32"), 44100)
        want = root + (12 if minor else 0)
        check(f"key {NAMES[root]} {'minor' if minor else 'major'}", r["key"] == want, f"core {r['keyname']} ({r['camelot']}) conf {r['keyc']:.2f}")

print(f"\n{fails} failed")
sys.exit(1 if fails else 0)
