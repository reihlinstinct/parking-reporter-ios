import importlib.util
import sys
import unittest
from pathlib import Path

P = Path(__file__).resolve().parent / 'check_mock_suite_ran.py'
spec = importlib.util.spec_from_file_location('check_mock_suite_ran', P)
g = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = g
spec.loader.exec_module(g)


def case(name, result):
    return {'nodeType': 'Test Case', 'name': name, 'result': result}


def tree(*cases, suite=g.SUITE):
    return {'testNodes': [{'nodeType': 'Test Plan', 'children': [
        {'nodeType': 'Unit test bundle', 'children': [
            {'nodeType': 'Test Suite', 'name': suite, 'children': list(cases)}]}]}]}


class MockSuiteTests(unittest.TestCase):
    def check(self, data):
        return g.verdict(g.tally(data['testNodes']))

    def test_all_passed_is_ok(self):
        self.assertIsNone(self.check(tree(case('a()', 'Passed'), case('b()', 'Passed'))))

    def test_any_skip_fails(self):
        self.assertIsNotNone(self.check(tree(case('a()', 'Passed'), case('b()', 'Skipped'))))

    def test_all_skipped_fails(self):
        self.assertIsNotNone(self.check(tree(case('a()', 'Skipped'))))

    def test_suite_missing_fails(self):
        self.assertIsNotNone(self.check(tree(case('a()', 'Passed'), suite='OtherTests')))

    def test_failed_case_is_not_a_clean_run(self):
        self.assertIsNotNone(self.check(tree(case('a()', 'Passed'), case('b()', 'Failed'))))

    def test_other_suites_skips_are_ignored(self):
        data = tree(case('a()', 'Passed'))
        data['testNodes'][0]['children'].append({'nodeType': 'Unit test bundle', 'children': [
            {'nodeType': 'Test Suite', 'name': 'OtherTests', 'children': [case('x()', 'Skipped')]}]})
        self.assertIsNone(self.check(data))

    def test_unreadable_input_is_a_warning_not_a_verdict(self):
        self.assertEqual(g.main(['x', '/nonexistent/results.json']), 2)

    def test_export_without_any_test_case_is_unreadable_not_a_failure(self):
        import json, tempfile
        with tempfile.NamedTemporaryFile('w', suffix='.json', delete=False) as handle:
            json.dump({'testNodes': [{'nodeType': 'Test Plan', 'children': []}]}, handle)
        self.assertEqual(g.main(['x', handle.name]), 2)


if __name__ == '__main__':
    unittest.main()
