# iOS simulator-in-CI submission route (design)

Owner decision 2026-12-02: build the iOS counterpart of the Android
emulator-in-CI filing route — an Instinct-dispatched GitHub Actions workflow
on this repo that files a parking report through the app running in the iOS
simulator, reaching the municipal API through the owner's home L2TP/IPsec
VPN. Standing constraints: free-only (the repo is public, so GitHub-hosted
runners including macOS are free; the macOS minute multiplier applies only
to private repos), submissions only from a dispatch on a green branch,
normal CI plus independent review on every code change, and no live
submission until this design is reviewed.

## Why a VPN is needed, and why it covers the simulator

The municipal API answers GitHub-hosted runner egress with 403 (proven on
the Android pipeline); the same requests succeed through the owner's home
connection. The iOS simulator shares the macOS host network stack, so a
host-level tunnel covers simulator traffic with no extra wiring — exactly
like the Android emulator using its host's VPN.

## Phase 1 (this change): tunnel bring-up proof

- `tools/l2tp_macos.py` ports the Android pipeline's `trial/l2tp.py`
  invariants to the native macOS L2TP/IPsec client:
  - Full-tunnel IPv4 profile (the service sets `OverridePrimary`), with the
    VPN transport pinned outside the tunnel so the route cannot loop.
  - Kill switch: every TCP/443 effect must leave via the PPP interface;
    IPv6 TCP/443 is rejected (pf anchor, replacing the Linux iptables
    profile).
  - LAN isolation: all private ranges are rejected on the PPP interface —
    a CI tunnel is an internet exit, never a path to home/LAN hosts.
  - MSS clamp via pf `scrub max-mss 1310` (the Android pipeline blackholed
    the multi-MB filing upload without clamping, run 42762339581).
  - Municipal route verification by DNS plus routing-table reads only; the
    script never sends a municipal HTTP, login or report request.
  - Fixed-class diagnostics only; credentials live only in the System keychain (the plist holds item names
    only) and are deleted with the service; the policy anchor sits under
    `com.apple/` so the stock pf.conf reaches it, and is verified active
    before readiness; the `pfctl -E` token is stored and released with
    `-X`; the recovery uuid is persisted before any host mutation and
    teardown failures fail the job; bounded bring-up
    retries (1 or 3, 60 s/300 s backoff); `down` is always safe and removes
    only what it created.
- `.github/workflows/ios-vpn-proof.yml`: manual dispatch only, main branch
  only, owner actor only, explicit `VPN_ROUTE_PROOF` confirmation input.
  It runs `up-bounded`, re-verifies municipal routing, and always tears
  down. It sends no municipal request and is not a login or submission
  proof.
- `tools/test_l2tp_macos.py` covers the pure validation, anchor rendering
  and failure-classification paths (wired into the ios.yml unit-test step).

## Phase 2 (after #150 and #121 merge): the submission workflow

Blocked today, by design:

- The review-screen Send wiring is #150 (draft): municipal route resolution
  from the on-device encrypted owner profile, one bounded attempt, durable
  journal, authenticated receipt and real history. Its native exact-head
  qualification and independent review are pending; there is no review
  waiver.
- Its flow dependencies (#121 offline notices, #111 address editor, #118
  category seam) are open; the city-authoritative category source is #163
  (draft) with #164 merged.

Once those land, a second dispatch-only workflow will: probe direct
municipal login, bring the tunnel up only on a proven egress block, boot
the simulator, install the app, seed the owner profile at run time from
repository secrets (never from source), drive one bounded Send through the
DEBUG-qualified path, collect the receipt and journal as encrypted
artifacts, and always tear the tunnel down and shred staging. Reporter
personal details join the secret set only at that phase, mirroring the
Android route's handling.

## Secrets

| Name | Meaning | Source |
| --- | --- | --- |
| VPN_L2TP_SERVER | Home L2TP server hostname/IPv4 | owner, via vault link |
| VPN_L2TP_PSK | IPsec pre-shared key | owner, via vault link |
| VPN_L2TP_USERNAME | L2TP account username | owner, via vault link |
| VPN_L2TP_PASSWORD | L2TP account password | owner, via vault link |
| J106_SUBSCRIPTION_KEY | Municipal API subscription key | owner vault (written 2026-12-02) |
| J106_APP_USERNAME | Municipal API app login username | owner vault (written 2026-12-02) |
| J106_APP_PASSWORD | Municipal API app login password | owner vault (written 2026-12-02) |

Phase 1 reads only the four VPN values. J106_* are staged for phase 2's
login probe under the owner's 2026-11-08 decision that municipal keys may
live in CI secrets; reporter personal details never do.
