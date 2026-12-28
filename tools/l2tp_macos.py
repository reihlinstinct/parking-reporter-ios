"""Owner-operated L2TP/IPsec PSK transport for disposable GitHub macOS runners.

No municipal API calls. Port of trial/l2tp.py from parking-reporter-app
(Ubuntu, strongSwan + xl2tpd) to the native macOS L2TP/IPsec client, keeping
the same invariants:

- Full-tunnel IPv4 profile (OverridePrimary on the native service) with the
  VPN transport pinned outside the tunnel so the route cannot loop.
- Kill switch: every TCP/443 effect must leave via the PPP interface; IPv6
  TCP/443 is rejected so no IPv6 route can bypass the IPv4-only profile.
  The GitHub runner agent's own 443 traffic also transits the tunnel, exactly
  like the Linux profile.
- LAN isolation: a CI tunnel is an internet exit, never permission to reach
  home/LAN hosts; all private ranges are rejected on the PPP interface.
- MSS clamp via pf scrub (tunnel MTU is smaller than 1500; without clamping,
  the multi-MB filing upload blackholes while small probes pass - Android run
  42762339581).
- Municipal route verification by DNS plus routing-table reads only; this
  script never sends a municipal HTTP, login or report request.
- Fixed-class diagnostics only: secrets, addresses, routes and daemon output
  never reach Actions logs.
- Bounded bring-up retries (the only retried phase); down() is always safe
  and removes only what it created.

iOS simulator coverage: the simulator shares the macOS host network stack,
so this host-level tunnel covers simulator traffic with no extra wiring.
"""
from __future__ import annotations

import ipaddress
import json
import os
import plistlib
import re
import shutil
import socket
import subprocess
import sys
import time
from collections.abc import Mapping
from pathlib import Path

STAGE = 'initializing'
DIAGNOSTICS: dict[str, object] = {}
READINESS: dict[str, object] = {}

SERVICE_NAME = 'Parking106-L2TP'
ROOT = Path('/private/var/run/parking-l2tp')
PREFERENCES = Path('/Library/Preferences/SystemConfiguration/preferences.plist')
# Stock macOS /etc/pf.conf evaluates scrub-anchor/anchor "com.apple/*", so an
# anchor under com.apple/ is reached by the active ruleset without replacing
# the system pf.conf. install_anchor() verifies that before reporting ready.
ANCHOR_NAME = 'com.apple/parking-l2tp'
ANCHOR_FILE = Path('/private/var/run/parking-l2tp/pf-anchor.rules')
SYSTEM_KEYCHAIN = '/Library/Keychains/System.keychain'
PPP_MTU = 1350

PRIVATE_NETWORKS = ('0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10',
                    '127.0.0.0/8', '169.254.0.0/16', '172.16.0.0/12',
                    '192.168.0.0/16', '224.0.0.0/4', '240.0.0.0/4')


def stage(name: str) -> None:
    global STAGE
    STAGE = name


class TunnelError(Exception):
    """Only constant, non-private diagnostics may reach Actions logs."""


def run(*args: str, check: bool = True) -> str:
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, timeout=60)
    if check and result.returncode:
        raise TunnelError('command_exit_' + str(result.returncode))
    return (result.stdout or '').strip()


def run_combined(*args: str) -> str:
    """Like run() but returns stdout+stderr; only for output we parse and never print."""
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=60)
    if result.returncode:
        raise TunnelError('command_exit_' + str(result.returncode))
    return result.stdout or ''


def parse_pf_token(text: str) -> str:
    match = re.search(r'Token\s*:\s*([0-9]+)', text)
    if not match:
        raise TunnelError('pf enable token not returned')
    return match.group(1)


def keychain_services(uuid: str) -> tuple[str, str]:
    """Keychain service names the native client resolves for this service."""
    return uuid + '.SS', uuid


