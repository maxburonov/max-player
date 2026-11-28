# Max Player

A universal audio and video player for macOS (14 or newer) with real waveforms, made for people who work with music.

## Build

Double-click **`Build Max Player.command`**. It runs the core tests, builds the app with Swift (Xcode command line tools),
puts `Max Player.app` and a zip into `build/`, and opens the app.

Nothing else has to be installed. The build downloads what the app needs and puts it inside the app:

- **mpv** (libmpv with FFmpeg, from [MPVKit](https://github.com/mpvkit/MPVKit), LGPL build) is linked into the program and plays
  every video that is not MP4/MOV (MKV, WebM, AVI ...) directly;
- **ffmpeg** and **ffprobe** (static builds from ffmpeg.martin-riedl.de) are copied into `Max Player.app/Contents/Resources`;
  they read the audio formats macOS cannot (OGG, Opus, WMA, APE ...) and do the converting and tag writing.

## What it does

- Plays audio and video; playlists in tabs; drag files or folders in; opens from Finder ("Open With").
- Waveform: one smooth shape with the true min/max of every screen pixel. Click or drag to seek, Shift-drag to loop,
  scroll or pinch to zoom, double-click to see the whole file. 13 colours (the system colours of macOS, light and dark follow the system), per track if wanted. Audio opens in a compact now-playing window; video opens large, without a waveform.
- A–B loop (snaps to zero crossings), markers that stay with the file, loop export as WAV (16 / 24 / 32-bit float).
- A/B comparison of two files at the same position with loudness match (Tab switches).
- Monitor: Stereo, Mono, Left, Right, Side.
- Loudness of every file: integrated LUFS (ITU-R BS.1770-4), true peak, loudness range, clipped places marked in red.
- Search by name or artist.
- Speed 25–400% with or without keeping the pitch; pitch ±12 semitones.
- 10-band equalizer with presets; volume normalization to a LUFS target.
- Gapless playback and crossfade; the device can follow the sample rate of the file; exclusive device access.
- Converter in its own window: drop any number of files or folders (the playing track is not touched) (WAV, AIFF, FLAC, ALAC, MP3, AAC, OGG, Opus), audio out of videos, tag and cover editing.
- Watched folders: new files in a folder appear in its playlist.
- Video: audio waveform under the picture, frame stepping, snapshots, subtitle and audio track choice, Picture in Picture.
- Mini player, sleep timer, media keys, editable keyboard shortcuts, update check from GitHub releases.

## Layout

| Path | What |
|---|---|
| `Sources/MaxCore` | Portable C++17 core with a C API: peaks, loudness, tempo, key, WAV writing, the real-time render. No platform code. |
| `Sources/MaxPlayer` | The macOS app (Swift, SwiftUI + AppKit, AVFoundation, Core Audio). |
| `Tests` | Core tests: `Tests/run_core_tests.sh` (unit tests, and reference tests against ffmpeg's EBU R128 meter when ffmpeg and numpy are present). |
| `tools/mccli.cpp` | Small command line analyser used by the tests. |
| `Resources` | `Info.plist`, app icon. |

## How audio reaches the output

A file is decoded once into a memory-mapped float cache (deleted when the file closes). The core renders from it:
with volume at maximum, speed 100%, pitch 0, equalizer and normalization off and the monitor on Stereo, the samples are
passed through unchanged. Video sound is played by the video engine (AVPlayer for MP4/MOV, mpv for the rest); the equalizer,
monitor modes and pitch do not apply to videos.

## Known limits of 0.1.0

- No Quick Look extension (that needs an Xcode project with an app-extension target).
- Separate `.srt` subtitle files are read for videos played by mpv (same name, same folder), not for MP4/MOV.
- Picture in Picture works for MP4/MOV only.
- An update is downloaded to Downloads; replacing the app is done by hand.
- Files with more than two channels are mixed down to stereo.
- A/B comparison needs two files with the same sample rate.
- Tag editing does nothing for raw `.aac` (ADTS) files; covers can be written to MP3, M4A and FLAC.
- English interface only.
