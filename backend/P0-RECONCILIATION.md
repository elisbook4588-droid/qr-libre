# P0 reconciliation hardening

Base: f7d10e8. Migration 018 was not installable as delivered: misplaced assignment and missing evidence.request_payload. The test also used a non-SQL repeat expression. Minimal corrections to 018 support fresh installs; 019 adds replay safety and revocation checks. For any database where 018 was applied with local modifications, compare its actual schema and migration history first; do not blindly reset or rewrite production.

Migration 019: verify active owner/admin membership of device issuer, distinguish valid revoked credentials from unknown token, check payload for same fingerprint, serialize proposals/evidence/review with workspace lock, validate review replay actor/status/note, require exact amount before assigning maximum reference confidence. Smoke test extends fingerprint and review conflict cases.

Limits: evidence is still metadata, not verified object storage; no bank settlement confirmation, no automatic payment or dispatch. Same candidate has one proposal; future workflows must support explicit reviewed reversal/reproposal. SQL and Android build not run here; only source inspection and commit verification. Execute full local database reset only on disposable test DB and regression suite before merge.
