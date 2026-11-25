# Architecture

## Lifecycle and integration points

```
perform_later(order)
  └─ adapter.enqueue(job) ──► job.serialize            [Guard#serialize]
                                 └─ Guard.capture: RecordResolver (uncached SELECT of watched columns)
                                    → Snapshot → Serialization.dump
                                    payload["job_freshness"] = {v, gid, kid, fp, at, seal}
   ... queue (JSON) ...
ActiveJob::Base.execute(payload)
  └─ job.deserialize(payload)                          [Guard#deserialize: keep raw metadata]
  └─ job.perform_now                                   [Guard#perform_now: rescue DeserializationError]
       ├─ deserialize arguments (GlobalID → SELECT)    ← deleted record / DB down fail HERE
       └─ run_callbacks :perform
            └─ job_freshness_check (FIRST around callback, prepended)
                 Guard.evaluate: verify metadata + seal + key → uncached SELECT of watched columns
                 → Comparator → Decision → Instrumentation (subscriber errors isolated)
                 └─ inherited/own before/around/after callbacks + perform(order)
                    (only if action == :perform)
```

All hooks are public, documented ActiveJob extension points: `serialize`/`deserialize`
overrides, `set_callback(:perform, :around, prepend: true)`, and a `perform_now` override via
`super`. There are no monkey patches of ActiveJob, GlobalID or Sidekiq.

### Key decisions

| Decision | Why |
|---|---|
| Capture in `serialize`, not `before_enqueue` | Every adapter serializes. `perform_all_later` skips enqueue callbacks; `enqueue_after_transaction_commit` runs callbacks inside the transaction but serializes after commit. Verified in the ActiveJob 8.1.4.1 source. |
| Never recapture on deserialized jobs | Retries (`retry_on` → `retry_job`) re-enqueue the same deserialized instance; the original snapshot must survive. Legacy jobs stay legacy. |
| Check as the first (prepended) around callback | Arguments are already deserialized. Prepending puts the check ahead of callbacks inherited from parent classes, so a skipped job runs no business callbacks (`before`/`around`/`after`). It runs inside `perform_now`'s rescue, so `retry_on`/`discard_on`/`rescue_from` handle errors raised by the guard. |
| `perform_now` rescue for `DeserializationError` | ActiveJob locates GlobalID records before any perform callback, so a deleted record never reaches the check. Only a `RecordNotFound` for the snapshot's model/id is treated as `record_missing`; everything else is re-raised. |
| Query the database at enqueue and perform (default, not opt-in) | The in-memory instance may be stale, carry unsaved edits, or come from a cache. One uncached `pluck` of the watched columns per side (2 extra SELECTs per job) guarantees both fingerprints describe actual persisted rows. Correctness was preferred over the earlier zero-query design. |
| `pluck` with the model's attribute types | Values are type-cast exactly like loaded attributes (enum labels, JSON, decimals, time zones), so enqueue and perform values compare consistently. |
| Watch-list drift policy | Compare only attributes watched both then and now; a confirmed change is stale. Newly watched attributes have no baseline, so the job is `invalid(:watch_list_changed)`, never silently fresh. |
| Atomic `configure`, validating setters | An invalid value never replaces a valid configuration. |
| `default_secret_provider` (module level) | The Railtie-derived secret survives `reset_configuration!`. Explicit `secret`/`secret_provider` take precedence. |
| `derive_secret(secret_key_base)` + `previous_secret_key_bases` | A deterministic derivation (PBKDF2-SHA256, fixed salt), independent of app `key_generator` settings, makes `secret_key_base` rotation reproducible. |
| Isolated notification publishing | A failing subscriber is logged and never changes enqueue or perform behaviour. |
| Keyed HMAC + domain separation | No raw values in payloads. Without the key, low-entropy values cannot be brute-forced. Binding each fingerprint to gid + attribute prevents cross-record equality leaks. |
| Integrity seal over the snapshot | Lets us tell tampered or corrupted metadata (`invalid`) apart from a genuine change (`stale`). |
| Key id (`kid`) in metadata | Secret rotation: verify with the matching previous secret; an unknown key is `invalid`, not `stale`. |
| Monitor mode as default | Safe adoption: observe before enforcing. |
| Errors never become `stale` | Infrastructure and validation failures raise (enforce) or are reported (monitor). `stale` only ever means "fingerprints differ". |

## Components (`lib/job_freshness/`)

| File | Responsibility |
|---|---|
| `guard.rb` | DSL (`watch_changes`), ActiveJob hooks, orchestration (`capture`, `evaluate`, `discard_missing_record?`). |
| `configuration.rb` | Validated settings, secret and keyring resolution, redacted `inspect`. |
| `fingerprint.rb` | Canonical encoding, HMAC digests, seal, key ids, `Keyring`. |
| `snapshot.rb` | Immutable snapshot value object; capture, seal and verify. |
| `serialization.rb` | Versioned payload format; `load` classifies `corrupted` / `unsupported_version` / `snapshot_unavailable`. |
| `record_resolver.rb` | Find the record in the arguments, validate it, read watched columns from the database (uncached), classify missing-record errors. |
| `comparator.rb` | Compare fingerprints and return the changed attribute names. |
| `decision.rb` | Status → action table per mode; exceptions to raise. |
| `instrumentation.rb` | Notifications and JSON log lines (no values). |
| `railtie.rb` | Sets `JobFreshness.default_secret_provider` to a key derived from `secret_key_base`. |
| `errors.rb`, `version.rb` | Error hierarchy and version. |

## Repository layout

| Path | Shipped in gem? | Purpose |
|---|---|---|
| `lib/`, `README.md`, `CHANGELOG.md`, `LICENSE.txt`, `ARCHITECTURE.md` | yes | the gem |
| `spec/`, `benchmark/`, `.github/`, other docs | no | development |
| `demo/` | no | standalone Rails app with its own Gemfile; depends on the gem via `path: ".."`. The gem never depends on it. |

## Canonical encoding

`<tag><bytesize>:<payload>` for scalars, `a<count>:` / `h<count>:` prefixes for containers.
Hash pairs are sorted by encoded key. The encoding is prefix-free, so it is injective: `1`,
`"1"`, `1.0`, `BigDecimal("1")` and `true` all encode differently. Times are converted to
UTC with microsecond precision. BigDecimal values are normalized (`1.5 == 1.50`).

## Payload format v1

```json
"job_freshness": {
  "v": 1,
  "gid": "gid://app/Order/42",
  "kid": "16 hex chars",
  "fp": { "status": "64 hex chars" },
  "at": "2026-11-26T10:00:00.123456Z",
  "seal": "64 hex chars"
}
```

When capture fails in monitor mode, the payload stores `{"v":1,"unavailable":"ErrorClass"}`
instead. Unknown versions are rejected as `unsupported_version`. Future versions must keep
reading v1.