def quote(value: str) -> str:
    if not value or any(ord(c) < 32 or ord(c) > 126 for c in value):
        raise TunnelError('VPN credential format unsupported')
    return value


def settings(env: Mapping[str, str]) -> tuple[str, str, str, str]:
    server = env.get('VPN_L2TP_SERVER', '')
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.-]{0,252}', server):
        raise TunnelError('VPN server must be a hostname or IPv4 address, not a URL')
    return (server, quote(env.get('VPN_L2TP_PSK', '')),
            quote(env.get('VPN_L2TP_USERNAME', '')), quote(env.get('VPN_L2TP_PASSWORD', '')))


def anchor_rules(iface: str) -> str:
    """pf anchor: kill switch, LAN isolation and MSS clamp, all PPP-bound."""
    if not re.fullmatch(r'ppp[0-9]+', iface):
        raise TunnelError('Unexpected PPP interface name')
    private = ', '.join(PRIVATE_NETWORKS)
    return f"""# {ANCHOR_NAME}: owner L2TP tunnel policy (created and removed by tools/l2tp_macos.py)
# Kill switch: TCP/443 leaves only via the tunnel; IPv6 443 is rejected.
block return out quick inet6 proto tcp from any to any port 443
block return out quick on ! {iface} inet proto tcp from any to any port 443
# LAN isolation: the tunnel is an internet exit, never a path to private ranges.
block drop out quick on {iface} inet from any to {{ {private} }}
# MSS clamp both directions; the tunnel MTU is below 1500 (Android run 42762339581).
scrub on {iface} all max-mss 1310
"""


def load_preferences() -> dict:
    with PREFERENCES.open('rb') as stream:
        return plistlib.load(stream)


def save_preferences(prefs: dict) -> None:
    # Keep the file's existing owner and mode; credentials never go in here.
    mode = PREFERENCES.stat().st_mode & 0o777
    data = plistlib.dumps(prefs, fmt=plistlib.FMT_XML)
    PREFERENCES.write_bytes(data)
    os.chmod(PREFERENCES, mode)


CREATED_SET_PREFIX = 'PARKING-L2TP-'


def current_set_key(prefs: dict) -> str | None:
    """CurrentSet is a path like '/Sets/<ID>' while Sets is keyed by '<ID>'.
    Accept both forms; None when the current set cannot be resolved."""
    current = prefs.get('CurrentSet')
    sets = prefs.get('Sets', {})
    if not isinstance(current, str) or not current:
        return None
    for candidate in (current, current.rsplit('/', 1)[-1]):
        if candidate in sets:
            return candidate
    return None


