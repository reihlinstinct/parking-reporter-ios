"""Unit tests for the pure parts of tools/l2tp_macos.py: settings
validation, anchor rendering and failure classification. No network, no
sudo, no plist writes."""
from __future__ import annotations

from unittest.mock import patch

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
    def test_readiness_records_known_transitions_without_raw_details(self):
        with patch.dict(l2tp_macos.READINESS, clear=True):
            l2tp_macos.record_readiness(1, 'Connecting: private host and profile')
            l2tp_macos.record_readiness(2, 'Disconnected (Authentication failure)')
            l2tp_macos.record_readiness(3, '')
            self.assertEqual(l2tp_macos.READINESS, {
                'checks': 3, 'last_classes': ['authentication_hint', 'disconnected'],
                'observed_classes': ['authentication_hint', 'connecting', 'disconnected'],
            })

    def test_connect_wait_failures_have_distinct_safe_labels(self):
        for message, label in [
            ('VPN client disconnected during bring-up', 'client_disconnected_during_bringup'),
            ('VPN PPP did not become ready', 'ppp_not_ready'),
        ]:
            with self.subTest(label=label):
                self.assertEqual(l2tp_macos.safe_failure(l2tp_macos.TunnelError(message)), label)

    def test_authentication_text_is_only_a_hint(self):
        for message in [
            'Connecting (Authentication method: Shared Secret)',
            'Disconnected (Authentication failure)',
        ]:
            with self.subTest(message=message):
                classes = l2tp_macos.summarize_status(message)['classes']
                self.assertIn('authentication_hint', classes)
                self.assertNotIn('authentication_failed', classes)
        self.assertNotIn('authentication_hint',
                         l2tp_macos.summarize_status('Disconnected')['classes'])

    def test_classes_are_fixed(self):
        self.assertEqual(l2tp_macos.summarize_status('Connected')['classes'], ['connected'])
        self.assertIn('disconnected', l2tp_macos.summarize_status('Disconnected')['classes'])
        self.assertIn('authentication_hint',
                      l2tp_macos.summarize_status('Disconnected (Authentication failure)')['classes'])


