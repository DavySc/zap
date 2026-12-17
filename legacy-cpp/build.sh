#!/usr/bin/env bash
# build zap.exe — self-contained static binary (sources + vendored replxx)
set -e
cd "$(dirname "$0")"

GXX="${GXX:-$(command -v g++ 2>/dev/null || true)}"
if [ -z "$GXX" ]; then
    GXX=$(find "$LOCALAPPDATA/Microsoft/WinGet/Packages" -maxdepth 4 -name g++.exe 2>/dev/null | head -1)
fi
if [ -z "$GXX" ]; then
    echo "error: no g++ found; install WinLibs (winget install BrechtSanders.WinLibs.POSIX.UCRT) or set GXX=<path>" >&2
    exit 1
fi
echo "compiler: $GXX"

"$GXX" -std=c++20 -O2 -Wall -static -DREPLXX_STATIC \
    -I../vendor/replxx/include \
    -o zap.exe \
    src/*.cpp ../vendor/replxx/src/*.cxx ../vendor/replxx/src/*.cpp

echo "built zap.exe"
