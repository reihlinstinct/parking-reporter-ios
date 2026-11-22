#!/usr/bin/env bash
set -euo pipefail
# Explicit, synthetic-data-only qualification. No app source or floor changes.
repo="$(cd "$(dirname "$0")/.." && pwd)"
probe="$repo/probes/runtime-translation"
work="$(mktemp -d "${RUNNER_TEMP:-/tmp}/translation-probe.XXXXXX")"
output="$repo/build/translation-probe"
mkdir -p "$output"
exec > >(tee "$output/probe.log") 2>&1
trap 'rc=$?; printf "exit_status=%s\n" "$rc" > "$output/status.txt"; exit "$rc"' EXIT
printf 'app_source=%s\n' "$(git -C "$repo" rev-parse HEAD)" > "$output/provenance.txt"
xcodebuild -version >> "$output/provenance.txt"
uname -m >> "$output/provenance.txt"
cmake --version >> "$output/provenance.txt"
# Dependencies are fetched only in this opt-in, no-secrets job and are pinned
# by the git trees below. No branch name or server-provided ref is accepted.
git clone --no-checkout https://github.com/marcosholgado/translate-kit.git "$work/translate-kit"
git -C "$work/translate-kit" checkout --detach 2dcdcb1559ed405d65ae1ff1e786d3a5ebb933c4
root="$work/translate-kit"
git -C "$root" submodule update --init --recursive third_party/cld2
git -C "$root" submodule update --init third_party/translations
git -C "$root/third_party/translations" submodule update --init --recursive \
  inference/3rd_party/ssplit-cpp \
  inference/marian-fork/src/3rd_party/sentencepiece \
  inference/marian-fork/src/3rd_party/intgemm \
  inference/marian-fork/src/3rd_party/ruy \
  inference/marian-fork/src/3rd_party/simd_utils
(cd "$root" && bash scripts/apply-engine-patches.sh)
git -C "$root" rev-parse HEAD >> "$output/provenance.txt"
git -C "$root/third_party/translations" rev-parse HEAD >> "$output/provenance.txt"
python3 "$probe/fetch_models.py" "$work/models" | tee "$output/model-integrity.txt"
# Validate the UTF8-only dependency logic on the host as well as cross-build it.
pathie="$root/third_party/translations/inference/marian-fork/src/3rd_party/pathie-cpp"
# Apply the candidate delta through the build helper before this test.
# The helper is idempotent so the second platform does not reapply its patches.
bash "$probe/run-probe-build.sh" "$root" ios-device
c++ -std=c++17 -DPATHIE_INFERENCE_UTF8_ONLY -I"$pathie/include" \
  "$probe/pathie-mode-test.cpp" "$pathie"/src/*.cpp -o "$work/pathie-mode-test"
"$work/pathie-mode-test" | tee "$output/pathie-host-test.txt"
# Device build is link/deployment-floor evidence, not a device runtime test.
bash "$probe/run-probe-build.sh" "$root" ios-sim
binary="$root/probe-ios-sim/translation_probe"
codesign --force --sign - "$binary"
otool -l "$binary" > "$output/simulator-load-commands.txt"
otool -l "$root/probe-ios-device/translation_probe" > "$output/device-load-commands.txt"
nm -u "$binary" > "$output/simulator-imports.txt"
# Reuse the actual simulator created by the existing compatibility job. The
# installed runtime version is recorded separately from deployment target15.
udid="$(cat /tmp/compat-udid)"
xcrun simctl list devices booted -j > "$output/booted-simulators.json"
xcrun simctl list runtimes -j > "$output/installed-runtimes.json"
xcrun simctl spawn "$udid" "$binary" "$work/models" | tee "$output/observed-translations.tsv"
# Success means execution with nonempty/non-echo outputs, never adequate quality,
# privacy, old-OS execution, app integration or full-language support.
printf 'native_probe_executed=1\nquality_verdict=unreviewed\n' > "$output/result.txt"