def add_service(prefs: dict, uuid: str, server: str, user: str) -> dict:
    service = {
        'UserDefinedName': SERVICE_NAME,
        # SystemConfiguration chooses L2TP in the PPP interface branch.
        # The separate IPSec entity below supplies L2TP's transport settings.
        'Interface': {'Type': 'PPP', 'SubType': 'L2TP'},
        'IPSec': {
            'AuthenticationMethod': 'SharedSecret',
            'LocalIdentifier': '',
            'LocalIdentifierType': 'KeyID',
            'SharedSecret': keychain_services(uuid)[0],
            'SharedSecretEncryption': 'Keychain',
            'XAuthEnabled': 0,
            'XAuthName': user,
            'XAuthPasswordEncryption': 'Keychain',
            'PromptForVPNPIN': 0,
        },
        'PPP': {
            'AuthName': user,
            'AuthPassword': keychain_services(uuid)[1],
            'AuthPasswordEncryption': 'Keychain',
            'CCPEnabled': 0,
            'CommDisplayRemoteAddress': server,
            'CommRemoteAddress': server,
            'DisconnectOnFastUserSwitch': 1,
            'DisconnectOnIdle': 0,
            'DisconnectOnIdleTimer': 0,
            'DisconnectOnLogout': 0,
            'DisconnectOnSleep': 0,
            'IdleReminder': 0,
            'VerboseLogging': 0,
        },
        'DNS': {},
        'IPv4': {'ConfigMethod': 'PPP', 'OverridePrimary': 1},
        'Proxies': {
            'FTPEnable': 0, 'HTTPEnable': 0, 'HTTPSEnable': 0,
            'ProxyAutoConfigEnable': 0, 'SOCKSEnable': 0,
        },
    }
    prefs.setdefault('NetworkServices', {})[uuid] = service
    key = current_set_key(prefs)
    if key is None:
        # No usable current set: build one linking every existing service so
        # host networking keeps working. remove_service() deletes it again.
        key = CREATED_SET_PREFIX + uuid
        links = {sid: {'__LINK__': '/NetworkServices/' + sid}
                 for sid in prefs.get('NetworkServices', {}) if sid != uuid}
        prefs.setdefault('Sets', {})[key] = {
            'UserDefinedName': 'Automatic',
            'Network': {'Service': links, 'Global': {'IPv4': {'ServiceOrder': list(links)}}}}
        prefs['CurrentSet'] = '/Sets/' + key
    network = prefs['Sets'][key].setdefault('Network', {})
    network.setdefault('Service', {})[uuid] = {'__LINK__': '/NetworkServices/' + uuid}
    ipv4 = network.setdefault('Global', {}).setdefault('IPv4', {})
    order = ipv4.setdefault('ServiceOrder', [])
    order.insert(0, uuid)
    return prefs


def store_secrets(uuid: str, user: str, psk: str, password: str) -> None:
    """Credentials go to the System keychain, never into the preferences plist.
    The plist holds only the keychain item names. Values pass to `security`
    on a disposable runner (GitHub also masks them in logs)."""
    shared, ppp = keychain_services(uuid)
    for service, account, value in ((shared, '', psk), (ppp, user, password)):
        # `security -i` reads the command from stdin, so the secret never
        # appears in any process argument list.
        command = ' '.join([
            'add-generic-password', '-s', _sq(service), '-a', _sq(account),
            '-l', _sq(SERVICE_NAME), '-U',
            '-T', '/usr/sbin/pppd', '-T', '/usr/sbin/racoon', '-T', '/usr/libexec/configd',
            '-w', _sq(value), SYSTEM_KEYCHAIN]) + '\n'
        result = subprocess.run(['security', '-i'], input=command, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, text=True, timeout=60)
        if result.returncode:
            raise TunnelError('command_exit_' + str(result.returncode))


def _sq(value: str) -> str:
    """Quote one token for `security -i` (double quotes, backslash escapes)."""
    if any(ch in value for ch in '\r\n\x00'):
        raise TunnelError('invalid credential characters')
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'


def delete_secrets(uuid: str) -> None:
    for service in keychain_services(uuid):
        # exit 44 = item already absent, which is the desired end state.
        result = subprocess.run(['security', 'delete-generic-password', '-s', service,
                                 SYSTEM_KEYCHAIN], stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=60)
        if result.returncode not in (0, 44):
            raise TunnelError('command_exit_' + str(result.returncode))


def remove_service(prefs: dict, uuid: str) -> dict:
    prefs.get('NetworkServices', {}).pop(uuid, None)
    created = CREATED_SET_PREFIX + uuid
    if created in prefs.get('Sets', {}):
        prefs['Sets'].pop(created)
        if prefs.get('CurrentSet') == '/Sets/' + created:
            prefs.pop('CurrentSet', None)
    key = current_set_key(prefs)
    if key is not None:
        network = prefs['Sets'][key].get('Network', {})
        network.get('Service', {}).pop(uuid, None)
        order = network.get('Global', {}).get('IPv4', {}).get('ServiceOrder', [])
        if uuid in order:
            order.remove(uuid)
    return prefs


def service_listed(uuid: str) -> bool:
    try:
        return uuid in run('scutil', '--nc', 'list', check=False)
    except Exception:
        return False


