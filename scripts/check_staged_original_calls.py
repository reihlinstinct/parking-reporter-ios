"""Call-site audit for the shared-inbox staged original (#216, tracks #153).

The staged original in the shared inbox may only be discarded once a current, preview-validated
protected copy owns the photo. That decision lives in ImportCompletionRunner and is unit tested,
but the call site (`acceptImported` in a SwiftUI view) cannot be driven by a unit test. This
audit makes a misplaced `SharedInbox.discard(` fail CI instead:

1. exactly one `SharedInbox.discard(` call exists in Sources/ and ShareExtension/;
2. it sits inside the `discardStagedOriginal: { ... }` closure of the `ImportCompletionRunner.run`
   call that passes `previewValidated: true`, within `acceptImported`;
3. the preview-failure `ImportCompletionRunner.run` call (`previewValidated: false`) passes an
   empty `discardStagedOriginal: {}`.

Exit 0 on pass, 1 on a violation (message names the rule, never file contents).
"""
import re
import sys
from pathlib import Path

CALL = 'SharedInbox.discard('
APP = 'Sources/ReporterApp.swift'


def code_files(root):
    for folder in ('Sources', 'ShareExtension'):
        base = root / folder
        if base.is_dir():
            yield from sorted(base.rglob('*.swift'))


def strip_comments_and_strings(text):
    """Remove // and (nested) /* */ comments and string literal contents, keeping line breaks.

    A call token or a brace inside a comment or a string must not count as code. Handles
    "..." with escapes and triple-quoted strings. Raw strings (#"..."#) are not handled, and
    none exist in the audited files.
    """
    out = []
    i, n = 0, len(text)
    while i < n:
        two = text[i:i + 2]
        if two == '//':
            while i < n and text[i] != '\n':
                i += 1
        elif two == '/*':
            depth = 1
            i += 2
            while i < n and depth:
                if text[i:i + 2] == '/*':
                    depth += 1
                    i += 2
                elif text[i:i + 2] == '*/':
                    depth -= 1
                    i += 2
                else:
                    if text[i] == '\n':
                        out.append('\n')
                    i += 1
        elif text[i:i + 3] == '"""':
            out.append('""')
            i += 3
            while i < n and text[i:i + 3] != '"""':
                if text[i] == '\\':
                    i += 1
                if i < n and text[i] == '\n':
                    out.append('\n')
                i += 1
            i += 3
        elif text[i] == '"':
            out.append('""')
            i += 1
            while i < n and text[i] != '"' and text[i] != '\n':
                if text[i] == '\\':
                    i += 1
                i += 1
            i += 1
        else:
            out.append(text[i])
            i += 1
    return ''.join(out)


def run_calls(body):
    """(start, previewValidated flag) for each ImportCompletionRunner.run( call in `body`."""
    out = []
    for match in re.finditer(r'ImportCompletionRunner\.run\(', body):
        window = body[match.start():match.start() + 600]
        flag = re.search(r'previewValidated:\s*(true|false)', window)
        out.append((match.start(), flag.group(1) if flag else None))
    return out


def closure_end(text, open_index):
    depth = 0
    for index in range(open_index, len(text)):
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                return index
    return -1


def audit(root):
    problems = []
    total = 0
    for path in code_files(root):
        total += strip_comments_and_strings(path.read_text(errors='ignore')).count(CALL)
    if total != 1:
        problems.append('rule 1: expected exactly one %s call, found %d' % (CALL, total))
    app_path = root / APP
    if not app_path.is_file():
        return problems + ['rule 2: %s is missing' % APP]
    text = strip_comments_and_strings(app_path.read_text(errors='ignore'))
    func = re.search(r'func acceptImported\(', text)
    if not func:
        return problems + ['rule 2: acceptImported not found']
    nxt = re.search(r'\n    (?:private )?func ', text[func.end():])
    body_end = func.end() + nxt.start() if nxt else len(text)
    body = text[func.start():body_end]
    calls = run_calls(body)
    valid = [start for start, flag in calls if flag == 'true']
    failed = [start for start, flag in calls if flag == 'false']
    if len(valid) != 1:
        problems.append('rule 2: expected one previewValidated: true run call in acceptImported, found %d' % len(valid))
    else:
        start = valid[0]
        marker = body.find('discardStagedOriginal:', start)
        brace = body.find('{', marker) if marker != -1 else -1
        end = closure_end(body, brace) if brace != -1 else -1
        if marker == -1 or end == -1:
            problems.append('rule 2: discardStagedOriginal closure not found on the validated run call')
        else:
            inside = body[brace:end]
            if CALL not in inside:
                problems.append('rule 2: SharedInbox.discard is not inside the validated discardStagedOriginal closure')
            if body.count(CALL) != 1:
                problems.append('rule 2: SharedInbox.discard appears outside the validated closure in acceptImported')
    if len(failed) < 1:
        problems.append('rule 3: no previewValidated: false run call found in acceptImported')
    for start in failed:
        window = body[start:start + 900]
        empty = re.search(r'discardStagedOriginal:\s*\{\s*\}', window)
        if not empty:
            problems.append('rule 3: the preview-failure run call must pass an empty discardStagedOriginal')
    return problems


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parents[1]
    problems = audit(root)
    if problems:
        for problem in problems:
            print('::error::' + problem)
        return 1
    print('Staged-original discard call site audit passed.')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
