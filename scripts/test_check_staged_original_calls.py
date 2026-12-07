import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

P = Path(__file__).resolve().parent / 'check_staged_original_calls.py'
spec = importlib.util.spec_from_file_location('check_staged_original_calls', P)
g = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = g
spec.loader.exec_module(g)

GOOD = '''
struct V {
    private func accept(_ r: Int) {}
    private func acceptImported(_ result: Int, sharedName: String? = nil) {
        DispatchQueue.global().async {
            DispatchQueue.main.async {
                ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: a, previewValidated: false),
                                           discardImportedPhoto: {}, showPreviewFailure: { busy = false },
                                           discardStagedOriginal: {}, accepted: { _ in })
            }
            DispatchQueue.main.async {
                ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: a, previewValidated: true),
                                           discardImportedPhoto: { discardImport(photo) }, showPreviewFailure: {},
                                           discardStagedOriginal: {
                    guard let name = sharedName else { return }
                    DispatchQueue.global().async { SharedInbox.discard(name, container: c) }
                }, accepted: { discardStaged in discardStaged() })
            }
        }
    }
    private func other() {}
}
'''


def tree(app_text, extra=None):
    root = Path(tempfile.mkdtemp())
    (root / 'Sources').mkdir()
    (root / 'Sources/ReporterApp.swift').write_text(app_text)
    for name, text in (extra or {}).items():
        (root / name).parent.mkdir(parents=True, exist_ok=True)
        (root / name).write_text(text)
    return root


