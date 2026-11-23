#!/usr/bin/env python3
"""Read-only measurements and SVG rendering. Python standard library + pinned cloc; never runs app code."""
import argparse
import hashlib
import html
import io
import json
import os
from pathlib import Path
import subprocess
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
import zipfile
from datetime import datetime, timezone

ASSET_BRANCH = 'dashboard-assets'
SOURCE_EXT = {'.kt', '.java', '.swift', '.m', '.mm', '.h'}


def git(*args):
    return subprocess.check_output(['git', *args], text=True).strip()


def request(url, token=None, data=None, method=None):
    headers = {'Accept': 'application/vnd.github+json', 'User-Agent': 'readme-metrics'}
    if token:
        headers['Authorization'] = 'Bearer ' + token
    payload = None if data is None else json.dumps(data).encode()
    req = urllib.request.Request(url, data=payload, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=60) as response:
        return json.load(response)


def api(repo, path, token=None, data=None, method=None):
    return request('https://api.github.com/repos/' + repo + '/' + path, token, data, method)


CLOC_URL = 'https://raw.githubusercontent.com/AlDanial/cloc/v2.08/cloc'
CLOC_SHA256 = '0a551a86c7785880bcaa0fdfe6107c064abfbebc7cc26b7eaeac423fe2c0d49e'


def cloc_path():
    # Pin both the version and bytes. Do not execute a changed upstream download.
    import tempfile
    path = Path(tempfile.gettempdir()) / 'readme-metrics-cloc-2.08.pl'
    if not path.exists():
        with urllib.request.urlopen(CLOC_URL, timeout=30) as response:
            blob = response.read(2_000_001)
        if len(blob) > 2_000_000 or hashlib.sha256(blob).hexdigest() != CLOC_SHA256:
            raise ValueError('Pinned cloc download mismatch')
        path.write_bytes(blob)
    if hashlib.sha256(path.read_bytes()).hexdigest() != CLOC_SHA256:
        raise ValueError('Cached cloc checksum mismatch')
    return path


def source_counts(platform):
    """cloc 2.08, tracked production/app-test code only, matching the source report."""
    import tempfile
    production = ('app/src/main/',) if platform == 'android' else ('Sources/',)
    tests = ('app/src/test/', 'app/src/androidTest/') if platform == 'android' else ('Tests/',)
    suffixes = {'.kt', '.java'} if platform == 'android' else {'.swift'}
    tracked = git('ls-files').splitlines()
    totals = {}
    cloc = cloc_path()
    for key, prefixes in [('application', production), ('tests', tests)]:
        names = [n for n in tracked if n.startswith(prefixes) and Path(n).suffix in suffixes]
        if not names:
            totals[key] = 0
            continue
        with tempfile.TemporaryDirectory() as directory:
            listing = Path(directory) / 'files.txt'
            listing.write_text('\n'.join(names) + '\n')
            result = subprocess.check_output(['perl', str(cloc), '--json', '--quiet', '--list-file=' + str(listing)], text=True)
        totals[key] = json.loads(result)['SUM']['code']
    return totals


def issue_counts(repo, token):
    # The issues endpoint includes pull requests. Exclude them before counting.
    counts = {'open': 0, 'closed': 0}
    page = 1
    while True:
        items = api(repo, 'issues?state=all&per_page=100&page=' + str(page), token)
        for issue in items:
            if 'pull_request' not in issue:
                counts[issue['state']] += 1
        if len(items) < 100:
            return counts
        page += 1
        if page > 1000:
            raise ValueError('Issue pagination limit reached; refusing partial counts')


