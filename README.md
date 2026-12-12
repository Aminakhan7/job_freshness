# JobFreshness

[![Gem Version](https://img.shields.io/gem/v/job_freshness)](https://rubygems.org/gems/job_freshness)
[![CI](https://github.com/Aminakhan7/job_freshness/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Aminakhan7/job_freshness/actions)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE.txt)

**Business-state-aware background jobs for Ruby on Rails.**

JobFreshness stops ActiveJob jobs from performing outdated business actions. When a job is
enqueued, it reads the record attributes you choose **from the database** and stores protected
fingerprints of them in the job payload. Right before the job runs, it reads them from the
database again and compares. If they differ, the job is stale: it is skipped (enforce mode)
or reported (monitor mode).

> Status: v0.1.0 is available on [RubyGems](https://rubygems.org/gems/job_freshness).

## The problem

1. An order is confirmed and `OrderConfirmationJob` is enqueued.
2. The customer cancels before the job runs.
3. The job runs anyway and sends a confirmation email for a cancelled order.

ActiveJob and Sidekiq know nothing about your business state. The same thing happens with
appointment reminders after a cancellation, outreach after an opt-out, payment reminders
after payment, marketing after an unsubscribe, or shipment notices after an address change.

## Installation

```ruby
# Gemfile
gem "job_freshness"
```

Requirements: Ruby >= 3.1, ActiveJob/ActiveSupport >= 7.1 and < 9, GlobalID >= 1.0, and
ActiveRecord models with a single-column primary key. See
[Supported versions](#supported-versions-and-adapters) for what has actually been tested.

## Quick start

```ruby
class OrderConfirmationJob < ApplicationJob
  include JobFreshness::Guard

  watch_changes :status, record_arg: 0

  def perform(order)
    OrderMailer.confirmation(order).deliver_now
  end
end

OrderConfirmationJob.perform_later(order) # unchanged ActiveJob API
```

You never capture, serialize or compare anything yourself.

Multiple attributes, other argument positions and keyword arguments:

```ruby
watch_changes :status, :payment_status, record_arg: 0
watch_changes :status, record_arg: 1          # perform(label, order)
watch_changes :status, record_arg: :order     # perform(note:, order:)
```

Watched attributes must be database columns (attribute aliases are resolved). `watch_changes`
is inherited by subclasses, and a subclass can redeclare it. Including `Guard` without
calling `watch_changes` does nothing.

## Configuration

```ruby
# config/initializers/job_freshness.rb
JobFreshness.configure do |config|
  config.enabled = true                 # global switch (default: true)
  config.mode = :enforce                # :monitor (default) or :enforce
  config.on_stale = :skip               # :skip (default) or :raise (StaleJobError)
  config.on_missing_snapshot = :perform # legacy jobs in enforce mode: :perform (default), :skip, :raise
  config.log_level = :info              # level for routine events (default: :info)
  config.logger = nil                   # default: ActiveJob::Base.logger
  # Secrets: optional in Rails (derived from secret_key_base). See "Security".
  # config.secret = ENV["JOB_FRESHNESS_SECRET"]
  # config.previous_secrets = [ENV["JOB_FRESHNESS_PREVIOUS_SECRET"]].compact
  # config.previous_secret_key_bases = [ENV["PREVIOUS_SECRET_KEY_BASE"]].compact
end
```

- The default mode is **monitor**. You can adopt the gem without changing behaviour, review
  the reported stale jobs, and switch to enforce once you are confident.
- `configure` is atomic. If any value in the block is invalid, it raises
  `JobFreshness::ConfigurationError` and the previous configuration stays in effect.
  Individual setters also validate before assigning.

### Adopting with an existing queue

1. Deploy in monitor mode to producers and workers. Keep
   `on_missing_snapshot: :perform` while old payloads remain. Jobs queued before
   installation or while the guard was disabled are legacy jobs.
2. Inspect ready, scheduled, and retry queues. Include jobs you intend to replay
   from a dead-job set. Observe freshness decisions and resolve unexpected
   capture errors or unknown keys before enabling enforce.
3. Enable enforce when the monitored decisions match your expectations. Keep
   the legacy policy at `:perform` until the old backlog has drained or you
   have explicitly decided how to handle each remaining legacy job. Changing
   it to `:skip` discards those jobs in enforce mode.

## What happens when

| Situation at perform time | enforce | monitor |
|---|---|---|
| Watched columns unchanged (`fresh`) | perform | perform |
| Watched column changed (`stale`) | skip (or raise `StaleJobError`) | perform, WARN |
| Watched record deleted (`record_missing`) | discard, WARN | ActiveJob default (`DeserializationError`) |
| Job has no snapshot (`legacy`) | `on_missing_snapshot` | perform |
| Metadata corrupted / unknown key / tampered / watch list grew (`invalid`) | raise `ValidationError` | perform, ERROR |
| Unexpected error during the check (`error`) | re-raise the original error | perform, ERROR |
| DB unavailable while loading or checking the record | re-raise (never treated as stale) | re-raise while loading; perform if the check itself fails |
| Direct `perform_now` (`not_enqueued`) | perform | perform |
| Gem disabled | plain ActiveJob | plain ActiveJob |

- Changes to **unwatched** attributes never make a job stale.
- When enforce mode raises, the job fails normally. Your `retry_on`/`discard_on`/`rescue_from`
  rules and the backend's retry or dead-job policy apply, so the job is neither silently
  executed nor silently lost.

### Callbacks

The check is registered as the **first** perform callback, ahead of callbacks inherited from
`ApplicationJob` or other parents. A skipped job runs **none** of the `before_perform`,
`around_perform` or `after_perform` callbacks. Fresh jobs keep ActiveJob's normal callback
order. The one exception is a callback that a class itself adds with `prepend: true` after
including `Guard`: it runs before the check.

## How state is read (snapshot timing)

At **enqueue** (when the adapter serializes the job) and again right before **perform**,
JobFreshness issues one uncached query for the watched columns of the record's row:
`SELECT watched_columns FROM table WHERE id = ? LIMIT 1`. It bypasses default scopes. Values
are type-cast exactly like loaded attributes (enums, JSON, decimals, time zones).

- Stale in-memory instances, unsaved edits and the query cache never stand in for the
  database.
- **Cost: 2 extra SELECTs per guarded job** (1 at enqueue, 1 at perform). See
  [PROGRESS.md](https://github.com/Aminakhan7/job_freshness/blob/main/PROGRESS.md) for
  measurements.
- Inside a transaction, the enqueue-time read sees that transaction's uncommitted state.
  - With `enqueue_after_transaction_commit = true`, serialization happens after commit, so
    the snapshot reflects committed state, and a rollback enqueues nothing.
  - With immediate enqueue, a later rollback makes the job stale, which is usually what you
    want.
- If the row was deleted before enqueue, `perform_later` raises `InvalidRecordError` in
  enforce mode.

## Retries

The snapshot is taken once, the first time the job is serialized. ActiveJob retries
(`retry_on`) re-enqueue the same deserialized job, which keeps its original snapshot. A retry
is therefore compared with the state at the **original** enqueue. If the order was cancelled
between attempts, the retry is skipped.

Consequence: do not watch a column your job updates itself before it might fail.

## Deleted records

ActiveJob resolves GlobalID arguments **before** any perform callback. A deleted record raises
`ActiveJob::DeserializationError` in `perform_now`. JobFreshness treats it as
`record_missing` only when the cause is `ActiveRecord::RecordNotFound` for the **watched**
record (same model and id as in the snapshot).

- enforce: the job is discarded when its snapshot seal verifies with an accepted key.
  If verification fails, the original deserialization error propagates.
- monitor: ActiveJob's normal behaviour (the error propagates).
- Any other cause, such as connection errors or a different argument missing, is re-raised
  unchanged.

Your own `discard_on`/`retry_on ActiveJob::DeserializationError` handlers take precedence. A
row deleted after ActiveJob loaded it is detected by the perform-time query as
`record_missing`.

## Watch-list changes between enqueue and perform

If you deploy a new `watch_changes` list while jobs are queued:

- Attributes **no longer watched** are ignored.
- A confirmed change in a **still-watched** attribute is `stale`.
- Otherwise, **newly watched** attributes have no baseline. The job is `invalid` with reason
  `watch_list_changed`: it raises in enforce mode, and performs and is reported in monitor mode.
  It is never silently treated as fresh. To avoid this, drain queues or switch to monitor
  mode while deploying a watch-list expansion.

## Bulk enqueue

`ActiveJob.perform_all_later` skips enqueue callbacks but still calls `serialize`, so snapshots
are captured. This is tested with a JSON adapter and Sidekiq's `push_bulk` (fake mode).

## Security considerations

- **Metadata contents.** Freshness metadata contains only HMAC-SHA256 fingerprints, a key id,
  the record's GlobalID, a timestamp and an integrity seal. It never contains raw attribute
  values.
- **Keyed fingerprints.** Without the secret, low-entropy values such as statuses cannot be
  brute-forced. Each fingerprint is bound to the record and attribute name.
- **Logs and notifications** contain the job class, job id, queue, executions, decision,
  attribute **names** and `Model#id`. They never contain values, fingerprints, secrets or job
  arguments. `inspect` on the configuration, keys and snapshots redacts secret material.
- **Subscriber failures are isolated.** An exception in a `*.job_freshness` notification
  subscriber is logged (class names only) and does not change enqueueing or execution.
- **Secret in Rails.** Unless you set `config.secret`, the secret is derived from
  `secret_key_base` with `JobFreshness.derive_secret` (PBKDF2-SHA256, fixed salt). It is
  stable across restarts and processes, and survives `JobFreshness.reset_configuration!`.
- **Secret outside Rails.** Set `config.secret` (at least 32 bytes). Never generate a random
  secret at boot.
- **Rotation.** Deploy the new key as an accepted verification key on all
  workers and producers before any process signs with it. Use
  `previous_secrets` for explicit signing keys or `previous_secret_key_bases`
  for Rails-derived keys. Then switch the current key and keep the old key
  accepted. Retain both through the lifetime of ready, scheduled, retry, and
  replayable jobs signed with either key, and through the rollback window.
  During rollback, keep both keys accepted and restore the old current key if
  necessary. An unknown key is invalid when the job reaches the freshness
  check. Restore verification access before retrying affected jobs.
- **Scope.** JobFreshness protects only its own metadata. Your job arguments are serialized by
  ActiveJob as before.

**Supported value types:**
- `nil`, booleans
- `String` (UTF-8 or binary), `Symbol`
- `Integer`, `Float`, `BigDecimal`
- `Date`, and `Time`/`DateTime`/`TimeWithZone` (UTC, microsecond precision)
- `Array`/`Hash` of these (JSON columns)

Anything else raises `UnsupportedValueError` at enqueue in enforce mode. In monitor mode an
"unavailable" marker is stored instead, and enforce mode later refuses to trust it.

## Logging and instrumentation

```ruby
ActiveSupport::Notifications.subscribe("decision.job_freshness") do |event|
  event.payload # => { job_class:, job_id:, queue:, executions:, mode:, status:, action:,
                #      reason:, changed_attributes: ["status"], record: "Order#42", error_class: }
end
ActiveSupport::Notifications.subscribe("snapshot.job_freshness") { |event| ... }
```

Each decision is logged as one JSON line:

```
[JobFreshness] {"job_class":"OrderConfirmationJob","job_id":"...","queue":"default","executions":1,"event":"decision","mode":"enforce","status":"stale","action":"skip","reason":"attributes_changed","changed_attributes":["status"],"record":"Order#2"}
```

Routine events use `config.log_level`. `stale` and `record_missing` log at WARN; `invalid`,
`error`, snapshot failures and subscriber failures log at ERROR.

## Supported versions and adapters

| Component | Declared support | Verified so far |
|---|---|---|
| Ruby | >= 3.1 | CI covers 3.1, 3.2, 3.3, and 3.4 in the Rails combinations below |
| ActiveJob / Rails | 7.1–8.x | CI covers 7.1, 7.2, 8.0, and 8.1. Rails 8 requires Ruby >= 3.2. |
| SQLite | yes | Lifecycle suite on the Ruby/Rails CI matrix |
| PostgreSQL | yes | Full suite on PostgreSQL 16 in CI |
| Sidekiq | >= 7.3 through ActiveJob | Fake adapter specs and a real worker with Redis 7 in CI |
| OS | Linux, macOS, Windows | Rails 8.1 matrix on all three. Older Rails matrix jobs run on Linux. |

Use security-patched Rails releases. Some older ActiveSupport patches, including
8.0.5.1 and 8.0.5.2, pass an option removed in JSON 3 and can fail JSON column writes with
`unknown keyword: quirks_mode`. Upgrade Rails to a patch that supports JSON 3.
If you must stay on an affected Rails patch, use `gem "json", "< 3"` in the
application Gemfile until you can upgrade. Clean consumer installs with Rails
7.2.4 and 8.1.4.1 passed the watched-JSON smoke test with JSON 3.2.0.

The gem has no OS-specific code. It uses JSON-native payload values, so any ActiveJob adapter
that persists the full `job.serialize` hash should work; adapters that rebuild payloads
differently are not guaranteed. The Sidekiq server is not officially supported on native
Windows; use Linux or WSL for workers.

## Known limitations

JobFreshness compares **enqueue-time** state with **execution-time** state. It does not:

- guarantee exactly-once execution;
- replace idempotency keys or idempotent job design;
- replace database locking or transactions, or provide atomic state transitions;
- **prevent concurrent changes.** A change committed after the perform-time check, while your
  business action runs, is not detected. Use row locks or conditional updates where that
  matters;
- detect intermediate changes when the value returns to the original (A → B → A looks fresh);
- detect changes hidden by replication lag if the check's query is routed to a replica;
- support composite primary keys, virtual (non-column) attributes, associations, multiple
  records or custom business conditions in 0.1.0;
- understand your business rules. You choose which columns define freshness.

Treat it as a declarative last-moment guard alongside idempotency and locking, not as a
substitute for them.

## Demo application

A self-contained Rails app in
[`demo/`](https://github.com/Aminakhan7/job_freshness/tree/main/demo) has its own Gemfile and
is excluded from the gem package. It consumes the gem via a path dependency (`path: ".."`)
and runs scenarios A–H: fresh, stale, unwatched change, monitor, retry, deleted, multiple
attributes, and disabled.

## Development

```bash
bundle install
bundle exec rspec                              # full suite
bundle exec rake demo                          # demo scenarios A-H (demo/ has its own bundle)
bundle exec ruby benchmark/overhead.rb         # overhead measurement
bundle exec rake build                         # -> pkg/job_freshness-0.1.0.gem

RAILS_VERSION=7.2 bundle update && bundle exec rspec
BUNDLE_WITH=postgres DATABASE_URL=postgres://user:pass@localhost/job_freshness_test bundle exec rspec
REDIS_URL=redis://localhost:6379/15 bundle exec rspec spec/integration/sidekiq_spec.rb  # dedicated Redis only
```

On Windows without the RubyInstaller DevKit, use `bundle install --prefer-local` so that the
default gems bundled with Ruby are reused instead of compiled.

See [TESTING.md](https://github.com/Aminakhan7/job_freshness/blob/main/TESTING.md) and
[ARCHITECTURE.md](ARCHITECTURE.md).

## License

MIT. See [LICENSE.txt](LICENSE.txt).