class AuditTests(unittest.TestCase):
    def test_good_tree_passes(self):
        self.assertEqual(g.audit(tree(GOOD)), [])

    def test_discard_moved_into_the_failure_path_fails(self):
        bad = GOOD.replace('discardStagedOriginal: {}, accepted: { _ in })',
                           'discardStagedOriginal: { SharedInbox.discard(n, container: c) }, accepted: { _ in })')
        self.assertTrue(g.audit(tree(bad)))

    def test_discard_called_outside_the_closure_fails(self):
        bad = GOOD.replace('private func other() {}', 'private func other() { SharedInbox.discard(n, container: c) }')
        self.assertTrue(any('rule 1' in p for p in g.audit(tree(bad))))

    def test_second_call_in_another_file_fails(self):
        extra = {'Sources/Other.swift': 'func f() { SharedInbox.discard(n, container: c) }'}
        self.assertTrue(any('rule 1' in p for p in g.audit(tree(GOOD, extra))))

    def test_call_before_validation_in_accept_fails(self):
        bad = GOOD.replace('DispatchQueue.global().async {\n            DispatchQueue.main.async {\n                ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: a, previewValidated: false)',
                           'SharedInbox.discard(n, container: c)\n        DispatchQueue.global().async {\n            DispatchQueue.main.async {\n                ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: a, previewValidated: false)')
        self.assertTrue(g.audit(tree(bad)))

    def test_commented_call_is_ignored(self):
        text = GOOD.replace('private func other() {}', '// SharedInbox.discard(x, container: c)\n    private func other() {}')
        self.assertEqual(g.audit(tree(text)), [])

    def test_block_commented_call_is_ignored(self):
        text = GOOD.replace('private func other() {}', '/* SharedInbox.discard(x, container: c) */\n    private func other() {}')
        self.assertEqual(g.audit(tree(text)), [])

    def test_multiline_and_nested_block_comment_call_is_ignored(self):
        text = GOOD.replace('private func other() {}', '/* outer /* inner */\n SharedInbox.discard(x, container: c)\n */\n    private func other() {}')
        self.assertEqual(g.audit(tree(text)), [])

    def test_block_comment_cannot_stand_in_for_the_real_call(self):
        bad = GOOD.replace('DispatchQueue.global().async { SharedInbox.discard(name, container: c) }',
                           '/* SharedInbox.discard(name, container: c) */')
        self.assertTrue(g.audit(tree(bad)))

    def test_call_text_inside_a_string_is_not_a_call(self):
        text = GOOD.replace('private func other() {}', 'private func other() { let s = "SharedInbox.discard(x, container: c)" }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_brace_inside_a_string_does_not_break_closure_matching(self):
        text = GOOD.replace('guard let name = sharedName else { return }', 'guard let name = sharedName else { return }\n                    let note = "} {"')
        self.assertEqual(g.audit(tree(text)), [])

    def test_triple_quoted_string_is_ignored(self):
        text = GOOD.replace('private func other() {}', 'private func other() { let s = """\n SharedInbox.discard(x, container: c)\n """ }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_token_only_inside_a_raw_string_is_not_a_call(self):
        text = GOOD.replace('private func other() {}', 'private func other() { let s = #"SharedInbox.discard(x, container: c)"# }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_raw_string_with_many_hashes_and_embedded_quotes(self):
        text = GOOD.replace('private func other() {}', 'private func other() { let s = ###"a "# b "## SharedInbox.discard(x, container: c)"### }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_multiline_raw_string_is_ignored(self):
        text = GOOD.replace('private func other() {}', 'private func other() { let s = #"""\n SharedInbox.discard(x, container: c)\n """# }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_raw_string_inside_the_closure_does_not_stand_in_for_the_call(self):
        bad = GOOD.replace('DispatchQueue.global().async { SharedInbox.discard(name, container: c) }',
                           'let note = #"SharedInbox.discard(name, container: c)"#')
        self.assertTrue(g.audit(tree(bad)))

    def test_hash_directives_are_not_mistaken_for_raw_strings(self):
        text = GOOD.replace('private func other() {}', 'private func other() {\n #if DEBUG\n let f = #file\n #endif\n }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_flag_beyond_a_long_argument_list_is_still_found(self):
        pad = ' ' * 1200
        text = GOOD.replace('previewValidated: true)', pad + 'previewValidated: true)')
        self.assertEqual(g.audit(tree(text)), [])

    def test_flag_outside_the_call_parentheses_is_not_used(self):
        bad = GOOD.replace('previewValidated: true)', 'previewValidated: false)').replace(
            'ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: a, previewValidated: false),\n                                           discardImportedPhoto: { discardImport(photo) }',
            'ImportCompletionRunner.run(ImportCompletion.classify(generationCurrent: a),\n                                           discardImportedPhoto: { discardImport(photo) }')
        self.assertTrue(g.audit(tree(bad)))

    def test_unbalanced_run_call_fails_closed(self):
        bad = GOOD.replace('accepted: { discardStaged in discardStaged() })', 'accepted: { discardStaged in discardStaged() }')
        self.assertTrue(g.audit(tree(bad)))

    def test_missing_function_fails(self):
        self.assertTrue(g.audit(tree('struct V {}')))

    def test_discard_inside_ordinary_interpolation_outside_the_closure_fails(self):
        call = 'SharedInbox.discard(n, container: c)'
        text = GOOD.replace('private func other() {}', 'private func other() { let s = "x\\(' + call + ')y" }')
        self.assertTrue(any('rule 1' in p for p in g.audit(tree(text))))

    def test_discard_inside_raw_interpolation_outside_the_closure_fails(self):
        call = 'SharedInbox.discard(n, container: c)'
        text = GOOD.replace('private func other() {}', 'private func other() { let s = #"x\\#(' + call + ')y"# }')
        self.assertTrue(any('rule 1' in p for p in g.audit(tree(text))))

    def test_discard_inside_triple_quoted_interpolation_fails(self):
        call = 'SharedInbox.discard(n, container: c)'
        text = GOOD.replace('private func other() {}', 'private func other() { let s = """\n\\(' + call + ')\n""" }')
        self.assertTrue(any('rule 1' in p for p in g.audit(tree(text))))

    def test_nested_string_with_parens_inside_interpolation_is_balanced(self):
        text = GOOD.replace('private func other() {}', 'private func other() { let s = "a\\(f(")"))b" }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_plain_backslash_hash_text_in_raw_string_is_not_interpolation(self):
        call = 'SharedInbox.discard(n, container: c)'
        text = GOOD.replace('private func other() {}', 'private func other() { let s = #"x\\(' + call + ')y"# }')
        self.assertEqual(g.audit(tree(text)), [])

    def test_real_repository_passes(self):
        self.assertEqual(g.audit(Path(__file__).resolve().parents[1]), [])


if __name__ == '__main__':
    unittest.main()
