"""Local contract tests for the opt-in, isolated translation qualification."""
import json
from pathlib import Path
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
PROBE = ROOT / 'probes/runtime-translation'


class TranslationProbeContract(unittest.TestCase):
    def test_workflow_is_explicit_opt_in_and_one_matrix_cell(self):
        workflow = (ROOT / '.github/workflows/ios-compat.yml').read_text()
        self.assertIn('translation_probe:', workflow)
        self.assertIn('type: boolean\n        default: false', workflow)
        guard = "github.event_name == 'workflow_dispatch' && inputs.translation_probe && matrix.label == 'macos15-oldest'"
        self.assertEqual(workflow.count(guard), 2)
        self.assertIn('bash scripts/run_translation_probe.sh', workflow)
        self.assertIn('test "$MIN" = "15.0"', workflow)
        self.assertIn('/tmp/compat-udid', workflow)

    def test_probe_dispatch_has_one_cell_and_skips_app_suite(self):
        workflow = (ROOT / '.github/workflows/ios-compat.yml').read_text()
        include = next(line for line in workflow.splitlines() if 'include: ${{ fromJSON' in line)
        arrays = re.findall(r"'(\[.*?\])'", include)
        self.assertEqual(len(arrays), 2)
        probe, normal = map(json.loads, arrays)
        self.assertEqual(probe, [{'runner': 'macos-15', 'pick': 'oldest', 'label': 'macos15-oldest'}])
        self.assertEqual([cell['label'] for cell in normal], ['macos15-oldest', 'macos15-newest', 'macos26-newest'])
        self.assertIn("github.event_name == 'workflow_dispatch' && inputs.translation_probe", include)
        app_guard = "if: github.event_name != 'workflow_dispatch' || !inputs.translation_probe"
        self.assertEqual(workflow.count(app_guard), 4)
        for name in ('Build and test the app (not part of the isolated probe)',
                     'The app still declares iOS 15.0 as its minimum'):
            self.assertIn('- name: ' + name + '\n        ' + app_guard, workflow)
        self.assertIn('- run: brew install xcodegen\n        ' + app_guard, workflow)
        self.assertIn('- run: xcodegen generate\n        ' + app_guard, workflow)

    def test_probe_toolchain_is_local_pinned_and_failure_artifact_is_scoped(self):
        workflow = (ROOT / '.github/workflows/ios-compat.yml').read_text()
        self.assertNotIn('brew install cmake', workflow)
        self.assertNotIn('CMAKE_POLICY_VERSION_MINIMUM', workflow)
        self.assertIn('python3 -m venv "$RUNNER_TEMP/translation-cmake"', workflow)
        self.assertIn('--only-binary=:all: --no-deps --require-hashes -r probes/runtime-translation/cmake-requirements.txt', workflow)
        self.assertIn('export PATH="$RUNNER_TEMP/translation-cmake/bin:$PATH"', workflow)
        self.assertIn("cmake --version | grep -Fx 'cmake version 3.31.10'", workflow)
        requirements = (PROBE / 'cmake-requirements.txt').read_text()
        entries = [line for line in requirements.splitlines() if line and not line.startswith('#')]
        self.assertEqual(len(entries), 1)
        self.assertRegex(entries[0], r'^cmake==3\.31\.10 --hash=sha256:[0-9a-f]{64}$')
        self.assertIn("if: failure() && (github.event_name != 'workflow_dispatch' || !inputs.translation_probe)", workflow)

    def test_models_have_both_byte_and_digest_constraints(self):
        records = json.loads((PROBE / 'model-manifest.json').read_text())
        self.assertEqual(len(records), 3)
        self.assertEqual(len({r['name'] for r in records}), 3)
        for record in records:
            self.assertEqual(Path(record['name']).name, record['name'])
            self.assertTrue(record['url'].startswith('https://firefox-settings-attachments.cdn.mozilla.net/'))
            for prefix in ('compressed', 'decompressed'):
                self.assertGreater(record[prefix + '_size'], 0)
                self.assertRegex(record[prefix + '_sha256'], r'^[0-9a-f]{64}$')
        fetch = (PROBE / 'fetch_models.py').read_text()
        self.assertIn('compressed integrity mismatch', fetch)
        self.assertIn('decompressed integrity mismatch', fetch)

    def test_engine_cannot_be_a_stub_or_skip_missing_models(self):
        patch = (PROBE / 'core-probe.patch').read_text()
        self.assertIn('if(NOT TRANSLATEKIT_WITH_ENGINE)', patch)
        self.assertIn('FATAL_ERROR', patch)
        cpp = (PROBE / 'translation_probe.cpp').read_text()
        self.assertIn('if (argc != 2)', cpp)
        self.assertIn('tk_load_model(ctx,&spec,&m)', cpp)
        self.assertIn('tk_translate(m,input,0,&r)', cpp)
        self.assertIn('return status;', cpp)
        self.assertNotIn('TK_TEST_MODEL_DIR', cpp)

    def test_shell_syntax(self):
        for script in (ROOT / 'scripts/run_translation_probe.sh', PROBE / 'run-probe-build.sh'):
            subprocess.run(['bash', '-n', str(script)], check=True)

    def test_compatibility_mode_refuses_unsupported_operations(self):
        patch = (PROBE / 'pathie-floor26.patch').read_text()
        self.assertEqual(patch.count('+  throw'), 2)
        self.assertIn('+  throw Pathie::ErrnoError(ENOSYS)', patch)
        self.assertIn('+  throw ErrnoError(ENOSYS)', patch)
        self.assertIn('PATHIE_INFERENCE_UTF8_ONLY', patch)
        changed = re.findall(r'^\+\+\+ b/(.+)$', patch, re.MULTILINE)
        self.assertEqual(sorted(changed), [
            'inference/marian-fork/src/3rd_party/pathie-cpp/src/path.cpp',
            'inference/marian-fork/src/3rd_party/pathie-cpp/src/pathie.cpp',
        ])


if __name__ == '__main__':
    unittest.main()