class ConnectReadinessTest(unittest.TestCase):
    def setUp(self):
        for field in ('READINESS', 'DIAGNOSTICS'):
            ctx = patch.dict(getattr(l2tp_macos, field), clear=True)
            ctx.start()
            self.addCleanup(ctx.stop)
        ctx = patch.object(l2tp_macos.time, 'sleep')
        self.sleep = ctx.start()
        self.addCleanup(ctx.stop)
        ctx = patch.object(l2tp_macos, 'nc_status')
        self.status = ctx.start()
        self.addCleanup(ctx.stop)
        ctx = patch.object(l2tp_macos, 'ppp_interfaces')
        self.interfaces = ctx.start()
        self.addCleanup(ctx.stop)
        ctx = patch.object(l2tp_macos, 'interface_has_inet')
        self.has_inet = ctx.start()
        self.addCleanup(ctx.stop)

    def test_idle_first_four_samples_can_precede_valid_connection(self):
        self.status.side_effect = ['Disconnected'] * 4 + ['Connecting', 'Connected']
        self.interfaces.return_value = {'ppp0', 'ppp1'}
        self.has_inet.return_value = True
        self.assertEqual(l2tp_macos.wait_for_connected_ppp({'ppp0'}), 'ppp1')
        self.has_inet.assert_called_once_with('ppp1')
        self.assertEqual(l2tp_macos.READINESS['checks'], 6)

    def test_negotiation_that_disconnects_holds_immediately(self):
        self.status.side_effect = ['Connecting', 'Disconnected\nAuthentication failure']
        with self.assertRaisesRegex(l2tp_macos.TunnelError, 'disconnected during bring-up'):
            l2tp_macos.wait_for_connected_ppp(set())
        self.assertEqual(l2tp_macos.DIAGNOSTICS['sample'], 'last_readiness_poll')
        self.interfaces.assert_not_called()

    def test_synthetic_parenthesized_connected_uses_first_new_numbered_ppp(self):
        self.status.side_effect = ['Disconnected (Idle)'] * 4 + ['Connected (Ready)'] * 27
        self.interfaces.return_value = {'ppp0', 'ppp1', 'ppp2'}
        self.has_inet.return_value = True
        self.assertEqual(l2tp_macos.wait_for_connected_ppp({'ppp0'}), 'ppp1')
        self.has_inet.assert_called_once_with('ppp1')
        self.assertEqual(self.status.call_count, 5)

    def test_synthetic_parenthesized_progress_then_disconnect_fails_closed(self):
        self.status.side_effect = (['Connecting (Negotiating)',
                                    'Disconnected (Authentication failure)'] + [''] * 29)
        with self.assertRaisesRegex(l2tp_macos.TunnelError, 'disconnected during bring-up'):
            l2tp_macos.wait_for_connected_ppp(set())
        self.assertEqual(self.status.call_count, 2)
        self.assertEqual(l2tp_macos.DIAGNOSTICS, {
            'classes': ['authentication_hint', 'disconnected'],
            'sample': 'last_readiness_poll',
        })
        self.interfaces.assert_not_called()

    def test_synthetic_unknown_or_contradictory_connected_does_not_probe_ppp(self):
        for line in ('Connectedness (Ready)', 'Connected (Ready) trailing text',
                     'Connected (peer disconnected)'):
            with self.subTest(line=line):
                self.status.return_value = line
                with self.assertRaisesRegex(l2tp_macos.TunnelError, 'PPP did not become ready'):
                    l2tp_macos.wait_for_connected_ppp(set())
                self.interfaces.assert_not_called()

    def test_idle_timeout_never_accepts_connection_in_diagnostic_read(self):
        self.status.side_effect = ['Disconnected'] * 30 + ['Connected']
        with self.assertRaisesRegex(l2tp_macos.TunnelError, 'PPP did not become ready'):
            l2tp_macos.wait_for_connected_ppp(set())
        self.assertEqual(l2tp_macos.READINESS['checks'], 30)
        self.assertEqual(l2tp_macos.DIAGNOSTICS['sample'], 'post_timeout_read')
        self.interfaces.assert_not_called()
        self.assertEqual(self.sleep.call_count, 29)

    def test_second_new_interface_cannot_override_first_candidate(self):
        self.status.return_value = 'Connected'
        self.interfaces.return_value = {'ppp0', 'ppp1', 'ppp2'}
        self.has_inet.side_effect = lambda iface: iface == 'ppp2'
        with self.assertRaisesRegex(l2tp_macos.TunnelError, 'PPP did not become ready'):
            l2tp_macos.wait_for_connected_ppp({'ppp0'})
        self.assertEqual(self.has_inet.call_count, 30)
        self.assertEqual({call.args for call in self.has_inet.call_args_list}, {('ppp1',)})

    def test_connected_with_only_old_or_unnumbered_interfaces_is_not_ready(self):
        self.status.return_value = 'Connected'
        self.interfaces.return_value = {'ppp0', 'ppp1'}
        self.has_inet.return_value = False
        with self.assertRaisesRegex(l2tp_macos.TunnelError, 'PPP did not become ready'):
            l2tp_macos.wait_for_connected_ppp({'ppp0'})
        self.assertEqual(self.has_inet.call_count, 30)
        self.assertEqual({call.args for call in self.has_inet.call_args_list}, {('ppp1',)})


