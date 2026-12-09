# Address lookup (iOS)

The live submit path (feature 1, slice 5) needs a confirmed street code,
street name, house number and ITM coordinates for the 106 report. This is
resolved offline from pinned open data. No municipal or paid service is
called, and no GPS, reporter data or address string leaves the device.

## What is ported

`Sources/AddressDirectory.swift` ports the explicit-address path of the
Android `StreetDirectory` (itself a port of the helper's `api106.Addresses`):
same normalization (NFKC, Hebrew final letters unified, letters and digits
only), same alias and tail-name rules, same 100 m multiple-location refusal.
Not ported: photo-GPS resolution, intersection lookup and polygon coverage.
A guessed address is never sent; any ambiguity refuses with an input error.

`Sources/AddressShardIndex.swift` ports the pinned shard index.

## Data and provenance

Data is built by the Android repository's generator
(`tools/address-lookup/`, documented in its `docs/address-lookup.md`) and is
consumed here unchanged:

- Street codes and names: the national street registry on data.gov.il
  (locality 3000), used under that site's terms of use with source citation.
- Address points: (c) OpenStreetMap contributors, ODbL 1.0
  (https://www.openstreetmap.org/copyright). The attribution must appear on
  the app's licenses screen before a release that ships this path.

## Pins (fail closed)

- The bundled index `Resources/address/address-index.json` must have sha256
  `3d56c9386db6d48d655ce72141bc224da1233f6ba90374ba7f2471f084ef5dd8`
  (`AddressShardIndex.pinnedIndexSHA256`). A different byte sequence refuses
  to load.
- Each region file is fetched by static id from
  `AddressShardIndex.regionBaseURL` and verified against the sha256 listed in
  the index before it is parsed or used. A size over 8 MiB or any mismatch
  refuses.
- A street name must match exactly one street across the whole index, so a
  partial region download cannot hide an ambiguity.
- One Android-parity supplement: for the exact pinned index bytes, street code
  823 also loads two regions whose code lists omit it.

## Updating

1. Regenerate and publish the data on the Android repository
   (`tools/address-lookup/`), recording the new index sha256.
2. Copy the new `address-index.json` into `Resources/address/`.
3. Change `pinnedIndexSHA256` in the same pull request, with the reason.
4. Review and CI must be green on the exact head before merge. An
   unreviewed index change must not ship: the pin makes it fail at load.

## Tests

Offline and synthetic: `Tests/AddressDirectoryTests.swift` and
`Tests/AddressShardIndexTests.swift`. One test checks that the bundled index
matches the pin. No test touches the network or the municipality.
