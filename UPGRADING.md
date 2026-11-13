# Upgrading

## From 2.x to 3.0

| Change | What you see | How to get the old behaviour |
|---|---|---|
| Runtime log always used and recorded | Existing `tmp/turbo_rspec_runtime.log` or `tmp/parallel_runtime_rspec.log` affects every run, including path-selected runs. A log is written after runs. | Pass `--no-runtime-log`, or delete the log before a run. |
| Dynamic scheduling is default | Workers pull files from a shared largest-first queue. Output is still one RSpec stream. | Pass `--static` for one static group per worker. |
| Fork pool is default on MRI Unix | One preloader boots and forks workers. Startup-sensitive suites boot less often. | Pass `--pool spawn` for long-lived spawned workers, or `--pool command --static` for v2-style one-command-per-group execution. |
| Bounded shutdown fails the run | A worker that finished RSpec but will not exit prints diagnostics, is killed, and returns status 1. | Pass `--exit-timeout 0` to wait forever. |
| One shared seed | Random-order suites print one seed. `--seed SEED` reproduces across workers. | No v2-compatible multi-seed mode. Use `--seed` to reproduce. |
| `--` passthrough | Options after `--` go to RSpec. Unknown options before `--` still fail fast. | Put turbo_tests options before `--`; put RSpec-only options after it. |
| Formatter lookup is restricted | `-f` accepts built-ins or formatter class constants loaded by `-r`. Expressions are rejected. | Add `-r formatter_gem` and use `-f FormatterClass`. |
| `TEST_ENV_NUMBER` auto-detect | Banner prints `TEST_ENV_NUMBER: "", 2, 3` or `1, 2, 3`. Ambiguous ActiveRecord probes abort with instructions. | Pass `--first-is-1`, `--first-is-blank`, or set `PARALLEL_TEST_FIRST_IS_1=true`. 2.x always numbered from 1. The command pool cannot probe the application and numbers from 1 as well; pass `--first-is-blank` there for the `parallel_tests` convention. |
| Ruby floor moves from 2.7 (2.x) to 2.4 | The gemspec accepts 2.4–2.6 for parity with `turbo_tests2`. The CI matrix is configured to run them on Linux and the syntax gate parses `lib/` and `bin/` with the 2.4 grammar; runtime compatibility there is unverified until that matrix has run. | Nothing to restore; 2.x required 2.7. |
| `parallel_tests` runtime dependency removed | `ParallelTests` constants are not loaded by turbo_tests, and the `rake parallel:*` tasks are gone from apps that had `parallel_tests` only through turbo_tests. | Add `parallel_tests` to your Gemfile if you run `rake parallel:create` and friends, or if app/test code references `ParallelTests` directly. Code that reopens `ParallelTests` to change grouping still loads then, but turbo_tests no longer calls it: use `--group-by` and the runtime log. |
| Parallel option files are read | `.rspec_parallel`, `spec/parallel_spec.opts` or `spec/spec.opts`, when one exists, is passed to RSpec as `--options`, which replaces the project `.rspec`. 2.x ignored these files. | Pass `-- --options .rspec`, or copy what you need from `.rspec` into the parallel file. |
| Spec files load when their job starts | In the fork and spawn pools a worker loads a file just before running it, after the examples of earlier files have run. A suite that needs every file loaded before the first example runs (a `require` at the top of one spec file that another file's examples rely on) can fail. | Move the `require` to `spec_helper.rb`, or pass `--pool command`, which loads a whole group first as 2.x did. |
| `-r` runs in the parent | Required files load before formatter lookup and before the run starts. | Require spec-only files after `--` through RSpec options when they should load in workers. |
| `--test-options` is split as one shell string | `--test-options "--tag focus --format documentation"` appends RSpec options. | Prefer `-- --tag focus --format documentation` for new commands. |
| Interrupted runs exit 130 | A single Ctrl-C lets workers finish their current example, prints the summary and exits `130`; a second Ctrl-C kills them. `SIGTERM` exits `143`. | None; CI wrappers can now tell an interrupted run from failing tests. |
| Command pool needs `--groups` ≤ `-n` | `--pool command` (also selected by `RSPEC_EXECUTABLE`) runs one `rspec` per static group and refuses more groups than workers. | Use `--pool spawn --static` for more groups than workers. |
| `--verbose` worker lines | Lines still start with `Process N: TEST_ENV_NUMBER=N`. The spec files and `--seed` appear in them only with `--pool command`; the other pools have no fixed file list per worker and share one seed, printed as `Randomized with seed`. In the command pool, random order set in `spec_helper.rb` gives every `rspec` process its own seed, and the run says so. | Pass `--seed N` to share one seed, and `--print-failed-group` to list the files of each failing worker. |
| Programmatic API kept | `TurboTests::Runner.run(hash)` still accepts the v2 hash shape and maps it to options. | No change needed for supported keys. Unknown keys print a warning and are ignored. |

## Checklist for Rails apps

- Add `.turbo_tests.rb` when the app opens connections, clients, or thread pools before fork.
- Pick a database naming convention: blank first (`test`, `test2`) or one-based (`test1`, `test2`).
- Provision with `bundle exec rake parallel:create` or `PARALLEL_TEST_FIRST_IS_1=true bundle exec rake parallel:create`. These tasks come from `parallel_tests`, which 3.0 no longer installs: add it to your Gemfile.
- If the app picks its database or another per-worker setting from `TEST_ENV_NUMBER` while it boots (a constant such as Sequel's `DB`), pass `--pool spawn`. The fork pool boots the app once, with the first worker's number, and only re-establishes ActiveRecord connections after the fork.
- Pass `--first-is-blank` or `--first-is-1` in CI if auto-detect cannot safely connect.
- For SimpleCov in fork pool, use `SimpleCov.at_fork` when available.
- For SimpleCov in spawn/command pools, set `SimpleCov.command_name` per worker and collate in `turbo_tests:cleanup`.
- For `pg` fork issues, reconnect in `after_fork`; outside macOS, where the fork pool sets it for you, also try `PGGSSENCMODE=disable`.
- Sequel is not reconnected for you: call `Sequel::DATABASES.each(&:disconnect)` in `before_fork` and point each database at the worker's own in `after_fork`, or pass `--pool spawn`.
- Use `--pool command --static` while isolating fork-safety issues.

## From 2.2.5 to 2.2.6

2.2.6 is a fixes-only 2.x release. It keeps `parallel_tests` and does not change the scheduler or pool model.

| Change | What you see | How to get the old behaviour |
|---|---|---|
| Hung subprocess containment | A subprocess that finished RSpec but never exited is asked to dump threads, then terminated and killed after `--exit-timeout` seconds. The run names the process/files and exits 1. | Pass `--exit-timeout 0`. |
| Binary-safe output | Non-ASCII output and binary exception strings no longer crash the reader under US-ASCII locales. | No old behaviour needed. |
| Shared seed | Suites that enable random ordering are reproducible and print `Randomized with seed`. Defined-order suites print no seed. Explicit `--seed` works as before. | No old behaviour needed. |
| Runtime log with explicit paths | Recorded runtimes are used beyond bare `spec`; logs are recorded for whole-suite runs and whenever `--runtime-log` is given. | Remove the log or omit `--runtime-log`. |
| Fail-fast and interrupts kill subprocesses | `--fail-fast` interrupts subprocesses. A second Ctrl-C kills them and exits 130 instead of printing a backtrace. | No old behaviour needed. |
| Empty groups | A group with no files no longer breaks exit-status computation. | No old behaviour needed. |
| `parallel_tests` 5.x allowed | Bundles can resolve `parallel_tests < 6`. | Pin `parallel_tests` lower in your Gemfile if needed. |
| CI matrix fixed | Declared OS matrix actually runs on those operating systems and includes Ruby 3.4. | No app action. |