class PfAndSecretsTest(unittest.TestCase):
    def test_token_parsed_from_pfctl_output(self):
        out = 'pf enabled\nToken : 15999999\n'
        self.assertEqual(l2tp_macos.parse_pf_token(out), '15999999')
        with self.assertRaises(l2tp_macos.TunnelError):
            l2tp_macos.parse_pf_token('pf enabled')

    def test_anchor_is_under_the_stock_com_apple_wildcard(self):
        self.assertTrue(l2tp_macos.ANCHOR_NAME.startswith('com.apple/'))

    def test_l2tp_service_uses_native_ppp_interface_type(self):
        prefs = {'CurrentSet': '/Sets/A', 'Sets': {'/Sets/A': {}}}
        l2tp_macos.add_service(prefs, 'UUID-1', '203.0.113.9', 'user1')
        service = prefs['NetworkServices']['UUID-1']
        self.assertEqual(service['Interface'], {'Type': 'PPP', 'SubType': 'L2TP'})
        self.assertEqual(service['PPP']['CommRemoteAddress'], '203.0.113.9')
        self.assertEqual(service['IPSec']['AuthenticationMethod'], 'SharedSecret')

    def test_plist_service_holds_no_secret_values(self):
        prefs = {'CurrentSet': '/Sets/A', 'Sets': {'/Sets/A': {}}}
        l2tp_macos.add_service(prefs, 'UUID-1', '203.0.113.9', 'user1')
        service = prefs['NetworkServices']['UUID-1']
        self.assertEqual(service['IPSec']['SharedSecret'], 'UUID-1.SS')
        self.assertEqual(service['PPP']['AuthPassword'], 'UUID-1')
        self.assertEqual(l2tp_macos.keychain_services('UUID-1'), ('UUID-1.SS', 'UUID-1'))

    def test_down_without_root_is_a_noop_and_reports_clean(self):
        old = l2tp_macos.ROOT
        l2tp_macos.ROOT = l2tp_macos.Path('/nonexistent/parking-l2tp-test')
        try:
            self.assertEqual(l2tp_macos.down(), [])
        finally:
            l2tp_macos.ROOT = old


class FailurePathTest(unittest.TestCase):
    def test_secrets_never_in_argv(self):
        calls = []

        def fake(args, **kw):
            calls.append((args, kw.get('input')))
            return subprocess.CompletedProcess(args, 0)
        orig = subprocess.run
        subprocess.run = fake
        try:
            l2tp_macos.store_secrets('U1', 'user1', 'psk"x\\y', 'pw1')
        finally:
            subprocess.run = orig
        self.assertEqual(len(calls), 2)
        for args, stdin in calls:
            self.assertEqual(args, ['security', '-i'])
            self.assertNotIn('pw1', ' '.join(args))
        self.assertIn('pw1', calls[1][1])
        self.assertIn('psk\\"x\\\\y', calls[0][1])

    def test_newline_credential_refused(self):
        with self.assertRaises(l2tp_macos.TunnelError):
            l2tp_macos._sq('a\nb')

    def test_pf_token_released_when_state_write_fails(self):
        calls = []
        orig = (l2tp_macos.run, l2tp_macos.run_combined, subprocess.run, l2tp_macos.ANCHOR_FILE,
                l2tp_macos.anchor_rules, l2tp_macos.ROOT)

        class Boom:
            def read_text(self):
                raise OSError('x')
            def __truediv__(self, o):
                return self
        l2tp_macos.run = lambda *a, **k: ''
        l2tp_macos.run_combined = lambda *a: 'Token : 4242'
        l2tp_macos.anchor_rules = lambda i: ''
        l2tp_macos.ANCHOR_FILE = type('F', (), {'write_text': lambda s, t: None})()
        orig_chmod = l2tp_macos.os.chmod
        l2tp_macos.os.chmod = lambda *a: None
        l2tp_macos.ROOT = Boom()
        subprocess.run = lambda args, **k: calls.append(list(args)) or subprocess.CompletedProcess(args, 0)
        try:
            with self.assertRaises(l2tp_macos.TunnelError):
                l2tp_macos.install_anchor('ppp0')
        finally:
            (l2tp_macos.run, l2tp_macos.run_combined, subprocess.run, l2tp_macos.ANCHOR_FILE,
             l2tp_macos.anchor_rules, l2tp_macos.ROOT) = orig
            l2tp_macos.os.chmod = orig_chmod
        self.assertIn(['pfctl', '-X', '4242'], calls)

    def test_stop_failure_with_active_tunnel_is_reported(self):
        orig = (subprocess.run, l2tp_macos.tunnel_active)
        subprocess.run = lambda args, **k: subprocess.CompletedProcess(args, 1)
        l2tp_macos.tunnel_active = lambda: True
        try:
            with self.assertRaises(l2tp_macos.TunnelError):
                l2tp_macos.stop_tunnel()
        finally:
            subprocess.run, l2tp_macos.tunnel_active = orig

    def test_stop_nonzero_but_disconnected_is_clean(self):
        orig = (subprocess.run, l2tp_macos.tunnel_active)
        subprocess.run = lambda args, **k: subprocess.CompletedProcess(args, 1)
        l2tp_macos.tunnel_active = lambda: False
        try:
            l2tp_macos.stop_tunnel()
        finally:
            subprocess.run, l2tp_macos.tunnel_active = orig

    def test_route_removal_failure_is_reported_but_absent_route_is_fine(self):
        orig = subprocess.run
        try:
            subprocess.run = lambda a, **k: subprocess.CompletedProcess(a, 1, stdout='route: writing to routing socket: not in table')
            l2tp_macos.remove_pinned_route('203.0.113.9')
            subprocess.run = lambda a, **k: subprocess.CompletedProcess(a, 1, stdout='permission denied')
            with self.assertRaises(l2tp_macos.TunnelError):
                l2tp_macos.remove_pinned_route('203.0.113.9')
        finally:
            subprocess.run = orig


