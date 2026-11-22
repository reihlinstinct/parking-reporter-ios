import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('dashboard', Path(__file__).with_name('dashboard.py'))
d = importlib.util.module_from_spec(spec)
spec.loader.exec_module(d)


class DashboardTests(unittest.TestCase):
    def test_report_level_not_package_or_method_counts(self):
        result = d.parse_jacoco(b'<report><package><counter type="LINE" covered="999" missed="0"/></package><counter type="LINE" covered="3710" missed="2959"/></report>')
        self.assertEqual(result, {'covered':3710, 'missed':2959, 'total':6669, 'percent':55.63})

    def test_standard_jacoco_dtd_is_not_fetched(self):
        xml = b'<!DOCTYPE report PUBLIC "-//JACOCO//DTD Report 1.1//EN" "report.dtd"><report><counter type="LINE" covered="1" missed="1"/></report>'
        self.assertEqual(d.parse_jacoco(xml)['percent'], 50.0)

    def test_bad_or_zero_counters_rejected(self):
        for xml in (b'<report/>', b'<report><counter type="LINE" covered="0" missed="0"/></report>', b'<!DOCTYPE x><report/>', b'<report><counter type="LINE" covered="-1" missed="2"/></report>'):
            with self.subTest(xml=xml), self.assertRaises(ValueError):
                d.parse_jacoco(xml)

    def test_issue_pagination_excludes_prs(self):
        page = [{'state':'open'}] * 99 + [{'state':'closed', 'pull_request':{}}]
        with patch.object(d, 'api', side_effect=[page, [{'state':'closed'}]]):
            self.assertEqual(d.issue_counts('owner/repo', None), {'open':99, 'closed':1})

    def sample(self, coverage=None):
        return {'platform':'ios', 'revision':'a'*40, 'updated_at':'2026-11-22T12:00:00Z',
                'source':{'application':100, 'tests':30}, 'issues':{'open':5, 'closed':10},
                'coverage':coverage, 'history':[{'date':'2026-11-22','application':100,'tests':30}]}

    def test_unmeasured_is_not_zero(self):
        svg = d.render(self.sample())
        self.assertIn('Not measured', svg)
        self.assertIn('Not 0%', svg)
        self.assertNotIn('0.0%', svg)

    def test_coverage_revision_and_scope_visible(self):
        c = {'covered':3710, 'total':6669, 'percent':55.63, 'measured_at':'2026-11-20T00:00:00Z', 'revision':'b'*40}
        svg = d.render(self.sample(c))
        for text in ('55.63%', '6,669', 'bbbbbbbbbb', '2026-11-20', 'excludes api-bridge', 'Not remeasured'):
            self.assertIn(text.lower(), svg.lower())

    def test_daily_history_replaces_day_without_inventing_past(self):
        old = {'history':[], 'coverage':None}
        with patch.object(d, 'git', return_value='a'*40), patch.object(d, 'source_counts', return_value={'application':10,'tests':5}), patch.object(d, 'issue_counts', return_value={'open':1,'closed':2}):
            first = d.measure('repo', 'ios', None, old)
            second = d.measure('repo', 'ios', None, first)
        self.assertEqual(len(second['history']), 1)
        self.assertEqual(second['history'][0]['application'], 10)

    def test_previous_coverage_keeps_original_date_and_revision(self):
        previous = {'revision':'b'*40, 'measured_at':'2026-11-20T00:00:00Z'}
        with patch.object(d, 'git', return_value='a'*40), patch.object(d, 'source_counts', return_value={'application':10,'tests':5}), patch.object(d, 'issue_counts', return_value={'open':1,'closed':2}), patch.object(d, 'android_coverage', return_value=None):
            result = d.measure('repo', 'android', None, {'history':[], 'coverage':previous})
        self.assertEqual(result['coverage'], previous)
        self.assertNotEqual(result['coverage']['revision'], result['revision'])

    def test_source_scope_counts_nonblank_comments_and_tests(self):
        import os
        cwd = os.getcwd()
        with tempfile.TemporaryDirectory() as tmp:
            try:
                os.chdir(tmp)
                Path('src/test').mkdir(parents=True)
                Path('src/App.kt').write_text('// comment\n\nfun main() {}\n')
                Path('src/test/AppTest.kt').write_text('// test\n')
                with patch.object(d, 'git', return_value='src/App.kt\nsrc/test/AppTest.kt'):
                    self.assertEqual(d.source_counts(), {'application':2,'tests':1})
            finally:
                os.chdir(cwd)


if __name__ == '__main__':
    unittest.main()
