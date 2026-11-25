# Progress – job_freshness 0.1.0

Only results that were actually executed are listed as verified.

## Roadmap status

| Phase | Status |
|---|---|
| 1. Environment inspection | done |
| 2. Research (ActiveJob lifecycle, GlobalID, retries, transactions, bulk) | done; verified against the ActiveJob 8.1.4.1 source |
| 3. Gem structure | done |
| 4. Configuration, fingerprinting, snapshots, comparison | done |
| 5. ActiveJob integration and serialization | done |
| 6. Demo Rails app in `demo/` (scenarios A–H) | done |
| 7. Reliability and edge cases (36 scenarios, see TESTING.md) | done |
| 7b. Code-review fixes (H1, H2, M1, M3, L1, L4, L5) | done, with regression tests |
| 8. Real Sidekiq worker + Redis | **prepared, not run**: no dedicated Redis in the development environment (CI job ready) |
| 9. Docs, CI, release preparation | done locally; CI **not run yet** |

## Verified environment

Windows (x64-mingw-ucrt), Ruby 3.4.13, RubyGems 3.6.9, Bundler 2.6.9, ActiveJob /
ActiveRecord / Railties 8.1.4.1, GlobalID 1.4.0, Sidekiq 8.0.10, sqlite3 2.10.2.
`job_freshness` is not yet registered on RubyGems (API returned 404 on 2026-11-26).

## Verified results (latest run, 2026-11-26)

| Check | Result |
|---|---|
| `bundle exec rspec` | **161 examples, 0 failures** (real-Redis group skipped: no `REDIS_URL`) |
| Regression + Railtie specs | 32 examples. **24 failed before the fixes**; all pass after |
| Railtie spec (real Rails 8.1 app booted in a subprocess) | 4/4 pass |
| Mutation checks | comparator forced to "no change": 20 failures. H1 reverted (in-memory values): 5 failures. H2 reverted (no prepend): 2 failures |
| `bundle exec rake demo` (Sidekiq client + wrapper, fake mode) | **8/8 scenarios passed** (A–H) |
| `rake build` | `pkg/job_freshness-0.1.0.gem`, 25,088 bytes, 17 files (lib + README/CHANGELOG/LICENSE/ARCHITECTURE); no `demo/`, `spec/`, `benchmark/` or CI files |
| Packaged gem installed into an isolated gem directory + smoke test | loaded from the isolated install; fresh executed, stale skipped: **PASS** |
| Secret / personal-data audit of the 70 publishable files | no credentials; only dummy test secrets and a throwaway CI Postgres password |

## Measured performance (SQLite in-memory on Windows; ±30% run-to-run noise)

`bundle exec ruby benchmark/overhead.rb`, after the H1 fix:

| Metric | Value |
|---|---|
| Snapshot.capture, 1 / 2 attributes (includes 1 SELECT) | ~220 / ~242 µs (before H1: ~63–89 / ~77–103 µs) |
| Comparator, 2 attributes | ~21 µs |
| Payload size | 329 B unguarded; +267 B (1 attr); +358 B (2 attrs) |
| SQL queries per job (enqueue + execute) | 1 unguarded; **3 guarded (+1 at enqueue, +1 at perform)** |
| End-to-end enqueue + execute (median) | unguarded 357 µs; guarded 980 µs; gem disabled 345 µs |
| Disabled-mode overhead | within noise |

With a networked database, each extra SELECT costs one round-trip, typically 0.2–1 ms.

## Code-review resolution summary

See the README sections "How state is read", "Callbacks", "Watch-list changes" and
"Security considerations".

| Finding | Resolution |
|---|---|
| H1 stale in-memory snapshot | Watched columns are read from the DB (uncached `pluck`) at enqueue and perform; default behaviour. |
| H2 inherited callbacks on skipped jobs | The check is prepended as the first perform callback. |
| M1 subscriber failures | Publishing is isolated; failures are logged. |
| M2 concurrency | Documented limitation (no locking added). |
| M3 Rails secret rotation | `derive_secret`, `previous_secret_key_bases`; unknown keys are refused in enforce mode. |
| L1 watch-list drift | Explicit policy; `invalid(:watch_list_changed)`. |
| L4 config corruption | Atomic `configure`; validating setters. |
| L5 reset loses Rails secret | Module-level `default_secret_provider`. |

## Not verified / pending

- Real Sidekiq worker + Redis (embedded-server specs and demo worker job are in CI, not run).
- PostgreSQL (CI job prepared, not run).
- Linux and macOS (CI matrix prepared, not run). The code has no OS-specific paths.
- Ruby 3.1–3.3 and Rails 7.1 / 7.2 / 8.0 (CI matrix prepared, not run).

## Known limitations (documented in README)

No exactly-once execution, locking or atomicity. Concurrent changes after the check are not
detected. A → B → A looks fresh. Replica lag can hide changes. Composite primary keys and
virtual attributes are unsupported. A job that changes its own watched column and then fails
will see its retry as stale. The Sidekiq server is not officially supported on native Windows.
