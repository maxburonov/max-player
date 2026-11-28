#!/bin/bash
# Builds Max Player.app on this Mac (Apple Silicon or Intel, macOS 14 or newer).
# Double-click this file. The app appears in the "build" folder next to it and is opened.
set -e
cd "$(dirname "$0")"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
echo "== Max Player $VERSION =="

if ! command -v swift >/dev/null 2>&1; then
    echo "Swift is not installed. Run:  xcode-select --install   and start this file again."
    read -n 1 -s -r -p "Press any key to close."; exit 1
fi

if ! command -v ffmpeg >/dev/null 2>&1 && [ ! -x /opt/homebrew/bin/ffmpeg ] && [ ! -x /usr/local/bin/ffmpeg ]; then
    echo "ffmpeg was not found. Max Player works without it for WAV, AIFF, FLAC, MP3, AAC, MP4 and MOV;"
    echo "MKV, OGG, WMA and others, converting and tag editing need it."
    if command -v brew >/dev/null 2>&1; then
        read -r -p "Install ffmpeg with Homebrew now? [y/N] " ans
        if [ "$ans" = "y" ] || [ "$ans" = "Y" ]; then brew install ffmpeg || echo "ffmpeg was not installed; continuing without it."; fi
    else
        echo "To add it later:  brew install ffmpeg   (Homebrew: https://brew.sh)"
    fi
fi

echo "== Core tests =="
if ./Tests/run_core_tests.sh; then echo "Core tests passed."; else echo "Core tests FAILED (the build continues; please report this)."; fi

echo "== Building (first time takes a few minutes) =="
LOG="build/build.log"; mkdir -p build
set -o pipefail
if ! swift build -c release 2>&1 | tee "$LOG"; then
    echo; echo "The build failed. The full log is in: $(pwd)/$LOG"
    echo "Send that file (or the 'error:' lines above) to Claude."
    read -n 1 -s -r -p "Press any key to close."; exit 1
fi
set +o pipefail
BIN="$(swift build -c release --show-bin-path)/MaxPlayer"

APP="build/Max Player.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MaxPlayer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "(ad-hoc signing skipped)"

ZIP="build/Max Player $VERSION.zip"
rm -f "$ZIP"
( cd build && /usr/bin/ditto -c -k --keepParent "Max Player.app" "Max Player $VERSION.zip" )

echo; echo "Done: $(pwd)/$APP"
echo "Zip for other Macs: $(pwd)/$ZIP"
open "$APP"
