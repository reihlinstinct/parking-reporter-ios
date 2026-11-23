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

    def test_source_scope_is_production_and_app_tests_only(self):
        import json
        with patch.object(d, 'git', return_value='app/src/main/java/App.kt\napp/src/test/java/Test.java\napp/src/debug/java/Debug.kt\napi-bridge/src/main/java/Bridge.java\napp/src/main/assets/data.json'), patch.object(d, 'cloc_path', return_value=Path('/tmp/cloc.pl')), patch.object(d.subprocess, 'check_output', return_value=json.dumps({'SUM':{'code':12}})) as run:
            self.assertEqual(d.source_counts('android'), {'application':12,'tests':12})
            self.assertEqual(run.call_count, 2)


    def test_publication_writes_only_the_two_data_files_and_data_branch(self):
        calls = []
        def fake_api(repo, path, token=None, data=None, method=None):
            calls.append((path, data, method))
            if path.startswith('git/ref/'):
                return {'object':{'sha':'parent'}}
            return {'sha':'new-object', 'html_url':'https://example.invalid/commit'}
        with patch.object(d, 'api', side_effect=fake_api):
            d.publish('reihlinstinct/parking-reporter-app', 'not-a-real-token', self.sample(), '<svg/>')
        tree = next(data for path,data,method in calls if path == 'git/trees')
        self.assertEqual({entry['path'] for entry in tree['tree']}, {'metrics.json','dashboard.svg'})
        writes = [(path,data) for path,data,method in calls if method == 'PATCH']
        self.assertEqual(writes, [('git/refs/heads/dashboard-assets', {'sha':'new-object','force':False})])
        self.assertTrue(all('/main' not in path for path,_,_ in calls))

    def test_workflow_permission_and_trusted_main_bounds(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / '.github/workflows/readme-dashboard.yml').read_text()
        self.assertEqual(workflow.count('contents: write'), 1)
        self.assertIn("github.event_name != 'pull_request'", workflow)
        self.assertIn('ref: main', workflow)
        self.assertIn("github.ref == 'refs/heads/main'", workflow)
        self.assertIn('persist-credentials: false', workflow)
        self.assertNotIn('pull_request_target', workflow)
        self.assertNotIn('secrets.', workflow)
        self.assertIn('timeout-minutes: 3', workflow)
        allowed = '["workflow_dispatch","schedule","workflow_run"]' if root.name == 'android' else '["push","workflow_dispatch","schedule"]'
        # Directory names vary in CI; derive platform from the checked workflow command.
        if '--platform android' in workflow:
            allowed = '["workflow_dispatch","schedule","workflow_run"]'
        else:
            allowed = '["push","workflow_dispatch","schedule"]'
        self.assertIn("contains(fromJSON('" + allowed + "'), github.event_name)", workflow)
        self.assertNotIn('issues:\n', workflow)
        self.assertNotIn('head_sha }}', workflow)

    def test_executable_publication_policy(self):
        repo = 'reihlinstinct/parking-reporter-app'
        base = {'repository':{'full_name':repo, 'private':False}}
        main = 'refs/heads/main'
        self.assertTrue(d.publication_allowed('android', repo, 'schedule', main, base))
        self.assertTrue(d.publication_allowed('ios', repo, 'push', main, base))
        for event in ('pull_request', 'pull_request_target', 'issues', 'unknown', 'push'):
            self.assertFalse(d.publication_allowed('android', repo, event, main, base))
        for ref in ('refs/heads/feature', 'refs/pull/1/merge', '', 'refs/tags/v1'):
            self.assertFalse(d.publication_allowed('android', repo, 'workflow_dispatch', ref, base))
        for source in ({}, {'full_name':'other/repo','private':False}, {'full_name':repo,'private':True}):
            self.assertFalse(d.publication_allowed('android', repo, 'schedule', main, {'repository':source}))
        event = dict(base, workflow_run={'conclusion':'success', 'event':'push', 'head_branch':'main', 'head_repository':{'full_name':repo}})
        self.assertTrue(d.publication_allowed('android', repo, 'workflow_run', main, event))
        for key,value in [('conclusion','failure'), ('event','pull_request'), ('head_branch','feature'), ('head_repository',{'full_name':'fork/repo'})]:
            broken = dict(event, workflow_run=dict(event['workflow_run'], **{key:value}))
            self.assertFalse(d.publication_allowed('android', repo, 'workflow_run', main, broken))
        self.assertFalse(d.publication_allowed('ios', repo, 'workflow_run', main, event))

    def test_new_write_baseline_is_one_exact_finding(self):
        import json
        root = Path(__file__).resolve().parents[2]
        baseline = json.loads((root / '.github/scorecard-baseline.json').read_text())
        matches = [f for f in baseline['findings'] if f['path'] == '.github/workflows/readme-dashboard.yml']
        self.assertEqual(len(matches), 1)
        self.assertEqual({k:matches[0][k] for k in ('rule','scope','evidence')}, {'rule':'job-write','scope':'publish','evidence':'contents: write'})
        self.assertIn('dashboard-assets', matches[0]['reason'])
        self.assertIn('docs/README_METRICS_WRITES.md', matches[0]['reason'])


if __name__ == '__main__':
    unittest.main()