def parse_jacoco(blob):
    # JaCoCo emits this fixed external DTD. Remove it without fetching anything.
    known_dtd = b'<!DOCTYPE report PUBLIC "-//JACOCO//DTD Report 1.1//EN" "report.dtd">'
    blob = blob.replace(known_dtd, b'', 1)
    if len(blob) > 8_000_000 or b'<!DOCTYPE' in blob.upper() or b'<!ENTITY' in blob.upper():
        raise ValueError('Unsupported XML')
    root = ET.fromstring(blob)
    if root.tag != 'report':
        raise ValueError('Expected JaCoCo report')
    counters = [c for c in root.findall('counter') if c.get('type') == 'LINE']
    if len(counters) != 1:
        raise ValueError('Expected one report-level LINE counter')
    covered, missed = int(counters[0].get('covered')), int(counters[0].get('missed'))
    if min(covered, missed) < 0 or covered + missed == 0:
        raise ValueError('Invalid line counts')
    return {'covered': covered, 'missed': missed, 'total': covered + missed,
            'percent': round(covered * 100 / (covered + missed), 2)}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def artifact_zip(repo, artifact, token):
    # Obtain a signed URL without forwarding the GitHub token to artifact storage.
    url = 'https://api.github.com/repos/' + repo + '/actions/artifacts/' + str(artifact['id']) + '/zip'
    req = urllib.request.Request(url, headers={'Authorization': 'Bearer ' + token})
    try:
        urllib.request.build_opener(NoRedirect()).open(req, timeout=60)
    except urllib.error.HTTPError as error:
        if error.code != 302:
            raise
        location = error.headers['Location']
    else:
        raise ValueError('Expected artifact redirect')
    if not location.startswith('https://'):
        raise ValueError('Unsafe artifact URL')
    with urllib.request.urlopen(location, timeout=60) as response:
        blob = response.read(30_000_001)
    if len(blob) > 30_000_000:
        raise ValueError('Artifact too large')
    digest = artifact.get('digest')
    if not digest or digest != 'sha256:' + hashlib.sha256(blob).hexdigest():
        raise ValueError('Artifact digest mismatch or absent')
    return blob


def android_coverage(repo, token):
    runs = api(repo, 'actions/workflows/android.yml/runs?branch=main&status=success&per_page=20', token)
    for run in runs['workflow_runs']:
        if run['head_repository']['full_name'] != repo or run['head_branch'] != 'main' or run['event'] not in {'push', 'workflow_dispatch', 'schedule'}:
            continue
        # Never attribute a fork, PR or future/non-integrated revision to main.
        if subprocess.run(['git', 'merge-base', '--is-ancestor', run['head_sha'], 'HEAD'], capture_output=True).returncode:
            continue
        artifacts = api(repo, 'actions/runs/' + str(run['id']) + '/artifacts?per_page=100', token)['artifacts']
        matches = [a for a in artifacts if a['name'] == 'unit-test-report' and not a['expired']]
        if not matches:
            continue
        artifact = matches[0]
        with zipfile.ZipFile(io.BytesIO(artifact_zip(repo, artifact, token))) as archive:
            reports = [i for i in archive.infolist() if i.filename.endswith('/jacocoDebugUnitTestReport.xml') or i.filename == 'jacocoDebugUnitTestReport.xml']
            if len(reports) != 1 or reports[0].file_size > 8_000_000:
                raise ValueError('Expected one bounded debug unit-test report')
            counts = parse_jacoco(archive.read(reports[0]))
        return dict(counts, revision=run['head_sha'], measured_at=artifact['created_at'],
                    run_url=run['html_url'], artifact_id=artifact['id'], digest=artifact['digest'],
                    scope='Debug JVM app classes only; excludes api-bridge and emulator/E2E')
    return None


def previous(repo, token):
    try:
        data = api(repo, 'contents/metrics.json?ref=' + ASSET_BRANCH, token)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return {'history': [], 'coverage': None}
        raise
    import base64
    result = json.loads(base64.b64decode(data['content']))
    if result['repository'] != repo:
        raise ValueError('Previous repository mismatch')
    return result


def measure(repo, platform, token, old):
    revision = git('rev-parse', 'HEAD')
    now = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    source = source_counts(platform)
    issues = issue_counts(repo, token)
    coverage = android_coverage(repo, token) if platform == 'android' else None
    if coverage is None and platform == 'android':
        coverage = old.get('coverage')  # Preserve original date/revision, never relabel it.
    history = list(old.get('history', []))
    point = dict(date=now[:10], revision=revision, **source, **{'issues_' + k: v for k, v in issues.items()})
    if history and history[-1]['date'] == point['date']:
        history[-1] = point
    else:
        history.append(point)
    return dict(schema=1, repository=repo, platform=platform, revision=revision, updated_at=now,
                source=source, source_scope=('cloc 2.08: app/src/main Kotlin/Java; tests app/src/test + androidTest' if platform == 'android' else 'cloc 2.08: Sources Swift; tests Tests Swift') + '; tracked code only; excludes comments/blank/data/debug/tools/config/docs',
                issues=issues, coverage=coverage, history=history[-180:])


