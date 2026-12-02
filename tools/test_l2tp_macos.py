"""Unit tests for the pure parts of tools/l2tp_macos.py: settings
validation, anchor rendering and failure classification. No network, no
sudo, no plist writes."""
from __future__ import annotations

import socket
import subprocess
import unittest

import l2tp_macos


class SettingsTest(unittest.TestCase):
    GOOD = {'VPN_L2TP_SERVER': 'vpn.example.com', 'VPN_L2TP_PSK': 'p',
            'VPN_L2TP_USERNAME': 'u', 'VPN_L2TP_PASSWORD': 'w'}

    def test_good_settings_pass_through(self):
        self.assertEqual(l2tp_macos.settings(self.GOOD),
                         ('vpn.example.com', 'p', 'u', 'w'))

    def test_server_must_be_hostname_or_ipv4(self):
        for bad in ['https://vpn.example.com', 'vpn.example.com/x', '', 'a b',
                    '-leading-dash.example.com']:
            env = dict(self.GOOD, VPN_L2TP_SERVER=bad)
            with self.assertRaises(l2tp_macos.TunnelError, msg=bad):
                l2tp_macos.settings(env)

    def test_empty_or_nonprintable_credentials_refused(self):
        for key in ['VPN_L2TP_PSK', 'VPN_L2TP_USERNAME', 'VPN_L2TP_PASSWORD']:
            with self.assertRaises(l2tp_macos.TunnelError):
                l2tp_macos.settings(dict(self.GOOD, **{key: ''}))
            with self.assertRaises(l2tp_macos.TunnelError):
                l2tp_macos.settings(dict(self.GOOD, **{key: 'line\nbreak'}))


class AnchorTest(unittest.TestCase):
    def test_anchor_binds_policy_to_ppp_interface(self):
        text = l2tp_macos.anchor_rules('ppp0')
        self.assertIn('block return out quick on ! ppp0 inet proto tcp', text)
        self.assertIn('inet6 proto tcp', text)
        for network in l2tp_macos.PRIVATE_NETWORKS:
            self.assertIn(network, text)
        self.assertIn('scrub on ppp0 all max-mss 1310', text)

    def test_anchor_refuses_unexpected_interface(self):
        for bad in ['en0', 'ppp0; rm -rf /', 'PPP0', '']:
            with self.assertRaises(l2tp_macos.TunnelError, msg=bad):
                l2tp_macos.anchor_rules(bad)


class FailureClassTest(unittest.TestCase):
    def test_fixed_classes_only(self):
        self.assertEqual(l2tp_macos.safe_failure(socket.gaierror()),
                         'dns_resolution_failed')
        self.assertEqual(l2tp_macos.safe_failure(subprocess.TimeoutExpired('x', 1)),
                         'command_timeout')
        self.assertEqual(l2tp_macos.safe_failure(l2tp_macos.TunnelError('command_exit_42')),
                         'command_exit_42')
        self.assertEqual(l2tp_macos.safe_failure(l2tp_macos.TunnelError('anything private')),
                         'stage_validation_failed')
        self.assertEqual(l2tp_macos.safe_failure(OSError(13, 'denied')), 'os_error_13')
        self.assertEqual(l2tp_macos.safe_failure(ValueError('x')), 'unexpected_error')

    def test_attempt_count_guard(self):
        with self.assertRaises(l2tp_macos.TunnelError):
            l2tp_macos.connect_bounded({}, attempts=2)


class StatusSummaryTest(unittest.TestCase):
    def test_classes_are_fixed(self):
        self.assertEqual(l2tp_macos.summarize_status('Connected')['classes'], ['connected'])
        self.assertIn('disconnected', l2tp_macos.summarize_status('Disconnected')['classes'])
        self.assertIn('authentication_failed',
                      l2tp_macos.summarize_status('Disconnected (Authentication failure)')['classes'])


if __name__ == '__main__':
    unittest.main()