class TeardownOrderTest(unittest.TestCase):
    def test_failed_stop_keeps_pf_and_secrets(self):
        import tempfile
        root = l2tp_macos.Path(tempfile.mkdtemp())
        (root / 'state.json').write_text('{"uuid":"U1","pf_token":"7"}')
        saved = (l2tp_macos.ROOT, l2tp_macos.stop_tunnel, l2tp_macos.run, l2tp_macos.delete_secrets)
        ran = []
        l2tp_macos.ROOT = root

        def boom():
            raise l2tp_macos.TunnelError('tunnel still active')
        l2tp_macos.stop_tunnel = boom
        l2tp_macos.run = lambda *a, **k: ran.append(a) or ''
        l2tp_macos.delete_secrets = lambda u: ran.append(('del',))
        try:
            self.assertEqual(l2tp_macos.down(), ['nc_stop'])
        finally:
            l2tp_macos.ROOT, l2tp_macos.stop_tunnel, l2tp_macos.run, l2tp_macos.delete_secrets = saved
        self.assertEqual(ran, [])
        self.assertTrue((root / 'state.json').exists())

    def test_unreadable_status_counts_as_active(self):
        orig = (subprocess.run, l2tp_macos.service_listed)

        def fail(*a, **k):
            raise OSError('x')
        subprocess.run = fail
        try:
            self.assertTrue(l2tp_macos.tunnel_active())
        finally:
            subprocess.run, l2tp_macos.service_listed = orig
        subprocess.run = lambda a, **k: subprocess.CompletedProcess(a, 1, stdout='')
        l2tp_macos.service_listed = lambda n: True
        try:
            self.assertTrue(l2tp_macos.tunnel_active())
        finally:
            subprocess.run, l2tp_macos.service_listed = orig

    def test_failed_pf_release_is_reported_not_swallowed(self):
        import tempfile
        root = l2tp_macos.Path(tempfile.mkdtemp())
        orig = (l2tp_macos.run, l2tp_macos.run_combined, subprocess.run, l2tp_macos.ANCHOR_FILE,
                l2tp_macos.anchor_rules, l2tp_macos.ROOT)
        l2tp_macos.run = lambda *a, **k: ''
        l2tp_macos.run_combined = lambda *a: 'Token : 99'
        l2tp_macos.anchor_rules = lambda i: ''
        l2tp_macos.ANCHOR_FILE = type('F', (), {'write_text': lambda s, t: None})()
        oc = l2tp_macos.os.chmod
        l2tp_macos.os.chmod = lambda *a: None
        l2tp_macos.ROOT = root  # no state.json -> read fails
        subprocess.run = lambda a, **k: subprocess.CompletedProcess(a, 1)
        try:
            with self.assertRaises(l2tp_macos.TunnelError) as ctx:
                l2tp_macos.install_anchor('ppp0')
        finally:
            (l2tp_macos.run, l2tp_macos.run_combined, subprocess.run, l2tp_macos.ANCHOR_FILE,
             l2tp_macos.anchor_rules, l2tp_macos.ROOT) = orig
            l2tp_macos.os.chmod = oc
        self.assertEqual(str(ctx.exception), 'pf token release failed')
        self.assertEqual((root / 'pf-token.orphan').read_text(), '99')


