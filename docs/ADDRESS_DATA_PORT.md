# iOS address data port (issue #86)

Port of the Android verified regional address stack to iOS. Tests use synthetic data.
The address editor now feeds the owner-controlled native Send review; this document
does not authorize live filing, copying production credentials or assistant execution.

## Source baseline (Android parking-reporter-app, commit 2bb9aa9)

| Android | iOS | Notes |
| --- | --- | --- |
| `municipal/Itm.kt` | `Sources/Itm.swift` | WGS84 -> EPSG:2039 (ITM), same pyproj-parity Helmert stage and truncation. Golden pins identical to Android ItmTest. |
| `municipal/AddressPolygons.kt` | `Sources/AddressPolygons.swift` | Boundary-inclusive point-in-polygon with holes and multipolygons; invalid input refused. |
| `municipal/StreetDirectory.kt` | `Sources/StreetDirectory.swift` | Version-1 lookup rows, normalized Hebrew matching (NFKC + final letters), tail-name rule (#483), 200 m / 100 m / 150 m / 35 m / 8 m guards, crossing estimation with multi-meeting refusal. |
| `municipal/AddressShardIndex.kt` | `Sources/AddressShardIndex.swift` | Pinned shard index; all aliases present so partial downloads cannot hide ambiguity; bbox candidates with the 0.003-degree halo; null-bbox outside-coverage shard competes with near-edge points. |
| `municipal/AddressFileCache.kt` | `Sources/AddressFileCache.swift` | Bounded (4 MB), SHA-256-verified, atomic-replacement cache; corrupt or partial files never count as offline hits. |
| `municipal/OnlineStreetDirectory.kt` | `Sources/AddressRepository.swift` | Index + on-demand region shards, whole-file import as the optional advanced path, refresh/clear. The fetcher is injected; the live fetcher GETs only `https://raw.githubusercontent.com/reihlinstinct/parking-reporter-app/main/tools/address-lookup/data/v1/<region-id>.json`, follows no redirects, bounds the body. |
| `assets/address-index.json` | `Resources/address-index.json` | Byte-identical copy; verified against the same pin `3d56c938...f5dd8` at load. |

## Privacy contract (unchanged from Android)

The network only ever receives a static region identifier. Exact GPS, reporter details and
address query text never leave the device for geocoding, and no platform geocoding service
replaces this pipeline. Cache files are excluded from device backups.

## Divergences

- The iOS app does not bundle `addresses.json`; the whole-file path is the explicit advanced
  import, pinned to the same production SHA-256 `5eaa83a9...046d4` by default.
- Synchronous repository API like Android's; callers dispatch off the main thread.
- URLSession has no connect-timeout knob; request (15 s) and resource (30 s) timeouts stand in
  for the Android client's 10/15/30 s connect/read/call timeouts.

## Verification

- `Tests/ItmTests.swift`: identical pyproj golden pins as Android ItmTest.
- `Tests/StreetDirectoryTests.swift`: the Android StreetDirectoryTest fixtures and expectations,
  including tail-name, Hebrew-letter house numbers, crossing and GPS rules, plus bounded local suggestions.
- `Tests/AddressShardIndexTests.swift`, `Tests/AddressPolygonsTests.swift`: the Android fixtures.
- `Tests/AddressFileCacheTests.swift`: the Android scenarios with synthetic datasets/pins
  (interrupted read, oversize bound, snapshot-after-open, tamper refusal).
- `Tests/AddressRepositoryTests.swift`: mock fetcher; only required regions are fetched, index-only
  suggestions never fetch, tampered shards are refused, the bundled index matches the production pin.
- No real incident coordinates in any test: all fixtures are synthetic.

## Provenance and attribution

Address data provenance follows the Android pipeline documentation (`docs/address-lookup.md` in
parking-reporter-app): CBS 2022 statistical-area polygons and municipal/national address sources.
The in-app notices screen is issue #91. The composed address editor has user-facing strings and is part of native Send review; address data itself does not enable a send or prove live acceptance.
