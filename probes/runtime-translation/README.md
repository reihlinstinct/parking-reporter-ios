# Isolated translation compatibility probe, 22 November 2026

This is NOT an app feature, production dependency selection, translation-quality pass, or submission change. No cloud text service, account, paid compute, user images, report text, credentials, or app repository mutation is involved.

## Pinned inputs
- translate-kit: https://github.com/marcosholgado/translate-kit commit 2dcdcb1559ed405d65ae1ff1e786d3a5ebb933c4
- Its Mozilla translations submodule: dd8b15a05c584df1e527c291d3b3bb91a70b4324
- NDK r28b, clang target aarch64-linux-android26, CMake Release, arm64-v8a
- Existing wrapper patches 0001 through 0010 are required and remain separate from the new patch.
- Model manifest is the provided Mozilla he-en v3 tiny hash-bound three-file manifest. No model bytes are included.

## Files
- pathie-floor26.patch: new isolated engine dependency delta only.
- core-probe.patch and translation_probe.cpp: explicit opt-in build target, refuses a stub-engine build.
- pathie-mode-test.cpp: host logic test for UTF8 paths, actual Unicode filename creation/lookup, and rejection of glob/non-UTF8 conversion.
- model-manifest.json and fetch_models.py: exact research model download and both compressed/decompressed digest verification. Requires libzstd (e.g. brew zstd); no personal data.
- run-probe-build.sh: reproducible Android or Apple configure/build instructions.
- The accompanying research handoff archive contains actual Android26 compilation/link/symbol evidence. This repository addition will produce separate CI observations under build/translation-probe; it must not claim preexisting app-compatibility output as engine execution.

## Why the compatibility patch is bounded
Pathie glob/iconv calls fail to compile against Android26. The opt-in PATHIE_INFERENCE_UTF8_ONLY mode permits explicit UTF8 model paths only. Both unsupported conversion and glob expansion THROW rather than returning an empty match or pretending to convert. Current source scan found no glob/dglob callers outside Pathie's own implementation in the pinned inference tree. The macro is added only to pathie-cpp on Android below28 in the isolated wrapper build. This changes available library behavior and needs independent review before adoption. It is not a general drop-in Pathie fix. Test app-private UTF8 model paths at runtime before any app integration.

## What actually passed here
1. Unmodified dependency API26 compilation reproduced glob/globfree/iconv_open/iconv/iconv_close errors.
2. Patched Pathie compiled and linked into an ARM64 Android26 shared-library probe with no undefined glob/iconv imports.
3. Entire patched Bergamot/Marian + CLD2 + C ABI compiled at Android26.
4. The real-model translation_probe executable fully linked at Android26. Native ELF requires Android linker and libc, libm, libdl, libandroid, liblog. No glob/iconv imports in ELF dynamic symbols.
5. Host UTF8 path/refusal logic test ran and passed.

## Still REQUIRED, not passed
- Run actual he-en inference with the pinned model on Android26. Build/link alone is not compatibility.
- Independent review of the patch and wrapper, especially error propagation, UTF8 invariants, model handling and lifecycle/concurrency.
- iOS device/simulator builds targeting15.0, and actual simulator inference. A current simulator with deployment floor15 is NOT an actual iOS15-runtime test.
- Quality review of synthetic unseen labels, hierarchy context, names/numbers and report descriptions. Probe merely rejects unchanged/empty/failed translations; it cannot judge adequacy.
- Memory/latency/cancellation, bounded concurrency, no-network verification, complete redistribution notices and current model provenance.
- Full language scope. Mozilla current model records have he/en, ar/en and ru/en directions but no Amharic. M2M100 includes Amharic but is NOT selected or mobile-qualified. No UI wiring, reverse-send pipeline, or app delivery exists.

## Primary sources
https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/translations-models-v2/records
https://github.com/marcosholgado/translate-kit
https://github.com/mozilla/translations
https://huggingface.co/facebook/m2m100_418M
https://opennmt.net/CTranslate2/installation.html

## Repository invocation

On the isolated draft branch only, use the existing iOS compatibility workflow with the explicit manual input `translation_probe=true`. It defaults to false; normal PR and other compatibility-matrix cells do not run this probe. The macos15-oldest job builds the device and simulator probe with deployment target15.0 and runs the simulator binary on its actual installed runtime. Record the runtime version from the artifact, never infer iOS15 execution from a floor15 build. This is not a request to merge the probe or activate a provider. No production app sources or city behavior are changed.

The explicit opt-in dispatch selects only macos15-oldest and skips xcodegen, app builds/tests and the app Info.plist floor check. It still boots the selected installed simulator and compiles/executes the separate synthetic engine probe. Default/PR compatibility retains all three original app-test cells. This avoids repeating the app matrix to qualify an unrelated isolated engine.

## Isolated Apple toolchain pin

Run230 failed during device CMake configure, before native compilation or
inference, because the runner supplied CMake4.5.0 and the pinned cpuinfo/clog
still requests a pre3.5 policy baseline. The explicit probe step now uses a
private temporary venv with CMake3.31.10 and checks that exact version before
entering the probe. Normal app jobs and deployment floors are unchanged.
This does not change vendored requirements or globally force newer policies.

The requirements file permits only the macOS universal2 wheel hash verified
against the downloaded release from
https://pypi.org/project/cmake/3.31.10/ . The wheel includes both Apple Silicon
and Intel executables. Installation uses binary-only/no-deps/hash checking;
the runner's Python3.8+ standard library supplies importlib.metadata. Tool
version remains recorded by the existing probe provenance step. The app-only
xcresult upload is skipped in isolated-probe mode, including probe failures.

This repair addresses the observed configure failure only. It is not evidence
of native execution, translation quality, full-language coverage or iOS15
runtime support. The next source-qualified run must still establish those
separate claims that it actually tests.