def await_service_registration(uuid: str) -> None:
    for _ in range(5):
        if service_listed(uuid):
            return
        time.sleep(1)
    # configd may cache preferences.plist; a restart is safe on a disposable
    # runner and makes it re-read the file.
    run('killall', 'configd', check=False)
    for _ in range(15):
        if service_listed(uuid):
            return
        time.sleep(1)
    raise TunnelError('VPN service not registered with the system')


def nc_status() -> str:
    try:
        return run('scutil', '--nc', 'status', SERVICE_NAME, check=False)
    except Exception:
        return ''


def summarize_status(text: str) -> dict[str, object]:
    """Convert client status text into fixed categories only."""
    low = text.lower()
    classes = {
        'connected': ('connected' in low and 'disconnected' not in low),
        'connecting': ('connecting' in low),
        'disconnected': ('disconnected' in low),
        # A client status mention is a hint, never proof of a credential failure.
        'authentication_hint': ('authentication' in low or 'shared secret' in low),
        'peer_no_response': ('not responding' in low or 'no response' in low),
        'device_error': ('ppp' in low and 'error' in low),
    }
    return {'classes': sorted(k for k, v in classes.items() if v)}


def record_readiness(check: int, status: str) -> None:
    """Keep fixed status classes observed during this attempt, never raw text."""
    classes = summarize_status(status)['classes']
    READINESS['checks'] = check
    if classes or 'last_classes' not in READINESS:
        READINESS['last_classes'] = classes
    observed = set(READINESS.get('observed_classes', []))
    READINESS['observed_classes'] = sorted(observed.union(classes))


def readiness_state(status: str) -> str:
    """Read only a known first-line state, with an optional parenthesized detail."""
    first = status.partition('\n')[0].strip()
    match = re.fullmatch(r'(Connecting|Connected|Disconnected)(?: \(([^()]*)\))?', first)
    if match is None:
        return ''
    state, detail = match.groups()
    if state != 'Disconnected' and 'disconnected' in (detail or '').lower():
        return ''
    return state


def wait_for_connected_ppp(before: set[str]) -> str:
    """Allow initial idle within 30 counted polls, at most 29 sleeps.

    Per-command timeouts are separate from the workflow's 20-minute cap.
    A final diagnostic-only read cannot make the interface ready.
    """
    began = False
    for index in range(30):
        status = nc_status()
        record_readiness(index + 1, status)
        state = readiness_state(status)
        if state in ('Connecting', 'Connected'):
            began = True
        if state == 'Connected':
            new = sorted(ppp_interfaces() - before)
            # Preserve the previous narrow selection: do not try a later
            # candidate if the first new interface has no IPv4 address.
            if new and interface_has_inet(new[0]):
                return new[0]
        if state == 'Disconnected' and began:
            DIAGNOSTICS.update(summarize_status(status))
            DIAGNOSTICS['sample'] = 'last_readiness_poll'
            raise TunnelError('VPN client disconnected during bring-up')
        if index < 29:
            time.sleep(1)
    # Diagnostic-only read. It cannot admit a connection.
    DIAGNOSTICS.update(summarize_status(nc_status()))
    DIAGNOSTICS['sample'] = 'post_timeout_read'
    raise TunnelError('VPN PPP did not become ready')


def ppp_interfaces() -> set[str]:
    try:
        listed = run('ifconfig', '-l', check=False)
    except Exception:
        return set()
    return {name for name in listed.split() if re.fullmatch(r'ppp[0-9]+', name)}


def interface_has_inet(iface: str) -> bool:
    try:
        return 'inet ' in run('ifconfig', iface, check=False)
    except Exception:
        return False


def route_interface(address: str) -> str:
    out = run('route', '-n', 'get', address)
    match = re.search(r'^\s*interface:\s*(\S+)', out, re.MULTILINE)
    return match.group(1) if match else ''


