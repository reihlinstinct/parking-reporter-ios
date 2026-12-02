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
ANCHOR_NAME = 'parking-l2tp'
ANCHOR_FILE = Path('/etc/pf.anchors/parking-l2tp')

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
    data = plistlib.dumps(prefs, fmt=plistlib.FMT_XML)
    PREFERENCES.write_bytes(data)
    os.chmod(PREFERENCES, 0o644)


def add_service(prefs: dict, uuid: str, server: str, user: str) -> dict:
    service = {
        'UserDefinedName': SERVICE_NAME,
        'Interface': {'Type': 'IPSec', 'SubType': 'L2TP'},
        'IPSec': {
            'AuthenticationMethod': 'SharedSecret',
            'LocalIdentifier': '',
            'LocalIdentifierType': 'KeyID',
            'SharedSecretEncryption': 'Keychain',
            'XAuthEnabled': 0,
            'XAuthName': user,
            'XAuthPasswordEncryption': 'Keychain',
            'PromptForVPNPIN': 0,
        },
        'PPP': {
            'AuthName': user,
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
    current = prefs.get('CurrentSet')
    if not current or current not in prefs.get('Sets', {}):
        raise TunnelError('No current network set in preferences')
    network = prefs['Sets'][current].setdefault('Network', {})
    network.setdefault('Service', {})[uuid] = {'__LINK__': '/NetworkServices/' + uuid}
    ipv4 = network.setdefault('Global', {}).setdefault('IPv4', {})
    order = ipv4.setdefault('ServiceOrder', [])
    order.insert(0, uuid)
    return prefs


def add_service_secrets(prefs: dict, uuid: str, psk: str, password: str) -> dict:
    """Credentials live only in the root-owned preferences entry and are
    removed with the service in down(); they never touch argv or logs."""
    service = prefs['NetworkServices'][uuid]
    service['IPSec']['SharedSecret'] = psk
    service['PPP']['AuthPassword'] = password
    return prefs


def remove_service(prefs: dict, uuid: str) -> dict:
    prefs.get('NetworkServices', {}).pop(uuid, None)
    current = prefs.get('CurrentSet')
    if current and current in prefs.get('Sets', {}):
        network = prefs['Sets'][current].get('Network', {})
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
        'authentication_failed': ('authentication' in low or 'shared secret' in low),
        'peer_no_response': ('not responding' in low or 'no response' in low),
        'device_error': ('ppp' in low and 'error' in low),
    }
    return {'classes': sorted(k for k, v in classes.items() if v)}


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


def pf_enabled() -> bool:
    try:
        return 'Status: Enabled' in run('pfctl', '-s', 'info', check=False)
    except Exception:
        return False


def install_anchor(iface: str) -> bool:
    """Load the policy anchor; returns True when this call enabled pf."""
    ANCHOR_FILE.parent.mkdir(parents=True, exist_ok=True)
    ANCHOR_FILE.write_text(anchor_rules(iface))
    os.chmod(ANCHOR_FILE, 0o600)
    run('pfctl', '-a', ANCHOR_NAME, '-f', str(ANCHOR_FILE))
    was_enabled = pf_enabled()
    if not was_enabled:
        run('pfctl', '-E', check=False)
    return not was_enabled


def remove_anchor(we_enabled_pf: bool) -> None:
    try:
        run('pfctl', '-a', ANCHOR_NAME, '-F', 'all', check=False)
    except Exception:
        pass
    try:
        ANCHOR_FILE.unlink()
    except OSError:
        pass
    if we_enabled_pf:
        run('pfctl', '-d', check=False)


def down() -> None:
    if not ROOT.exists():
        return  # Disabled/not-started workflow must not touch host configuration.
    # Never print routes, peer addresses, config or daemon output.
    state = {}
    try:
        state = json.loads((ROOT / 'state.json').read_text())
    except (OSError, ValueError):
        pass
    try:
        run('scutil', '--nc', 'stop', SERVICE_NAME, check=False)
    except Exception:
        pass
    remove_anchor(bool(state.get('we_enabled_pf')))
    uuid = state.get('uuid')
    if uuid:
        try:
            prefs = load_preferences()
            save_preferences(remove_service(prefs, uuid))
        except Exception:
            pass
    pinned = state.get('pinned_server')
    if pinned:
        try:
            run('route', '-n', 'delete', '-host', pinned, check=False)
        except Exception:
            pass
    shutil.rmtree(ROOT, ignore_errors=True)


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
    # Record the pre-tunnel transport path so the peer route cannot loop.
    stage('read_transport_route')
    pre_gateway = route_gateway(address)
    pre_iface = route_interface(address)
    if re.fullmatch(r'ppp[0-9]+', pre_iface or ''):
        raise TunnelError('Stale PPP interface owns the VPN transport route')
    stage('write_private_config')
    uuid = run('uuidgen')
    prefs = add_service(load_preferences(), uuid, address, user)
    save_preferences(add_service_secrets(prefs, uuid, psk, password))
    (ROOT / 'state.json').write_text(json.dumps({'uuid': uuid}))
    stage('await_service_registration')
    await_service_registration(uuid)
    stage('connect_start')
    before = ppp_interfaces()
    run('scutil', '--nc', 'start', SERVICE_NAME)
    stage('connect_wait')
    iface = ''
    for index in range(30):
        status = nc_status()
        READINESS.update({'checks': index + 1})
        READINESS.update(summarize_status(status)['classes'] and
                         {'last_classes': summarize_status(status)['classes']} or {})
        if status.startswith('Connected'):
            new = ppp_interfaces() - before
            iface = sorted(new)[0] if new else ''
            if iface and interface_has_inet(iface):
                break
        if 'Disconnected' in status and index >= 3:
            DIAGNOSTICS.update(summarize_status(status))
            raise TunnelError('VPN client disconnected during bring-up')
        time.sleep(1)
    else:
        DIAGNOSTICS.update(summarize_status(nc_status()))
        raise TunnelError('VPN PPP did not become ready')
    stage('verify_transport_pin')
    # macOS pins the peer host route itself; if it did not, pin it now and
    # refuse to continue when the transport would loop through the tunnel.
    if re.fullmatch(r'ppp[0-9]+', route_interface(address) or ''):
        if not pre_gateway:
            raise TunnelError('VPN transport route loops through the tunnel')
        run('route', '-n', 'add', '-host', address, pre_gateway)
        state = json.loads((ROOT / 'state.json').read_text())
        state['pinned_server'] = address
        (ROOT / 'state.json').write_text(json.dumps(state))
        if re.fullmatch(r'ppp[0-9]+', route_interface(address) or ''):
            raise TunnelError('VPN transport route loops through the tunnel')
    stage('install_policy_anchor')
    we_enabled = install_anchor(iface)
    state = json.loads((ROOT / 'state.json').read_text())
    state['we_enabled_pf'] = we_enabled
    (ROOT / 'state.json').write_text(json.dumps(state))
    stage('verify_municipal_routes_without_request')
    verify_municipal_routes()
    READINESS.update({'interface_ready': True, 'policy_anchor': True})


def safe_failure(error: Exception) -> str:
    if isinstance(error, subprocess.TimeoutExpired):
        return 'command_timeout'
    if isinstance(error, socket.gaierror):
        return 'dns_resolution_failed'
    if isinstance(error, TunnelError):
        value = str(error)
        return value if re.fullmatch(r'command_exit_[0-9]+', value) else 'stage_validation_failed'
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
            down()
            print(json.dumps({'status': 'vpn_failed', 'stage': failed_stage,
                              'diagnostic': diagnostic, 'attempt': attempt,
                              'readiness': dict(READINESS),
                              'negotiation': dict(DIAGNOSTICS),
                              'municipal_requests': 0}), flush=True)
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
        down()
        return
    if sys.argv[1:] not in (['up'], ['up-bounded']):
        raise SystemExit('Use up, up-bounded or down')
    try:
        connect_bounded(os.environ, 3 if sys.argv[1:] == ['up-bounded'] else 1)
    except Exception:
        raise SystemExit('Private VPN setup failed; no municipal action is permitted') from None


if __name__ == '__main__':
    main()
