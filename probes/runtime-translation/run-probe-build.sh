#!/usr/bin/env bash
set -euo pipefail
# Run only in the isolated pinned translate-kit checkout after initialization
# and audit/application of its existing 10 wrapper patches.
# Usage: bash run-probe-build.sh /path/to/translate-kit android|ios-device|ios-sim|macos
root="$(cd "$1" && pwd)"
mode="$2"
probe="$(cd "$(dirname "$0")" && pwd)"
test "$(git -C "$root" rev-parse HEAD)" = 2dcdcb1559ed405d65ae1ff1e786d3a5ebb933c4
test "$(git -C "$root/third_party/translations" rev-parse HEAD)" = dd8b15a05c584df1e527c291d3b3bb91a70b4324
if ! git -C "$root/third_party/translations" apply --unidiff-zero --reverse --check "$probe/pathie-floor26.patch" 2>/dev/null; then
    git -C "$root/third_party/translations" apply --unidiff-zero --check "$probe/pathie-floor26.patch"
    git -C "$root/third_party/translations" apply --unidiff-zero "$probe/pathie-floor26.patch"
fi
if ! git -C "$root" apply --unidiff-zero --reverse --check "$probe/core-probe.patch" 2>/dev/null; then
    git -C "$root" apply --unidiff-zero --check "$probe/core-probe.patch"
    git -C "$root" apply --unidiff-zero "$probe/core-probe.patch"
fi
cp "$probe/translation_probe.cpp" "$root/core/translation_probe.cpp"
args=(-DTRANSLATEKIT_WITH_ENGINE=ON -DTRANSLATEKIT_BUILD_PROBE=ON -DCMAKE_BUILD_TYPE=Release)
case "$mode" in
  android)
    : "${ANDROID_NDK_HOME:?NDK r28b path required}"
    args+=(-DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake"
      -DANDROID_ABI="${ANDROID_ABI:-arm64-v8a}" -DANDROID_PLATFORM=android-26)
    ;;
  ios-device|ios-sim)
    arch="${APPLE_ARCH:-arm64}"
    sdk=iphoneos
    if [ "$mode" = ios-sim ]; then sdk=iphonesimulator; fi
    args+=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR="$arch"
      -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_SYSROOT="$sdk"
      -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DCMAKE_MACOSX_BUNDLE=OFF
      -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY)
    ;;
  macos)
    args+=(-DCMAKE_OSX_ARCHITECTURES="${APPLE_ARCH:-arm64}" -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0)
    ;;
  *) echo 'unsupported mode' >&2; exit 2 ;;
esac
build="$root/probe-$mode"
cmake -S "$root/core" -B "$build" "${args[@]}"
cmake --build "$build" --target translation_probe -j2
# This script compiles and links only. Execute the resulting binary on its
# intended OS with the separately verified model directory as its sole argument.
# No skip-model path exists. Keep full output and exit status.
