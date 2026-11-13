# Upgrading

## From 2.x to 3.0

The default command pool runs a suite the way 2.x did. These are the differences a 2.x user sees without opting in to anything.

| Change | What you see | How to get the old behaviour |
|---|---|---|
| Runtime log always used and recorded | Existing `tmp/turbo_rspec_runtime.log` or `tmp/parallel_runtime_rspec.log` affects every run, including path-selected runs. A log is written after runs. | Pass `--no-runtime-log`, or delete the log before a run. |
| Bounded shutdown fails the run | A worker that finished RSpec but will not exit prints diagnostics, is killed, and returns status 1. | Pass `--exit-timeout 0` to wait forever. |
| One shared seed | `--seed SEED`, or random order set in `.rspec`, gives every worker the same seed and the run prints it once. The fork and spawn pools share one seed in every case. In the command pool, random order set only in `spec_helper.rb` still gives each `rspec` process its own seed, as in 2.x, and the run lists them. | Use `--seed` to reproduce. |
| Formatter lookup is restricted | `-f` accepts built-ins or formatter class constants loaded by `-r`. Expressions are rejected. | Add `-r formatter_gem` and use `-f FormatterClass`. |
| `parallel_tests` runtime dependency removed | `ParallelTests` constants are not loaded by turbo_tests, and the `rake parallel:*` tasks are gone from apps that had `parallel_tests` only through turbo_tests. | Add `parallel_tests` to your Gemfile if you run `rake parallel:create` and friends, or if app/test code references `ParallelTests` directly. Code that reopens `ParallelTests` to change grouping still loads then, but turbo_tests no longer calls it: use `--group-by` and the runtime log. |
| Parallel option files are read | `.rspec_parallel`, `spec/parallel_spec.opts` or `spec/spec.opts`, when one exists, is passed to RSpec as `--options`, which replaces the project `.rspec`. 2.x ignored these files. | Pass `-- --options .rspec`, or copy what you need from `.rspec` into the parallel file. |
| Interrupted runs exit 130 | A single Ctrl-C lets workers finish their current example, prints the summary and exits `130`; a second Ctrl-C kills them. `SIGTERM` exits `143`. | None; CI wrappers can now tell an interrupted run from failing tests. |

## Checklist for Rails apps

The default command pool needs no application changes: every process boots the app with its own `TEST_ENV_NUMBER`, numbered from 1 as in 2.x.

- The `rake parallel:*` tasks come from `parallel_tests`, which 3.0 no longer installs: add it to your Gemfile if you provision with `PARALLEL_TEST_FIRST_IS_1=true bundle exec rake parallel:create`.
- Databases created blank first (`test`, `test2`, by `rake parallel:create` without that variable) need `--first-is-blank`.
- For SimpleCov, set `SimpleCov.command_name` per worker and collate in a `turbo_tests:cleanup` rake task, run with `--rake-hooks`.

Before turning on `--pool fork` (the first item also holds for `--pool spawn`):

- With `--pool fork` and with `--pool spawn`, a worker loads a spec file just before running it, after the examples of earlier files have run. A `require` at the top of one spec file that another file's examples rely on belongs in `spec_helper.rb`.
- Add `.turbo_tests.rb` when the app opens connections, clients, or thread pools before fork.
- If the app picks its database or another per-worker setting from `TEST_ENV_NUMBER` while it boots (a constant such as Sequel's `DB`), repoint it in `after_fork` or use `--pool spawn`. The fork pool boots the app once, with the first worker's number, and only re-establishes ActiveRecord connections after the fork.
- The fork and spawn pools detect whether the first worker's `TEST_ENV_NUMBER` is blank or `1` and print the result in the banner. Pass `--first-is-blank` or `--first-is-1` in CI if auto-detect cannot safely connect.
- Use `SimpleCov.at_fork` when available.
- For `pg` fork issues, reconnect in `after_fork`; outside macOS, where the fork pool sets it for you, also try `PGGSSENCMODE=disable`.
- Sequel is not reconnected for you: call `Sequel::DATABASES.each(&:disconnect)` in `before_fork` and point each database at the worker's own in `after_fork`.