def render(data):
    # Text is escaped even though GitHub metadata is not used as SVG markup.
    def text(x, y, value, size=14, color='#585254', weight=400):
        return f'<text x="{x}" y="{y}" font-size="{size}" fill="{color}" font-weight="{weight}">{html.escape(str(value))}</text>'
    out = ['<svg xmlns="http://www.w3.org/2000/svg" width="900" height="650" viewBox="0 0 900 650" role="img" aria-labelledby="title desc">',
           '<title id="title">Repository dashboard</title><desc id="desc">Source size, measured line coverage and issue counts. Dates and scopes are shown below each metric.</desc>',
           '<rect width="900" height="650" rx="12" fill="#ffffff"/>',
           '<g font-family="Arial, sans-serif">',
           text(28, 38, 'Repository dashboard / ' + data['platform'].upper(), 24, '#251f21', 600),
           text(28, 64, 'Main ' + data['revision'][:10] + ' | Snapshot ' + data['updated_at'].replace('T', ' ')),
           '<path d="M28 82H872" stroke="#eae9ea"/>',
           text(28, 112, 'Source size', 18, '#251f21', 600),
           text(28, 145, format(data['source']['application'], ',') + ' production code lines', 22, '#251f21', 600),
           text(28, 170, format(data['source']['tests'], ',') + ' test lines'),
           text(28, 194, 'cloc 2.08: excludes blank lines and comment-only lines.', 13),
           text(28, 214, ('app/src/main Kotlin / Java; excludes debug, data and tools.' if data['platform'] == 'android' else 'Sources Swift only; excludes data, tools and extensions.'), 13),
           text(28, 250, ('Source trend' if len(data['history']) > 1 else 'Initial source baseline'), 18, '#251f21', 600)]
    history = data['history']
    highest = max([p['application'] + p['tests'] for p in history] + [1])
    low, top, width, height = 70, 275, 755, 100
    out += [f'<path d="M{low} {top}V{top+height}H{low+width}" stroke="#eae9ea" fill="none"/>']
    for key, color in [('application', '#251f21'), ('tests', '#73a89a')]:
        points = [(low + i * width / max(len(history)-1, 1), top + height - p[key]/highest*height) for i,p in enumerate(history)]
        out.append('<polyline fill="none" stroke="' + color + '" stroke-width="3" points="' + ' '.join(f'{x:.1f},{y:.1f}' for x,y in points) + '"/>')
        for x,y in points[-1:]:
            out.append(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="4" fill="{color}"/>')
    out += [text(28, 283, format(highest, ','), 11), text(49, 379, '0', 11),
            text(70, 398, history[0]['date'], 12), text(730, 398, history[-1]['date'], 12),
            text(70, 422, 'Production', 13, '#251f21'), text(190, 422, 'Tests', 13, '#588577'),
            text(260, 422, ('Daily snapshots; history begins at first collection.' if len(history) > 1 else 'One measured baseline. Trend grows with future daily snapshots.'), 13),
            '<path d="M28 442H872" stroke="#eae9ea"/>', text(28, 472, 'Line coverage', 18, '#251f21', 600)]
    c = data.get('coverage')
    if c:
        out += [text(28, 506, str(c['percent']) + '%', 26, '#251f21', 600),
                text(148, 506, f"{c['covered']:,} / {c['total']:,} executable instrumented lines"),
                '<rect x="28" y="520" width="390" height="8" rx="4" fill="#eae9ea"/>',
                f'<rect x="28" y="520" width="{390*c["percent"]/100:.1f}" height="8" rx="4" fill="#73a89a"/>',
                text(28, 550, 'Debug JVM app classes only (not combined coverage).', 13),
                text(28, 570, 'Excludes api-bridge and emulator / E2E tests.', 13),
                text(28, 590, 'Measured ' + c['measured_at'][:10] + ' at ' + c['revision'][:10], 13),
                text(28, 610, 'Not remeasured for every newer main commit.', 13)]
    else:
        out += [text(28, 506, 'Not measured', 26, '#251f21', 600),
                text(28, 536, 'No verified line-coverage report available.', 13),
                text(28, 558, 'Not 0%. Test counts do not measure coverage.', 13)]
    total = data['issues']['open'] + data['issues']['closed']
    out += [text(560, 472, 'Issues / excludes pull requests', 18, '#251f21', 600),
            text(560, 510, str(data['issues']['open']) + ' open', 24, '#251f21', 600),
            text(720, 510, str(data['issues']['closed']) + ' closed', 24, '#251f21', 600),
            '<rect x="560" y="526" width="300" height="12" rx="4" fill="#eae9ea"/>',
            f'<rect x="560" y="526" width="{300*data["issues"]["closed"]/max(total,1):.1f}" height="12" rx="4" fill="#73a89a"/>',
            text(560, 564, 'Current state, not a release-readiness score.', 13),
            text(28, 638, 'Automatic snapshots from main and existing reports. No app tests or live reports are started.', 12),
            '</g></svg>']
    return '\n'.join(out) + '\n'


def publish(repo, token, data, svg):
    # One atomic update, no application changes or force push. The workflow serializes writers.
    import base64
    try:
        parent = api(repo, 'git/ref/heads/' + ASSET_BRANCH, token)['object']['sha']
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        parent = None
    entries = []
    for path, content in [('metrics.json', json.dumps(data, indent=2) + '\n'), ('dashboard.svg', svg)]:
        blob = api(repo, 'git/blobs', token, {'content': base64.b64encode(content.encode()).decode(), 'encoding':'base64'})
        entries.append({'path':path, 'mode':'100644', 'type':'blob', 'sha':blob['sha']})
    tree = api(repo, 'git/trees', token, {'tree':entries})
    commit = api(repo, 'git/commits', token, {'message':'chore(metrics): refresh README dashboard', 'tree':tree['sha'], 'parents':[parent] if parent else []})
    if parent:
        api(repo, 'git/refs/heads/' + ASSET_BRANCH, token, {'sha':commit['sha'], 'force':False}, 'PATCH')
    else:
        api(repo, 'git/refs', token, {'ref':'refs/heads/' + ASSET_BRANCH, 'sha':commit['sha']})
    return commit['html_url']


def publication_allowed(platform, repository, event_name, ref, event):
    """Defense in depth behind the workflow's event/ref permission boundary."""
    allowed = {'workflow_dispatch', 'schedule', 'workflow_run'} if platform == 'android' else {'push', 'workflow_dispatch', 'schedule'}
    if event_name not in allowed or ref != 'refs/heads/main':
        return False
    source = event.get('repository', {})
    if source.get('full_name') != repository or source.get('private') is not False:
        return False
    if event_name == 'workflow_run':
        run = event.get('workflow_run', {})
        return (run.get('conclusion') == 'success' and run.get('event') in {'push', 'workflow_dispatch', 'schedule'}
                and run.get('head_branch') == 'main'
                and run.get('head_repository', {}).get('full_name') == repository)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', required=True, choices=['reihlinstinct/parking-reporter-app', 'reihlinstinct/parking-reporter-ios'])
    parser.add_argument('--platform', required=True, choices=['android','ios'])
    parser.add_argument('--publish', action='store_true')
    parser.add_argument('--output', default='/tmp/readme-metrics')
    args = parser.parse_args()
    expected = 'android' if args.repo.endswith('-app') else 'ios'
    if args.platform != expected:
        parser.error('Repository/platform mismatch')
    if args.publish:
        event_path = os.environ.get('GITHUB_EVENT_PATH')
        event = json.loads(Path(event_path).read_text()) if event_path else {}
        if not publication_allowed(args.platform, args.repo, os.environ.get('GITHUB_EVENT_NAME'), os.environ.get('GITHUB_REF'), event):
            parser.error('Publication requires an allowed public-repository main event')
    token = os.environ.get('GITHUB_TOKEN')
    old = previous(args.repo, token)
    data = measure(args.repo, args.platform, token, old)
    svg = render(data)
    output = Path(args.output)
    output.mkdir(parents=True, exist_ok=True)
    (output / 'metrics.json').write_text(json.dumps(data, indent=2) + '\n')
    (output / 'dashboard.svg').write_text(svg)
    if args.publish:
        print(publish(args.repo, token, data, svg))


if __name__ == '__main__':
    main()