def route_gateway(address: str) -> str:
    out = run('route', '-n', 'get', address)
    match = re.search(r'^\s*gateway:\s*(\S+)', out, re.MULTILINE)
    return match.group(1) if match else ''


def verify_municipal_routes() -> None:
    targets = socket.getaddrinfo('api.jerusalem.muni.il', 443, socket.AF_INET,
                                 socket.SOCK_STREAM)
    if not targets:
        raise TunnelError('Municipal DNS returned no IPv4')
    for target in {a[4][0] for a in targets}:
        if not ipaddress.IPv4Address(target).is_global:
            raise TunnelError('Municipal DNS did not resolve to public IPv4')
        iface = route_interface(target)
        if not re.fullmatch(r'ppp[0-9]+', iface or ''):
            raise TunnelError('Municipal route did not select VPN')


def verify_anchor_active(iface: str) -> None:
    """The anchor only counts when the active ruleset reaches it and it holds our rules."""
    active = run('pfctl', '-s', 'rules', check=False) + '\n' + run_combined('pfctl', '-s', 'Anchors')
    if 'com.apple/*' not in active and ANCHOR_NAME not in active:
        raise TunnelError('pf anchor not attached to the active ruleset')
    loaded = run('pfctl', '-a', ANCHOR_NAME, '-s', 'rules')
    if 'block return out quick' not in loaded or iface not in loaded:
        raise TunnelError('pf anchor rules not loaded')


def install_anchor(iface: str) -> str:
    """Load and verify the policy anchor; returns the pf enable token."""
    ANCHOR_FILE.write_text(anchor_rules(iface))
    os.chmod(ANCHOR_FILE, 0o600)
    run('pfctl', '-a', ANCHOR_NAME, '-f', str(ANCHOR_FILE))
    token = parse_pf_token(run_combined('pfctl', '-E'))
    try:
        state = json.loads((ROOT / 'state.json').read_text())
        state['pf_token'] = token
        write_state(state)
    except Exception:
        # The token never reached durable state; release it now, retrying
        # once. If release also fails, keep the token in an owner-only
        # orphan file so down() can retry, and fail with a distinct class.
        released = False
        for _ in range(2):
            result = subprocess.run(['pfctl', '-X', token], stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL, timeout=60)
            if result.returncode == 0:
                released = True
                break
        if released:
            raise TunnelError('pf token not persisted')
        try:
            fd = os.open(str(ROOT / 'pf-token.orphan'), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'w') as stream:
                stream.write(token)
        except Exception:
            pass
        raise TunnelError('pf token release failed')
    if 'Status: Enabled' not in run('pfctl', '-s', 'info'):
        raise TunnelError('pf not enabled')
    verify_anchor_active(iface)
    # Belt and braces for the MSS clamp: a lower interface MTU lowers the MSS
    # we advertise even if the scrub rule is not applied.
    run('ifconfig', iface, 'mtu', str(PPP_MTU))
    return token


def write_state(state: dict) -> None:
    tmp = ROOT / 'state.json.tmp'
    with tmp.open('w') as stream:
        stream.write(json.dumps(state))
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(tmp, ROOT / 'state.json')


def stop_tunnel() -> None:
    """Stop the tunnel and prove it is not connected afterwards."""
    result = subprocess.run(['scutil', '--nc', 'stop', SERVICE_NAME], stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, timeout=60)
    if result.returncode:
        # Already-absent services also exit nonzero; only a still-active tunnel is a failure.
        if tunnel_active():
            raise TunnelError('tunnel still active')
        return
    for _ in range(10):
        if not tunnel_active():
            return
        time.sleep(1)
    raise TunnelError('tunnel still active')


