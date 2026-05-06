#!/usr/bin/env bash
set -euo pipefail

# macOS Bash version of build_and_push.bat
#
# Required environment variables:
#   OHOS_NDK=/path/to/ohos_ndk 
#   CMAKE_PATH=/path/to/cmake
#   NINJA_PATH=/path/to/ninja
#
# Example:
#   export OHOS_NDK="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native"
#   export CMAKE_PATH="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native/build-tools/cmake/bin/cmake" \
#   export NINJA_PATH="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native/build-tools/cmake/bin/ninja" \
#   ./build_and_push.sh
#
# Also one needs to enable hdc command, via commands like
#   export TOOLCHAINS_PATH=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains
#   export PATH=$TOOLCHAINS_PATH:$PATH

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

BUILD_DIR="${BUILD_DIR:-build}"
REMOTE_DIR="${REMOTE_DIR:-/data/local/tmp}"
EXECUTABLE_NAME="${EXECUTABLE_NAME:-file_sync_service}"
REMOTE_EXECUTABLE_NAME="${REMOTE_EXECUTABLE_NAME:-file_sync_svc}"

if [[ -z "${CMAKE_PATH:-}" ]]; then
  echo "[ERROR] CMAKE_PATH is not set." >&2
  exit 1
fi

if [[ -z "${NINJA_PATH:-}" ]]; then
  echo "[ERROR] NINJA_PATH is not set." >&2
  exit 1
fi

if [[ ! -x "$CMAKE_PATH" ]]; then
  echo "[ERROR] CMAKE_PATH is not executable: $CMAKE_PATH" >&2
  exit 1
fi

if [[ ! -x "$NINJA_PATH" ]]; then
  echo "[ERROR] NINJA_PATH is not executable: $NINJA_PATH" >&2
  exit 1
fi

echo "========================================"
echo "[1/4] Building project..."
echo "========================================"
echo "[INFO] CMake: $CMAKE_PATH"
echo "[INFO] Ninja: $NINJA_PATH"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

echo "[INFO] Running CMake..."
"$CMAKE_PATH" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA_PATH" ..

echo "[INFO] Running Ninja..."
"$NINJA_PATH"

if [[ ! -f "bin/$EXECUTABLE_NAME" ]]; then
  echo "[ERROR] Built executable not found: $BUILD_DIR/bin/$EXECUTABLE_NAME" >&2
  exit 1
fi

pushd bin >/dev/null
hdc shell rm -rf "$REMOTE_DIR/$REMOTE_EXECUTABLE_NAME"
hdc file send "$EXECUTABLE_NAME" "$REMOTE_DIR/$REMOTE_EXECUTABLE_NAME"
hdc shell chmod u+x "$REMOTE_DIR/$REMOTE_EXECUTABLE_NAME"
popd >/dev/null

echo "========================================"
echo "[SUCCESS] Build and push completed!"
echo "========================================"
echo "Remote executable: $REMOTE_DIR/$REMOTE_EXECUTABLE_NAME"
echo "Run with: hdc shell $REMOTE_DIR/$REMOTE_EXECUTABLE_NAME"
