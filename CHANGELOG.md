# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [0.1.0] - Unreleased

### Added
- `JobFreshness::Guard` with the `watch_changes *attributes, record_arg:` DSL (positional index or keyword name).
- Snapshot capture at serialization time, which also covers `perform_all_later` and enqueue-after-commit.
- Keyed HMAC-SHA256 fingerprints over a type-tagged, length-prefixed canonical encoding.
- Versioned, sealed (HMAC) payload metadata under the `"job_freshness"` key.
- Monitor and enforce modes, global enable/disable, `on_stale` (`:skip`/`:raise`), `on_missing_snapshot`.
- Secret rotation via `previous_secrets`; Rails-derived default secret from `secret_key_base`.
- Deleted-record handling (enforce: discard; monitor: ActiveJob default).
- Distinct handling of legacy (no metadata), invalid/corrupted metadata and infrastructure errors.
- `decision.job_freshness` / `snapshot.job_freshness` notifications and structured JSON log lines.
- Watched columns are read from the database (one uncached SELECT) at enqueue and at perform;
  stale in-memory instances and cached reads never stand in for persisted state.
- The freshness check is the first perform callback; skipped jobs run no inherited or own
  `before`/`around`/`after_perform` callbacks.
- Notification subscriber failures are isolated and logged.
- `JobFreshness.derive_secret` and `config.previous_secret_key_bases` for `secret_key_base` rotation.
- Watch-list drift policy (`invalid: watch_list_changed` when newly watched attributes have no baseline).
- Atomic `JobFreshness.configure` and validating setters; the Railtie's default secret
  (`JobFreshness.default_secret_provider`) survives `reset_configuration!`.