def tunnel_active() -> bool:
    """True unless the tunnel is positively known to be down. An unreadable
    status counts as active so teardown never assumes success."""
    try:
        result = subprocess.run(['scutil', '--nc', 'status', SERVICE_NAME], stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, text=True, timeout=60)
    except Exception:
        return True
    first = (result.stdout or '').strip().splitlines()[:1]
    if result.returncode:
        # Down only if a successful service list proves the service is gone;
        # any list error or timeout is unknown, so active.
        try:
            listing = subprocess.run(['scutil', '--nc', 'list'], stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, text=True, timeout=60)
        except Exception:
            return True
        if listing.returncode:
            return True
        return SERVICE_NAME in (listing.stdout or '')
    return not first or first[0].strip() != 'Disconnected'


def remove_pinned_route(pinned: str) -> None:
    result = subprocess.run(['route', '-n', 'delete', '-host', pinned], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, timeout=60)
    if result.returncode and 'not in table' not in (result.stdout or ''):
        raise TunnelError('route removal failed')


def down() -> list[str]:
    """Remove only what this helper created. Returns fixed failure classes;
    an empty list means the host is back to its pre-tunnel state."""
    failures: list[str] = []
    if not ROOT.exists():
        return failures  # Disabled/not-started workflow must not touch host configuration.
    state = {}
    try:
        state = json.loads((ROOT / 'state.json').read_text())
    except (OSError, ValueError):
        failures.append('state_unreadable')

    def step(name: str, action) -> None:
        try:
            action()
        except Exception:
            failures.append(name)

    step('nc_stop', stop_tunnel)
    if 'nc_stop' in failures:
        # Tunnel may still be up: keep the pf policy and secrets in place so
        # nothing leaks, and report the failure.
        return failures
    step('anchor_flush', lambda: run('pfctl', '-a', ANCHOR_NAME, '-F', 'all'))
    token = state.get('pf_token')
    orphan = ROOT / 'pf-token.orphan'
    if not token and orphan.exists():
        try:
            token = orphan.read_text().strip()
        except OSError:
            failures.append('pf_orphan_unreadable')
    if token:
        step('pf_release', lambda: run('pfctl', '-X', str(token)))
    uuid = state.get('uuid')
    if uuid:
        step('preferences_remove', lambda: save_preferences(remove_service(load_preferences(), uuid)))
        step('keychain_remove', lambda: delete_secrets(uuid))
    elif 'state_unreadable' not in failures:
        failures.append('uuid_missing')
    pinned = state.get('pinned_server')
    if pinned:
        step('route_remove', lambda: remove_pinned_route(pinned))
    if not failures:
        shutil.rmtree(ROOT, ignore_errors=True)
    return failures


def up(env: Mapping[str, str]) -> None:
    DIAGNOSTICS.clear()
    READINESS.clear()
    stage('validate_settings')
    server, psk, user, password = settings(env)
    stage('resolve_vpn_server')
    answers = socket.getaddrinfo(server, None, socket.AF_INET, socket.SOCK_DGRAM)
    address = str(ipaddress.IPv4Address(answers[0][4][0]))
    stage('create_private_directory')
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=False)
    os.umask(0o077)
    uuid = run('uuidgen')
    # Recovery identity first: teardown must find the uuid even if a later write fails.
    write_state({'uuid': uuid})
    # Record the pre-tunnel transport path so the peer route cannot loop.
    stage('read_transport_route')
    pre_gateway = route_gateway(address)
    pre_iface = route_interface(address)
    if re.fullmatch(r'ppp[0-9]+', pre_iface or ''):
        raise TunnelError('Stale PPP interface owns the VPN transport route')
    stage('write_private_config')
    store_secrets(uuid, user, psk, password)
    save_preferences(add_service(load_preferences(), uuid, address, user))
    stage('await_service_registration')
    await_service_registration(uuid)
    stage('connect_start')
    before = ppp_interfaces()
    run('scutil', '--nc', 'start', SERVICE_NAME)
    stage('connect_wait')
    iface = wait_for_connected_ppp(before)
    stage('verify_transport_pin')
    # macOS pins the peer host route itself; if it did not, pin it now and
    # refuse to continue when the transport would loop through the tunnel.
    if re.fullmatch(r'ppp[0-9]+', route_interface(address) or ''):
        if not pre_gateway:
            raise TunnelError('VPN transport route loops through the tunnel')
        run('route', '-n', 'add', '-host', address, pre_gateway)
        state = json.loads((ROOT / 'state.json').read_text())
        state['pinned_server'] = address
        write_state(state)
        if re.fullmatch(r'ppp[0-9]+', route_interface(address) or ''):
            raise TunnelError('VPN transport route loops through the tunnel')
    stage('install_policy_anchor')
    install_anchor(iface)
    stage('verify_municipal_routes_without_request')
    verify_municipal_routes()
    READINESS.update({'interface_ready': True, 'policy_anchor': True})


