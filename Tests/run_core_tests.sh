#!/bin/bash
# Builds and runs the MaxCore tests (works on macOS and Linux; the reference tests need ffmpeg and python3 + numpy).
set -e
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/maxcore_tests"; mkdir -p "$OUT"
CXX="${CXX:-c++}"
"$CXX" -std=c++17 -O2 -Wall -Wextra -ISources/MaxCore/include Sources/MaxCore/maxcore.cpp Tests/core/core_tests.cpp -o "$OUT/core_tests" -lpthread
"$CXX" -std=c++17 -O2 -ISources/MaxCore/include Sources/MaxCore/maxcore.cpp tools/mccli.cpp -o "$OUT/mccli" -lpthread
"$OUT/core_tests"
if command -v ffmpeg >/dev/null && python3 -c "import numpy" 2>/dev/null; then python3 Tests/core/reference_tests.py "$OUT/mccli"; else echo "reference tests skipped (need ffmpeg and numpy)"; fi
