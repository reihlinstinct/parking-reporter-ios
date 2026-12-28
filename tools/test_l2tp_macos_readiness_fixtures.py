"""Offline synthetic fixture tests for the macOS runner readiness parser.

Contract under test: ``readiness_state()``, ``summarize_status()`` and
``record_readiness()`` in ``tools/l2tp_macos.py`` at reviewed PR #261 head
ce12712e19f478c83617a3927e29e8c269b50e53, as exercised by the existing
``tools/test_l2tp_macos.py``.

Every sample below is synthetic, invented for this test from the parser's
documented contract. None of them is an actual runner capture, and none is
presented as one. This file is offline and standard-library only: it does
not run any external command, open a tunnel, or touch a live service. It is
a first offline slice only, not live route proof.

Run from the repository root or from ``tools/``:
    python3 tools/test_l2tp_macos_readiness_fixtures.py
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import l2tp_macos  # noqa: E402


# Each fixture is (label, synthetic sample, expected readiness_state()).
# The label states the provenance of the sample: synthetic in every case.
ALLOWED_FIXTURES = [
    ('synthetic: bare Connecting', 'Connecting', 'Connecting'),
    ('synthetic: bare Connected', 'Connected', 'Connected'),
    ('synthetic: bare Disconnected', 'Disconnected', 'Disconnected'),
    ('synthetic: Connecting with one parenthesised detail',
     'Connecting (Negotiating)', 'Connecting'),
    ('synthetic: Connected with one parenthesised detail',
     'Connected (Ready)', 'Connected'),
    ('synthetic: Disconnected with one parenthesised detail',
     'Disconnected (Idle)', 'Disconnected'),
    ('synthetic: Disconnected with authentication detail',
     'Disconnected (Authentication failure)', 'Disconnected'),
    ('synthetic: Connecting with authentication-method detail',
     'Connecting (Authentication method: Shared Secret)', 'Connecting'),
    ('synthetic: empty parenthesised detail', 'Connected ()', 'Connected'),
    ('synthetic: Disconnected detail may itself say disconnected',
     'Disconnected (disconnected by peer)', 'Disconnected'),
    ('synthetic: surrounding whitespace on the first line is stripped',
     '  Connecting (synthetic detail)  ', 'Connecting'),
    ('synthetic: later lines do not change a valid first line',
     'Connected\nsynthetic second line', 'Connected'),
    ('synthetic: later lines do not change a valid first line with detail',
     'Disconnected (Idle)\nsynthetic second line', 'Disconnected'),
]

# Representative malformed inputs. Each must fail closed: readiness_state()
# returns '' so the caller can never treat it as Connecting or Connected.
MALFORMED_FIXTURES = [
    ('synthetic: empty input', ''),
    ('synthetic: whitespace-only input', '   '),
    ('synthetic: unknown state word', 'Ready'),
    ('synthetic: lowercase state word', 'connected'),
    ('synthetic: state word with a suffix', 'Connectedness (Ready)'),
    ('synthetic: text before the state word', 'Status: Connected'),
    ('synthetic: colon detail instead of parentheses',
     'Connecting: synthetic detail'),
    ('synthetic: no space before the parenthesised detail',
     'Connected(Ready)'),
    ('synthetic: two spaces before the parenthesised detail',
     'Connected  (Ready)'),
    ('synthetic: nested parentheses', 'Connected ((Ready))'),
    ('synthetic: nested parentheses inside the detail',
     'Connected (Ready (nested))'),
    ('synthetic: repeated parenthesised groups',
     'Connected (Ready) (again)'),
    ('synthetic: trailing text after the detail',
     'Connected (Ready) trailing text'),
    ('synthetic: trailing text after a bare state', 'Connected now'),
    ('synthetic: trailing punctuation', 'Connected.'),
    ('synthetic: unbalanced opening parenthesis', 'Connected (Ready'),
    ('synthetic: unbalanced closing parenthesis', 'Connected Ready)'),
    ('synthetic: detail closed early, then more text',
     'Connected (Rea)dy)'),
    ('synthetic: Connecting detail says disconnected',
     'Connecting (peer disconnected)'),
    ('synthetic: Connected detail says Disconnected',
     'Connected (Disconnected)'),
    ('synthetic: Connected detail says DISCONNECTED in upper case',
     'Connected (DISCONNECTED synthetic detail)'),
    ('synthetic: empty first line, valid state on the second line',
     '\nConnected'),
    ('synthetic: malformed first line, valid state on the second line',
     'synthetic preamble\nConnected'),
]

# Fixed diagnostic classes from summarize_status(). Each fixture is
# (label, synthetic sample, expected sorted classes).
SUMMARY_FIXTURES = [
    ('synthetic: connected class only', 'Connected', ['connected']),
    ('synthetic: connecting class only', 'Connecting', ['connecting']),
    ('synthetic: disconnected does not also yield connected',
     'Disconnected', ['disconnected']),
    ('synthetic: authentication wording is a hint, not a failure class',
     'Disconnected (Authentication failure)',
     ['authentication_hint', 'disconnected']),
    ('synthetic: shared-secret wording is the same authentication hint',
     'Connecting (Authentication method: Shared Secret)',
     ['authentication_hint', 'connecting']),
    ('synthetic: not-responding wording', 'Disconnected (peer not responding)',
     ['disconnected', 'peer_no_response']),
    ('synthetic: no-response wording', 'Connecting (no response yet)',
     ['connecting', 'peer_no_response']),
    ('synthetic: ppp error wording', 'Disconnected (ppp error)',
     ['device_error', 'disconnected']),
    ('synthetic: no known wording yields no classes',
     'synthetic unrecognised text', []),
    ('synthetic: empty input yields no classes', '', []),
]

SYNTHETIC_MARKER = 'SYNTHETIC-DETAIL-MARKER-0123456789'


class ReadinessStateFixtureTest(unittest.TestCase):
    def test_allowed_synthetic_fixtures_classify_as_documented(self):
        for label, sample, expected in ALLOWED_FIXTURES:
            with self.subTest(label=label):
                self.assertEqual(l2tp_macos.readiness_state(sample), expected)

    def test_malformed_synthetic_fixtures_fail_closed(self):
        for label, sample in MALFORMED_FIXTURES:
            with self.subTest(label=label):
                self.assertEqual(l2tp_macos.readiness_state(sample), '')


class StatusSummaryFixtureTest(unittest.TestCase):
    def test_synthetic_fixtures_yield_only_fixed_classes(self):
        for label, sample, expected in SUMMARY_FIXTURES:
            with self.subTest(label=label):
                self.assertEqual(
                    l2tp_macos.summarize_status(sample), {'classes': expected})


class DiagnosticsRedactionFixtureTest(unittest.TestCase):
    def test_synthetic_detail_is_not_emitted_raw_in_diagnostics(self):
        # Synthetic sample only; the marker stands in for any raw detail.
        sample = f'Connecting (Authentication {SYNTHETIC_MARKER})'
        self.assertEqual(l2tp_macos.readiness_state(sample), 'Connecting')
        summary = l2tp_macos.summarize_status(sample)
        self.assertEqual(summary,
                         {'classes': ['authentication_hint', 'connecting']})
        self.assertNotIn(SYNTHETIC_MARKER, repr(summary))
        with patch.dict(l2tp_macos.READINESS, clear=True):
            l2tp_macos.record_readiness(1, sample)
            # An empty poll keeps the last fixed classes; only the check
            # counter advances. No raw synthetic detail is retained.
            l2tp_macos.record_readiness(2, '')
            self.assertEqual(l2tp_macos.READINESS, {
                'checks': 2,
                'last_classes': ['authentication_hint', 'connecting'],
                'observed_classes': ['authentication_hint', 'connecting'],
            })
            self.assertNotIn(SYNTHETIC_MARKER, repr(l2tp_macos.READINESS))

    def test_malformed_synthetic_detail_is_not_retained_either(self):
        # Synthetic malformed sample: nested parentheses plus the marker.
        sample = f'Connected (({SYNTHETIC_MARKER})) trailing synthetic text'
        self.assertEqual(l2tp_macos.readiness_state(sample), '')
        with patch.dict(l2tp_macos.READINESS, clear=True):
            l2tp_macos.record_readiness(1, sample)
            self.assertEqual(l2tp_macos.READINESS, {
                'checks': 1,
                'last_classes': ['connected'],
                'observed_classes': ['connected'],
            })
            self.assertNotIn(SYNTHETIC_MARKER, repr(l2tp_macos.READINESS))


if __name__ == '__main__':
    unittest.main()