FIXED_CLASSES = {
    'invalid credential characters': 'invalid_credential_characters',
    'VPN credential format unsupported': 'credential_format_unsupported',
    'VPN service not registered with the system': 'service_not_registered',
    'VPN client disconnected during bring-up': 'client_disconnected_during_bringup',
    'VPN PPP did not become ready': 'ppp_not_ready',
}


def safe_failure(error: Exception) -> str:
    if isinstance(error, subprocess.TimeoutExpired):
        return 'command_timeout'
    if isinstance(error, socket.gaierror):
        return 'dns_resolution_failed'
    if isinstance(error, TunnelError):
        value = str(error)
        if re.fullmatch(r'command_exit_[0-9]+', value):
            return value
        return FIXED_CLASSES.get(value, 'stage_validation_failed')
    if isinstance(error, OSError):
        return 'os_error_' + str(error.errno or 0)
    return 'unexpected_error'


def connect_bounded(env: Mapping[str, str], attempts: int = 3) -> None:
    """Only tunnel bring-up may retry. Caller invokes municipal flow once afterwards."""
    if attempts not in (1, 3):
        raise TunnelError('Unsupported attempt count')
    delays = (60, 300)
    for attempt in range(1, attempts + 1):
        try:
            up(env)
            print(json.dumps({'status': 'vpn_connected', 'attempt': attempt,
                              'municipal_requests': 0}), flush=True)
            return
        except Exception as error:
            failed_stage = STAGE
            diagnostic = safe_failure(error)
            cleanup = down()
            print(json.dumps({'status': 'vpn_failed', 'cleanup_failures': cleanup, 'stage': failed_stage,
                              'diagnostic': diagnostic, 'attempt': attempt,
                              'readiness': dict(READINESS),
                              'negotiation': dict(DIAGNOSTICS),
                              'municipal_requests': 0}), flush=True)
            if cleanup:
                raise TunnelError('teardown incomplete; no further attempts') from None
            if attempt == attempts:
                raise TunnelError('VPN attempts exhausted; no municipal action permitted') from None
            wait = delays[attempt - 1]
            print(json.dumps({'status': 'vpn_backoff', 'seconds': wait,
                              'next_attempt': attempt + 1}), flush=True)
            time.sleep(wait)


def main() -> None:
    if os.geteuid() != 0:
        raise SystemExit('VPN helper requires the disposable macOS runner sudo context')
    if sys.argv[1:] == ['down']:
        failures = down()
        print(json.dumps({'status': 'vpn_down', 'cleanup_failures': failures}), flush=True)
        if failures:
            raise SystemExit('Teardown incomplete')
        return
    if sys.argv[1:] not in (['up'], ['up-bounded']):
        raise SystemExit('Use up, up-bounded or down')
    try:
        connect_bounded(os.environ, 3 if sys.argv[1:] == ['up-bounded'] else 1)
    except Exception:
        raise SystemExit('Private VPN setup failed; no municipal action is permitted') from None


if __name__ == '__main__':
    main()
