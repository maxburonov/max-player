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

# ffmpeg and ffprobe go inside the app (static builds from ffmpeg.martin-riedl.de), so nothing has to be installed.
# They are downloaded once and kept in build/tools.
ARCH=$(uname -m); [ "$ARCH" = "x86_64" ] && FARCH=amd64 || FARCH=arm64
TOOLS="build/tools/$FARCH"; mkdir -p "$TOOLS"
for T in ffmpeg ffprobe; do
    if [ ! -x "$TOOLS/$T" ]; then
        echo "== Downloading $T =="
        if curl -fL --retry 3 -o "$TOOLS/$T.zip" "https://ffmpeg.martin-riedl.de/redirect/latest/macos/$FARCH/release/$T.zip" \
           && /usr/bin/unzip -o -q "$TOOLS/$T.zip" -d "$TOOLS" && [ -f "$TOOLS/$T" ]; then
            chmod +x "$TOOLS/$T"; rm -f "$TOOLS/$T.zip"
            xattr -d com.apple.quarantine "$TOOLS/$T" 2>/dev/null || true
        else
            echo "$T could not be downloaded. The app is built without it (converting, tag editing and some audio formats will not work)."
            rm -f "$TOOLS/$T" "$TOOLS/$T.zip"
        fi
    fi
done

echo "== Core tests =="
if ./Tests/run_core_tests.sh; then echo "Core tests passed."; else echo "Core tests FAILED (the build continues; please report this)."; fi

echo "== Building (the first time downloads the mpv libraries, a few hundred MB, and takes several minutes) =="
LOG="build/build.log"; mkdir -p build
set -o pipefail
if ! swift build -c release --disable-keychain 2>&1 | tee "$LOG"; then
    echo; echo "The build failed. The full log is in: $(pwd)/$LOG"
    echo "Send that file (or the 'error:' lines above) to Claude."
    read -n 1 -s -r -p "Press any key to close."; exit 1
fi
set +o pipefail
BIN="$(swift build -c release --disable-keychain --show-bin-path)/MaxPlayer"

APP="build/Max Player.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MaxPlayer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
for T in ffmpeg ffprobe; do [ -x "$TOOLS/$T" ] && cp "$TOOLS/$T" "$APP/Contents/Resources/$T"; done

# libraries the program loads at run time (if the mpv libraries were built as dynamic frameworks) travel with the app
BINDIR="$(dirname "$BIN")"
if otool -L "$BIN" | grep -q "@rpath"; then
    mkdir -p "$APP/Contents/Frameworks"
    for D in "$BINDIR" "$BINDIR/PackageFrameworks"; do
        [ -d "$D" ] || continue
        find "$D" -maxdepth 1 \( -name "*.framework" -o -name "*.dylib" \) -exec cp -R {} "$APP/Contents/Frameworks/" \;
    done
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/MaxPlayer" 2>/dev/null || true
fi
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "(ad-hoc signing skipped)"

ZIP="build/Max Player $VERSION.zip"
rm -f "$ZIP"
( cd build && /usr/bin/ditto -c -k --keepParent "Max Player.app" "Max Player $VERSION.zip" )

echo; echo "Done: $(pwd)/$APP"
echo "Zip for other Macs: $(pwd)/$ZIP"
open "$APP"