class UnknownStatusTest(unittest.TestCase):
    def _run_with(self, status_rc, list_behavior):
        orig = subprocess.run

        def fake(args, **k):
            if 'status' in args:
                return subprocess.CompletedProcess(args, status_rc, stdout='')
            if list_behavior == 'raise':
                raise subprocess.TimeoutExpired(args, 60)
            if list_behavior == 'error':
                return subprocess.CompletedProcess(args, 1, stdout='')
            if list_behavior == 'absent':
                return subprocess.CompletedProcess(args, 0, stdout='* (Disconnected) other')
            return subprocess.CompletedProcess(args, 0, stdout='* (Disconnected) ' + l2tp_macos.SERVICE_NAME)
        subprocess.run = fake
        try:
            return l2tp_macos.tunnel_active()
        finally:
            subprocess.run = orig

    def test_status_fails_and_list_times_out_is_active(self):
        self.assertTrue(self._run_with(1, 'raise'))

    def test_status_fails_and_list_errors_is_active(self):
        self.assertTrue(self._run_with(1, 'error'))

    def test_status_fails_and_service_listed_is_active(self):
        self.assertTrue(self._run_with(1, 'present'))

    def test_status_fails_and_list_proves_absent_is_down(self):
        self.assertFalse(self._run_with(1, 'absent'))


class CurrentSetTest(unittest.TestCase):
    def test_real_macos_shape_path_current_set_bare_key(self):
        prefs = {'CurrentSet': '/Sets/ABC', 'Sets': {'ABC': {'Network': {}}},
                 'NetworkServices': {'ETH': {}}}
        l2tp_macos.add_service(prefs, 'U1', '203.0.113.9', 'user1')
        self.assertIn('U1', prefs['Sets']['ABC']['Network']['Service'])
        l2tp_macos.remove_service(prefs, 'U1')
        self.assertNotIn('U1', prefs['Sets']['ABC']['Network']['Service'])
        self.assertNotIn('U1', prefs['NetworkServices'])

    def test_missing_current_set_creates_one_linking_existing_services(self):
        prefs = {'NetworkServices': {'ETH': {}}}
        l2tp_macos.add_service(prefs, 'U1', '203.0.113.9', 'user1')
        key = l2tp_macos.CREATED_SET_PREFIX + 'U1'
        self.assertEqual(prefs['CurrentSet'], '/Sets/' + key)
        network = prefs['Sets'][key]['Network']
        self.assertIn('ETH', network['Service'])
        self.assertEqual(network['Global']['IPv4']['ServiceOrder'][0], 'U1')
        l2tp_macos.remove_service(prefs, 'U1')
        self.assertNotIn(key, prefs['Sets'])
        self.assertNotIn('CurrentSet', prefs)

    def test_distinct_fixed_classes_without_content(self):
        err = l2tp_macos.TunnelError('invalid credential characters')
        self.assertEqual(l2tp_macos.safe_failure(err), 'invalid_credential_characters')
        self.assertEqual(l2tp_macos.safe_failure(l2tp_macos.TunnelError('anything else')),
                         'stage_validation_failed')


if __name__ == '__main__':
    unittest.main()
