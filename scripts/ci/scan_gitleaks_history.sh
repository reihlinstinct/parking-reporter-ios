#!/usr/bin/env bash
set -euo pipefail
scanner=${GITLEAKS_BIN:?verified GITLEAKS_BIN required}
test "$("$scanner" version)" = 8.30.1
test "$(git rev-parse --is-shallow-repository)" = false
# No repository-specific allowance file: start with the scanner default rules.
exec "$scanner" git . --log-opts='--all --full-history' --redact --no-banner --exit-code=2
