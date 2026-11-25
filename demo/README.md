# JobFreshness demo application (`demo/`)

A minimal Rails 8.1 application (railties + ActiveRecord + ActiveJob, no web stack) that
lives in the gem repository's `demo/` folder. It has its own Gemfile and consumes the gem
from the repository root through a local Bundler path dependency
(`gem "job_freshness", path: ".."`). The gem never depends on the demo, and the demo is
**not** part of the published gem package (the gemspec's explicit file list contains only
`lib/` and the top-level docs). It uses synthetic data only and never sends email. A
successful job writes a row to `execution_logs`, and every freshness decision is stored in
`freshness_events`.

## Setup

```bash
cd demo
bundle install          # Windows without the RubyInstaller DevKit: bundle install --prefer-local
```

The SQLite database (`storage/development.sqlite3`) is created and migrated automatically
by the scenario runner. To do it manually: `bundle exec ruby bin/rails db:prepare`.

## Scenarios

```powershell
bundle exec ruby bin/scenario all      # A-H
bundle exec ruby bin/scenario B        # a single scenario
bundle exec ruby bin/scenario D E F    # several
```

| ID | Scenario | Expected |
|---|---|---|
| A | Fresh job | executes |
| B | Status cancelled after enqueue | skipped (`stale/skip`) |
| C | Only `notes` / email changed | executes |
| D | Monitor mode + status change | `stale/perform`: recorded, executes |
| E | First attempt fails, status changes, retry | retry skipped; snapshot identical in retry payload |
| F | Order deleted after enqueue | `record_missing/skip`: discarded, nothing executes |
| G | `payment_status` changed (watching status + payment_status) | `stale/skip` |
| H | Gem disabled | executes, no freshness events |

The runner exits with code 0 only if every selected scenario passes.

### Execution modes

- **Default: Sidekiq fake mode.** Jobs go through Sidekiq's real client (strict JSON
  arguments) into `Sidekiq::Testing`'s in-memory queue, and are executed by
  `Sidekiq::ActiveJob::Wrapper` → `ActiveJob::Base.execute`. **No Redis connection is made.**
- **Real Sidekiq + Redis (optional).** This needs a *dedicated, disposable* Redis 7+. Never
  point it at an existing instance. Linux/WSL is recommended for the worker, because the
  Sidekiq server is not officially supported on native Windows.

  ```powershell
  # terminal 1 - worker
  $env:JF_DEMO_REDIS_URL = "redis://127.0.0.1:6390/0"
  bundle exec sidekiq
  # terminal 2 - scenarios (A, B, C, E, F, G; jobs are scheduled 3 s ahead)
  $env:JF_DEMO_REDIS_URL = "redis://127.0.0.1:6390/0"
  bundle exec ruby bin/scenario A B C E F G
  ```

  In real mode the worker's own environment decides the mode. For D and H, restart the
  worker with `$env:JOB_FRESHNESS_MODE = "monitor"` or `$env:JOB_FRESHNESS_ENABLED = "false"`.

## Inspecting results

```powershell
bundle exec ruby bin/rails runner "pp FreshnessEvent.last(5).map(&:attributes)"
Get-Content log\development.log | Select-String "\[JobFreshness\]"
```
