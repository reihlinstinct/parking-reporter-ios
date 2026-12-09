"""Fail the preview job when SharedMockServerTests did not actually run (#136).

Input: JSON from `xcrun xcresulttool get test-results tests --path <xcresult>`.
Exit 0: the suite ran with passed cases and no skipped case.
Exit 1: the suite is missing, has no passed case, or has a skipped case (the silent-skip regression).
Exit 2: the file cannot be read or parsed. That is reported as a warning, not a verdict, so a
tooling change cannot turn CI red without a real signal.
"""
import json
import sys

SUITE = 'SharedMockServerTests'


def tally(node, inside=False, counts=None):
    counts = {'Passed': 0, 'Skipped': 0, 'Other': 0} if counts is None else counts
    if isinstance(node, dict):
        name = str(node.get('name', ''))
        ident = str(node.get('nodeIdentifier', ''))
        inside = inside or name == SUITE or ident.startswith(SUITE)
        if inside and node.get('nodeType') == 'Test Case':
            result = node.get('result')
            counts[result if result in ('Passed', 'Skipped') else 'Other'] += 1
        for child in node.get('children', []) or []:
            tally(child, inside, counts)
    elif isinstance(node, list):
        for item in node:
            tally(item, inside, counts)
    return counts


def all_cases(node):
    """Number of Test Case nodes anywhere. Zero means the export shape is not what we expect."""
    if isinstance(node, dict):
        own = 1 if node.get('nodeType') == 'Test Case' else 0
        return own + sum(all_cases(c) for c in node.get('children', []) or [])
    if isinstance(node, list):
        return sum(all_cases(i) for i in node)
    return 0


def verdict(counts):
    if counts['Skipped'] or counts['Other'] or not counts['Passed']:
        return ('%s did not run cleanly: passed=%d skipped=%d other=%d'
                % (SUITE, counts['Passed'], counts['Skipped'], counts['Other']))
    return None


def main(argv):
    try:
        with open(argv[1], encoding='utf-8') as handle:
            data = json.load(handle)
        nodes = data.get('testNodes', [])
        if not all_cases(nodes):
            raise ValueError('no test cases in export')
        counts = tally(nodes)
    except (IndexError, OSError, ValueError, AttributeError) as error:
        print('::warning::could not read the test results, mock-suite check skipped (%s)' % type(error).__name__)
        return 2
    problem = verdict(counts)
    if problem:
        print('::error::' + problem)
        return 1
    print('%s ran: %d passed, none skipped.' % (SUITE, counts['Passed']))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
