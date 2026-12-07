#!/usr/bin/env bash
# The MIT-licensed scanner CLI needs no action-service license or API token.
set -euo pipefail
version=8.30.1
# Provenance of the pinned digest: the upstream release manifest for v8.30.1 lists this exact
# digest for gitleaks_8.30.1_linux_x64.tar.gz (checked 2026-11-26).
#   Release:  https://github.com/gitleaks/gitleaks/releases/tag/v8.30.1
#   Manifest: https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_checksums.txt
# This is checksum provenance only. It is not a claim of a cryptographic publisher signature.
sha256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
destination=${1:?destination required}
mkdir -p "$destination"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl --fail --silent --show-error --location --retry 3 \
  "https://github.com/gitleaks/gitleaks/releases/download/v${version}/gitleaks_${version}_linux_x64.tar.gz" \
  --output "$tmp/scanner.tar.gz"
printf '%s  %s\n' "$sha256" "$tmp/scanner.tar.gz" | sha256sum --check --status
# Only extract the binary after verifying the immutable reviewed digest.
tar -xzf "$tmp/scanner.tar.gz" -C "$tmp" gitleaks
install -m 0755 "$tmp/gitleaks" "$destination/gitleaks"
test "$("$destination/gitleaks" version)" = "$version"
