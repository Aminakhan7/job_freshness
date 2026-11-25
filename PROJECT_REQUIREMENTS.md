# Project Requirements – job_freshness 0.1.0

## Goal
Prevent ActiveJob jobs from executing outdated business actions when selected attributes
of the record they act on changed between enqueue and execution.

## Functional requirements (MVP)
1. `include JobFreshness::Guard` + `watch_changes *attrs, record_arg: Integer|Symbol`.
2. Snapshot of watched attributes at enqueue/serialization, stored in the ActiveJob payload.
3. Protected fingerprints (keyed HMAC-SHA256); no raw values in metadata or logs.
4. Versioned metadata; backward compatibility for jobs without metadata (legacy).
5. Fresh jobs execute; stale jobs skip (enforce) or execute and are reported (monitor).
6. Global enable/disable; `mode`, `on_stale`, `on_missing_snapshot`, `log_level`, secret settings.
7. Deleted watched records: discard in enforce, ActiveJob default in monitor.
8. Retries keep the original snapshot.
9. Structured logs and ActiveSupport notifications.
10. Secret rotation via `previous_secrets`.

## Reliability rules
- Infrastructure failures are never treated as stale.
- Unrelated application exceptions are never swallowed.
- In enforce mode, guarded jobs never run silently when validation fails.
- Legacy metadata (absent) is distinct from invalid metadata (corrupted, unknown key, tampered, unsupported version).
- Unsupported scenarios are rejected or documented, never assumed safe.

## Non-goals (0.1.0)
Association monitoring, multiple-record monitoring, custom conditions, direct Sidekiq
worker integration, dashboards, external observability, admin UIs, deployment, publishing.

## Non-functional
- Ruby >= 3.1; ActiveJob/ActiveSupport 7.1–8.x; GlobalID >= 1.0. No full-Rails dependency.
- OS-independent code (Windows, Linux, macOS).
- MIT license. Explicit gemspec file list.

## Development constraints
Synthetic data only. Tests never use shared or existing services: Redis and PostgreSQL
tests run only against dedicated, disposable instances (CI service containers). No
publishing without explicit release approval.
