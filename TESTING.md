# Testing

## Layout

| Path | What it covers |
|---|---|
| `spec/job_freshness/configuration_spec.rb` | defaults, validation, secrets, keyring, redaction |
| `spec/job_freshness/fingerprint_spec.rb` | canonical encoding (collisions, types, time zones, encodings), HMAC, key ids |
| `spec/job_freshness/snapshot_serialization_spec.rb` | capture, seal, JSON round-trip, corrupted/unsupported metadata |
| `spec/job_freshness/components_spec.rb` | RecordResolver, Comparator, Decision table, Instrumentation |
| `spec/job_freshness/guard_dsl_spec.rb` | DSL validation, inheritance, single callback registration |
| `spec/integration/lifecycle_spec.rb` | full ActiveJob lifecycle through a JSON round-trip adapter (all scenarios below) |
| `spec/integration/sidekiq_spec.rb` | Sidekiq client + `Sidekiq::ActiveJob::Wrapper` (fake mode); with `REDIS_URL`, an **embedded Sidekiq server** (fetcher, scheduled poller, processor) consumes jobs from Redis |
| `spec/regression/review_fixes_spec.rb` | code-review regressions: DB-state snapshots (stale instances, query cache, deleted rows, DB failures, query count), callback ordering, subscriber failures, `secret_key_base` rotation, watch-list drift, atomic configuration, reset keeping the default secret |
| `spec/railtie/railtie_spec.rb` | boots a real Rails app **in a separate process**: Railtie secret derivation, survival across reset, rotation, explicit override |
| `benchmark/overhead.rb` | overhead measurement |
| `benchmark/installed_smoke.rb` | smoke test for an installed (packaged) gem |

The integration specs never call callbacks or comparators directly. Jobs are enqueued
with `perform_later`, stored as JSON text, and executed with `ActiveJob::Base.execute`.

## Scenario coverage (lifecycle_spec unless noted)

| # | Scenario | Covered by |
|---|---|---|
| 1–4 | unchanged / changed / unwatched / multiple changed | core freshness |
| 5–6 | to nil / from nil | core freshness |
| 7–8 | deleted record, GlobalID deserialization failure | deleted records; sidekiq_spec |
| 9 | DB unavailable during deserialization | infrastructure failures |
| 10 | unrelated job exceptions | infrastructure failures |
| 11–12 | retries with outdated data; snapshot preserved | retries; sidekiq_spec |
| 13 | jobs enqueued before the gem existed (legacy) | legacy metadata |
| 14–16 | disabled / monitor / enforce | modes and configuration |
| 17–19 | invalid attributes / positions / record types | enqueue-time validation; guard_dsl_spec |
| 20 | multiple jobs on one record | core freshness |
| 21 | snapshot serialization failure | enqueue-time validation (unsupported value, missing secret) |
| 22 | secret rotation | secret rotation |
| 23 | scheduled jobs | scheduled jobs |
| 24 | transactional enqueue (immediate + after commit) | transactional enqueue |
| 25 | bulk enqueue (`perform_all_later`) | serialization; sidekiq_spec |
| 26–27 | subclass inheritance / unguarded jobs | modes and configuration |
| 28 | keyword arguments | core freshness |
| 29 | changed and reverted | core freshness (documented limitation) |
| 30 | corrupted / unsupported metadata versions | legacy, corrupted and unverifiable metadata |
| 31 | unsaved / destroyed records at enqueue | enqueue-time validation |
| 32 | direct `perform_now` | direct perform_now |
| 33 | stale in-memory instance / cached read | regression spec (H1) |
| 34 | inherited callbacks on skipped jobs | regression spec (H2) |
| 35 | failing notification subscriber | regression spec (M1) |
| 36 | watch list changed after enqueue | regression spec (L1) |

## Running

```bash
bundle install            # Windows without DevKit: bundle install --prefer-local
bundle exec rspec
```

Demo application (`demo/`, separate Gemfile, path dependency on the repo root):

```bash
cd demo
bundle install
bundle exec ruby bin/scenario all        # A-H; exit code 0 only if all pass
cd ..
bundle exec rake demo                    # same, from the repository root
```

Real Sidekiq worker for the demo (dedicated, disposable Redis only):

```bash
cd demo
export JF_DEMO_REDIS_URL=redis://localhost:6379/14
bundle exec ruby bin/rails db:prepare
bundle exec sidekiq &                    # worker process
bundle exec ruby bin/scenario A B C E F G
```

Optional environments:

```bash
BUNDLE_WITH=postgres DATABASE_URL=postgres://user:pass@localhost/job_freshness_test bundle exec rspec
REDIS_URL=redis://localhost:6379/15 bundle exec rspec spec/integration/sidekiq_spec.rb  # dedicated Redis only
RAILS_VERSION=7.1 bundle update && bundle exec rspec
```

With `REDIS_URL` set, the spec suite uses a file-backed SQLite database
(`tmp/sidekiq_e2e.sqlite3`) because worker threads cannot share an in-memory database.

Results that were actually obtained are recorded in [PROGRESS.md](PROGRESS.md).
