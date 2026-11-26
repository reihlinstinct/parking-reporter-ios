# Secret scan coverage

The blocking secret-scan workflow runs the MIT Gitleaks CLI at checksum-pinned version 8.30.1. It scans all fetched refs and their full history, including deleted content, with redacted output and no repository-specific allowances. Synthetic controls verify a clean repository passes and both present and deleted test secrets fail. It uses contents:read only and does not need scanner-service credentials.

This is secret-pattern coverage, not a privacy verdict on addresses, source documents or incident records. The existing privacy guard and independent Rule 5 review remain separate. OSV dependency inventory is not a secret scanner.

Local qualification on main 8df2a7b: 224 locally fetched commits scanned with no findings. Hosted full-fetch scanning remains the acceptance evidence for remote refs. This does not claim every possible secret format is detectable.
