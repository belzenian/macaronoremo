#!/bin/sh
# Build the PortAudio recorder helper with the live-snapshot protocol used by
# the patched Tcl UI. Run this from any directory on macOS after installing
# PortAudio with Homebrew.
set -eu

TOOLS_SRC_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$TOOLS_SRC_DIR/../.." && pwd)

if ! command -v brew >/dev/null 2>&1; then
  echo "Homebrew is required to locate PortAudio. Install Homebrew and run: brew install portaudio" >&2
  exit 1
fi
if ! command -v cc >/dev/null 2>&1 || ! command -v c++ >/dev/null 2>&1; then
  echo "A C/C++ compiler is required (install the Xcode Command Line Tools)." >&2
  exit 1
fi

PA_PREFIX=$(brew --prefix portaudio 2>/dev/null || true)
if [ -z "$PA_PREFIX" ] || [ ! -f "$PA_PREFIX/include/portaudio.h" ]; then
  echo "PortAudio was not found. Install it with: brew install portaudio" >&2
  exit 1
fi

BUILD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/oremo-recorder-build.XXXXXX")
trap 'rm -rf "$BUILD_DIR"' EXIT HUP INT TERM

cc -O2 -std=c99 -I"$PA_PREFIX/include" \
  -c "$TOOLS_SRC_DIR/wavio.c" -o "$BUILD_DIR/wavio.o"

c++ -O2 -std=c++17 -I"$PA_PREFIX/include" -I"$TOOLS_SRC_DIR" \
  "$TOOLS_SRC_DIR/oremo-common.cpp" \
  "$TOOLS_SRC_DIR/oremo-recorder.cpp" \
  "$BUILD_DIR/wavio.o" \
  -L"$PA_PREFIX/lib" -Wl,-rpath,"$PA_PREFIX/lib" \
  -lportaudio -lm -pthread \
  -o "$BUILD_DIR/oremo-recorder"

mkdir -p "$PROJECT_ROOT/tools"
cp "$BUILD_DIR/oremo-recorder" "$PROJECT_ROOT/tools/oremo-recorder"
chmod 755 "$PROJECT_ROOT/tools/oremo-recorder"
echo "Built: $PROJECT_ROOT/tools/oremo-recorder"
