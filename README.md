<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo.svg" width="112" height="112" alt="turbo_tests mark: four parallel workers under one line of output">
  </picture>
</p>

<h1 align="center"><code>turbo_tests</code></h1>

<p align="center">Run an RSpec suite across worker processes and read it as one <code>rspec</code> run.</p>

<p align="center">
  <a href="https://github.com/serpapi/turbo_tests/actions/workflows/tests.yml"><img src="https://github.com/serpapi/turbo_tests/actions/workflows/tests.yml/badge.svg" alt="Tests"></a>
  <a href="https://rubygems.org/gems/turbo_tests"><img src="https://img.shields.io/gem/v/turbo_tests" alt="Gem version"></a>
</p>

```console
$ bundle exec turbo_tests -n 4 spec/reporter spec/unit/cli_spec.rb spec/unit/scheduler_spec.rb
3 workers (command) for 3 spec files
TEST_ENV_NUMBER: 1, 2, 3
.........................................................

Finished in 9.94 seconds (files took 0.05973 seconds to load)
57 examples, 0 failures
```

Dots arrive as examples finish, failures are printed once with their rerun commands, and the summary is one summary. A worker that finishes RSpec but cannot exit is killed after `--exit-timeout` and fails the run instead of hanging it.

- **Zero-config swap.** `turbo_tests` takes the arguments `rspec`, `parallel_rspec` and `flatware rspec` take; `.rspec`, `SPEC_OPTS`, `--pattern`, `--only-failures` and formatters keep working. Details in [Swap in](#swap-in).
- **One `rspec` process per worker by default.** Each worker runs its group of files in a plain `rspec` process, as 2.x did, so a suite that passes under `rspec` needs no changes. `--pool fork` is the faster opt-in: `spec_helper` loads once and forked workers pull files from a queue ordered by recorded runtime. Details in [Pools](#pools).
- **One runtime dependency.** `rspec-core >= 3.10` on Ruby `>= 2.4`; `parallel_tests` is not required.
- **Bounded shutdown.** A worker that will not exit gets a thread dump, `TERM`, then `KILL`, and the run exits `1` naming the worker and its files. Details in [When a worker will not exit](#when-a-worker-will-not-exit).

The 2.x line (a thin runner over `parallel_tests`, last release `v2.2.5`) moves to a `2-x-stable` branch when 3.0 is released and receives fixes only; `UPGRADING.md` lists what changed in 3.0. The original runner came from [Discourse](https://github.com/discourse/discourse/blob/6b9784cf8a18636bce281a7e4d18e65a0cbc6290/lib/turbo_tests.rb) and [RubyGems](https://github.com/rubygems/rubygems/tree/390335ceb351668cd433bd5bb9823dd021f82533/bundler/tool); the incremental output it exists for [is out of scope for `parallel_tests`](https://github.com/grosser/parallel_tests/issues/708) and [not built into RSpec](https://github.com/rspec/rspec-rails/issues/2104#issuecomment-658474900).

## Install

Add the gem:

```ruby
gem 'turbo_tests'
```

Then install:

```bash
bundle install
```

Requirements:

| Item | Requirement |
|---|---|
| Ruby | `>= 2.4` |
| Runtime dependency | `rspec-core >= 3.10` |
| Not required | `parallel_tests` |

## Usage

Run the suite:

```bash
bundle exec turbo_tests
```

Set workers:

```bash
bundle exec turbo_tests -n 8
```

Select files and directories:

```bash
bundle exec turbo_tests spec/models spec/services/user_spec.rb
```

Select a line:

```bash
bundle exec turbo_tests spec/services/user_spec.rb:42
```

Pass options to RSpec after `--`:

```bash
bundle exec turbo_tests -n 4 -- --example "creates a user"
```

Pass RSpec options and then more files after a second `--`:

```bash
bundle exec turbo_tests -- --format documentation -- spec/models/user_spec.rb
```

v3 option set:

```text
Run RSpec in parallel workers, giving each ENV['TEST_ENV_NUMBER'] ('1', '2', '3', ...).

Reports test results incrementally. Source code of `turbo_tests` gem is based on Discourse and RubyGems work in this area (see README file of the source repository).

Usage: turbo_tests [options] [files or directories] [-- rspec options [-- files]]

[optional] Only selected files & folders:
  turbo_tests spec/bar spec/baz/xxx_spec.rb

Options:
    -n, -w, --workers N              How many workers to use, default: PARALLEL_TEST_PROCESSORS or available CPUs
    -r, --require PATH               Require a file in the parent process (e.g. a custom formatter).
    -f, --format FORMATTER           Choose a formatter: progress (p), documentation (d), or a formatter class loaded with -r. Default: progress
    -o, --out FILE                   Write output to a file instead of $stdout
    -t, --tag TAG                    Run examples with the specified tag.
        --seed SEED                  Seed for rspec (forces random order, as in rspec)
        --order TYPE                 Forwarded to rspec: defined, rand[:SEED], random[:SEED], recently-modified
        --fail-fast=[N]              Stop dispatching and interrupt workers after N failures (default 1)
        --pattern PATTERN            Load files matching pattern (rspec --pattern)
        --exclude-pattern PATTERN    Skip files matching pattern (rspec --exclude-pattern)
        --default-path PATH          Directory used when no files are given (rspec --default-path)
        --group-by TYPE              Weights for scheduling: runtime (default), filesize, found
        --only-group LIST            Split files into static groups and run only these (1-based, e.g. 2,3)
        --groups N                   Number of static groups (default: number of workers)
        --runtime-log FILE           Location of previously recorded test runtimes
        --no-runtime-log             Do not record runtimes after the run
        --record-runtime             Record runtimes after the run (default)
        --first-is-1                 First worker gets TEST_ENV_NUMBER=1 (default; --pool fork and spawn auto-detect)
        --first-is-blank             First worker gets TEST_ENV_NUMBER=''
        --nice                       Run workers with lower CPU priority
        --preload FILE               With --pool fork: file the preloader requires before forking (default: .rspec --require files)
        --pool TYPE                  Worker pool: command (default), fork, spawn
        --static                     With --pool fork or spawn: one static group per worker (the command pool always does)
        --exit-timeout SECONDS       Kill workers that do not exit SECONDS after finishing (default 60, 0 = wait forever)
        --diagnose                   Collect extra diagnostics (perf/bpftrace when available) for hung workers
        --print-failed-group         Print the files run by each worker that had a failure
        --profile=[N]                Show the N slowest examples and groups (default 10)
        --only-failures              Run only examples that failed last time (rspec --only-failures)
        --next-failure               rspec --next-failure: --only-failures --fail-fast --order defined
    -v, --verbose                    More output
        --test-options OPTIONS       Extra rspec options as one string (parallel_rspec compatible)
        --failure-exit-code CODE     Exit status when examples fail (rspec --failure-exit-code)
        --[no-]rake-hooks            Run the turbo_tests:setup / turbo_tests:cleanup rake tasks of ./Rakefile around the run
        --version                    Print version
    -h, --help                       Show this help
```

## Swap in

### From plain `rspec`

Replace the executable:

```bash
bundle exec rspec spec/models/user_spec.rb:42
bundle exec turbo_tests spec/models/user_spec.rb:42
```

RSpec discovery is used. `.rspec`, `.rspec-local`, `SPEC_OPTS`, `--default-path`, `--pattern`, and `--exclude-pattern` are honoured. `spec_helper` is not loaded in the parent while discovering files.

### From `parallel_tests` / `parallel_rspec`

Keep the common flags:

```bash
bundle exec parallel_rspec -n 8 --pattern "spec/**/*_spec.rb" --exclude-pattern "spec/system/**/*_spec.rb"
bundle exec turbo_tests -n 8 --pattern "spec/**/*_spec.rb" --exclude-pattern "spec/system/**/*_spec.rb"
```

Compatibility map:

| `parallel_tests` input | `turbo_tests` behaviour |
|---|---|
| `-n N` | worker count |
| `--pattern`, `--exclude-pattern` | RSpec file discovery |
| `--group-by runtime|filesize|found` | scheduler weight |
| `--only-group 2`, `--groups 8` | static group selection for CI shards |
| `--test-options "..."` | split as RSpec options |
| `.rspec_parallel`, `spec/parallel_spec.opts`, `spec/spec.opts` | read when no explicit `--options` is passed after `--` |
| `PARALLEL_TEST_PROCESSORS` | default worker count |
| `PARALLEL_TEST_FIRST_IS_1=true` | first worker gets `TEST_ENV_NUMBER=1` |
| `tmp/parallel_runtime_rspec.log` | read when present |
| `tmp/turbo_rspec_runtime.log` | default runtime log written by `turbo_tests` |

Create Rails databases with the same rake task:

```bash
PARALLEL_TEST_FIRST_IS_1=true bundle exec rake parallel:create
bundle exec turbo_tests --first-is-1
```

or the blank-first convention:

```bash
bundle exec rake parallel:create
bundle exec turbo_tests --first-is-blank
```

The command pool numbers workers from 1 unless `--first-is-blank` is given. With `--pool fork` or `--pool spawn`, `TEST_ENV_NUMBER` is auto-detected for Rails + ActiveRecord when possible. The banner prints the chosen values.

### From `flatware`

A leading `rspec` token is ignored, so the RSpec form ports directly:

```bash
bundle exec flatware rspec -w 8 spec -- --tag focus
bundle exec turbo_tests rspec -w 8 spec -- --tag focus
```

Hook mapping, for `--pool fork`:

```ruby
# .turbo_tests.rb
TurboTests.configure do |config|
  config.before_fork { ActiveRecord::Base.connection_handler.clear_all_connections! }
  config.after_fork { |worker| ActiveRecord::Base.establish_connection(:test) }
end
```

Differences:

| Area | Difference |
|---|---|
| Documentation formatter | output is replayed by the parent formatter from JSON rows |
| Windows | uses spawn or command pools, not fork |
| DRb socket file | none; transport is JSON rows over pipes |

## How it works

```text
parent CLI
  -> file discovery
  -> scheduler: static groups (command pool) or a dynamic per-file queue, largest runtime first
  -> pool: command (default), fork or spawn
  -> workers emit JSON rows over pipes
  -> supervisor tracks booting/ready/busy/shutdown/exited
  -> reporter replays one RSpec-looking stream
```

### Pools

| Pool | What runs | Use it when |
|---|---|---|
| `command` (default) | One `rspec` process per static group of files (`RSPEC_EXECUTABLE`, else `bundle exec rspec`). The 2.x model: every process boots the application itself and loads its whole group before the first example. | Always safe to start with. Nothing in the application has to know about turbo_tests. |
| `fork` | One preloader boots the application once and forks the workers; workers pull files from a shared queue. MRI on Unix only. | The suite is fork-safe and boot time matters. Read [Hooks](#hooks) first. |
| `spawn` | Long-lived workers, each booting the application itself, pulling files from the shared queue. Works on Windows, JRuby and TruffleRuby. | You want the dynamic queue without fork. |

Two things differ in the fork and spawn pools and can break a suite that passes in the command pool:

- A worker loads a spec file just before running it, after the examples of earlier files have run. A suite that needs every file loaded before the first example (a `require` at the top of one spec file that another file relies on) can fail.
- The fork pool boots the application once, with the first worker's `TEST_ENV_NUMBER`. Only ActiveRecord is reconnected after the fork; anything else that reads the number at boot (a Sequel `DB` constant, a Redis URL, an upload directory) is shared until an `after_fork` hook repoints it.

If a run differs between pools, compare `--pool spawn` and `--pool fork` against the default: a failure in both points at load order, a failure only under fork at boot-time state.

Runtime logs are always read when present and recorded after runs unless `--no-runtime-log` is set. The log format is `path:seconds` and is compatible with `parallel_tests`.

`config.example_status_persistence_file_path` (the file behind `--only-failures`) is written by each `rspec` process in the command pool, as `rspec` does, and once per run by the parent in the fork and spawn pools. The reason is in [docs/design.md](docs/design.md#example-status-file).

Shutdown is bounded. After RSpec finishes, a worker that will not exit gets a `SIGUSR1` thread dump, diagnostics, `TERM`, then `KILL`; the run exits nonzero.

Exit status is `0` only when examples pass and no worker hangs, crashes, or reports an error outside examples. Otherwise it is the maximum RSpec worker status or `1`. A run stopped by Ctrl-C exits `130` (a second Ctrl-C kills the workers immediately), one stopped by `SIGTERM` exits `143`. The command pool runs one `rspec` process per static group, so it needs `--groups` ≤ `-n` (the default).

The alternatives that were weighed (DRb, Marshal frames, Ractors, threads) are in [docs/design.md](docs/design.md). Measurements are in [docs/benchmarks.md](docs/benchmarks.md).

## Hooks

Hooks belong to `--pool fork`; the command pool does not load this file. Create `.turbo_tests.rb` in the project root:

```ruby
TurboTests.configure do |config|
  config.before_fork do
    ActiveRecord::Base.connection_handler.clear_all_connections! if defined?(ActiveRecord::Base)
    Mongoid.disconnect_clients if defined?(Mongoid)
  end

  config.after_fork do |worker_number|
    ActiveRecord::Base.establish_connection(:test) if defined?(ActiveRecord::Base)
  end
end
```

Defaults cover common Rails + ActiveRecord and SimpleCov fork cases. In the fork pool, SimpleCov uses `SimpleCov.at_fork.call(worker_number)` when available. macOS gets `OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES` and `PGGSSENCMODE=disable` for the preloader unless already set; without the second, a PostgreSQL connection that a forked worker opens over TCP can crash in libpq's GSSAPI lookup (seen on one Sequel application; Unix-socket connections do not negotiate GSSAPI).

When a suite is not fork-safe, drop `--pool fork` (the default command pool) or keep the dynamic queue without fork:

```bash
bundle exec turbo_tests --pool spawn
```

On macOS the fork pool sets `PGGSSENCMODE=disable` itself. On other systems, if `pg` crashes in forked workers, try:

```bash
PGGSSENCMODE=disable bundle exec turbo_tests
```

Thread pools, connection pools, and clients opened before fork are inherited. Close them in `before_fork` and reconnect in `after_fork`. The preloader requires only the `.rspec --require` files (or `--preload FILE`), not the spec files, so clients that an application opens lazily are normally first opened inside a worker; a client opened at boot by an initializer, or a Mongoid client without the `disconnect_clients` call above, is inherited by every worker and stalls their first query until the driver notices the dead connection.

## Databases and TEST_ENV_NUMBER

Worker 1 is chosen once per run:

| Input | Worker 1 |
|---|---|
| `--first-is-1` | `1` |
| `PARALLEL_TEST_FIRST_IS_1=true` | `1` |
| `--first-is-blank` | blank |
| command pool (it cannot probe the application) | `1`, as in 2.x |
| fork or spawn pool: Rails + ActiveRecord auto-detect finds the `1` database | `1` |
| fork or spawn pool: auto-detect finds only the blank database | blank |
| fork or spawn pool: no Rails + ActiveRecord to probe | blank |

Workers 2..N get `2`, `3`, ...

The banner shows the decision:

```text
4 workers (command) for 120 spec files
TEST_ENV_NUMBER: 1, 2, 3, 4
```

or:

```text
4 workers (fork) for 120 spec files
TEST_ENV_NUMBER: "", 2, 3, 4
```

The `parallel:*` tasks below come from the `parallel_tests` gem; add it to your Gemfile, turbo_tests no longer installs it.

Provision blank-first databases:

```bash
bundle exec rake parallel:create
bundle exec turbo_tests --first-is-blank
```

Provision one-based databases:

```bash
PARALLEL_TEST_FIRST_IS_1=true bundle exec rake parallel:create
bundle exec turbo_tests --first-is-1
```

Project hooks can wrap the run when `--rake-hooks` is given. They need the `rake` gem in the bundle; without it they are skipped with a one-line warning. Only a Rakefile in the current directory is loaded, it is loaded in the `turbo_tests` process, and what it or the setup task does to `ENV` does not reach the workers:

```ruby
# Rakefile
namespace :turbo_tests do
  task :setup do
    Rake::Task["parallel:create"].invoke
  end

  task :cleanup do
    # collate reports, remove scratch files, etc.
  end
end
```

Run them:

```bash
bundle exec turbo_tests --rake-hooks
```

## Coverage (SimpleCov)

Command and spawn pools: give each worker a command name and collate in cleanup (a `turbo_tests:cleanup` task needs `--rake-hooks`):

```ruby
# spec/spec_helper.rb
require "simplecov"

SimpleCov.command_name("turbo_tests-#{ENV.fetch('TEST_ENV_NUMBER', 'blank')}")
SimpleCov.start
```

```ruby
# Rakefile
namespace :turbo_tests do
  task :cleanup do
    require "simplecov"
    SimpleCov.collate Dir["coverage/.resultset*.json"]
  end
end
```

Fork pool: the preloader starts SimpleCov once, every forked worker stores its own result through `SimpleCov.at_fork` under a command name of its own, and the preloader writes the merged report after its workers have exited. With SimpleCov 1.x and `PARALLEL_TEST_GROUPS` set, the preloader used to wait for results that never came until `parallel_wait_timeout`; the default hooks now tell SimpleCov that only the preloader reports. Checked on a fixture with SimpleCov 1.3.1 and 1.3.2 and on one application (Sequel, 10 workers, macOS), where line and branch coverage equalled the command pool's. Result names in `coverage/.resultset.json` become `NAME (turbo_tests worker N)`.

## CI sharding

Use static groups to split across CI jobs:

```bash
bundle exec turbo_tests --groups 4 --only-group 1 --runtime-log tmp/parallel_runtime_rspec.log
bundle exec turbo_tests --groups 4 --only-group 2 --runtime-log tmp/parallel_runtime_rspec.log
bundle exec turbo_tests --groups 4 --only-group 3 --runtime-log tmp/parallel_runtime_rspec.log
bundle exec turbo_tests --groups 4 --only-group 4 --runtime-log tmp/parallel_runtime_rspec.log
```

Cache the runtime log as a CI artifact. On the next run, `turbo_tests` reads it, dispatches heavy files first, and records updated timings.


## Formatters

Built-ins:

```bash
bundle exec turbo_tests -f progress
bundle exec turbo_tests -f documentation
bundle exec turbo_tests -f json -o tmp/rspec.json
```

Custom formatters need `-r` and a formatter class name:

```bash
bundle exec turbo_tests -r fuubar -f Fuubar
bundle exec turbo_tests -r rspec_junit_formatter -f RspecJunitFormatter -o tmp/rspec.xml
```

Formatter names are constrained to loaded constant paths. Arbitrary expressions are not evaluated.

## When a worker will not exit

A stuck worker fails the run on purpose. The message names the worker and files:

```text
Worker 3 did not exit 60s after finishing RSpec; killed. Files: spec/models/user_spec.rb spec/jobs/sync_spec.rb
```

The worker writes a thread dump before it is killed:

```text
TurboTests diagnostics for pid 12345
Thread #<Thread:0x000... sleep> status=sleep native_thread_id=...
  spec/support/background_worker.rb:12:in `sleep'
  spec/support/background_worker.rb:12:in `block in start'
Live objects: Thread=8 IO=24
Open file descriptors: ...
```

Use a shorter timeout while reproducing:

```bash
bundle exec turbo_tests --exit-timeout 5
```

Add parent-side diagnostics when available:

```bash
bundle exec turbo_tests --diagnose
```

`--exit-timeout 0` waits forever and restores the old unbounded wait.

## FAQ

| Question | Answer |
|---|---|
| When is the seed printed? | When any worker reports random ordering was used. Defined-order suites do not print seed text. |
| Does `--seed` reproduce across workers? | Yes. `--seed` is forwarded to every worker. Without it, the fork and spawn pools still share one seed; command-pool processes whose random order is set in `spec_helper.rb` each pick their own, and the run lists them. |
| Is `--profile` per worker? | No. Worker profile rows are merged into one top-N report. |
| Are deprecations repeated per worker? | Not in the fork and spawn pools: duplicates are replayed once in the parent. In the command pool every `rspec` process prints its own, as in 2.x. |
| Is "All examples were filtered out" repeated? | No. It is printed once. |
| Does Windows work? | Yes, with the default command pool or `--pool spawn`. Fork is Unix-only. |
| Does JRuby or TruffleRuby work? | With the default command pool or `--pool spawn`. Their CI legs are non-gating until green. |
| What about `turbo_tests2`? | v3 acknowledges the [`turbo_tests2`](https://github.com/galtzo-floss/turbo_tests2) fork and adopts the community PR ideas listed in the changelog. |

## Development

Install dependencies:

```bash
bundle install
```

Run tests:

```bash
bundle exec rspec
```

Dogfood the CLI:

```bash
bin/turbo_tests -n4 spec
```

Run local tools:

```bash
bin/benchmark              # serial rspec vs released 2.2.5 vs the local pools, median of 5
bin/leak_check             # 300 generated files through one long-lived worker; fails if RSS keeps growing
bin/ipc_bench [N]          # JSON lines over a pipe vs Marshal frames vs DRb, N result rows from one worker
bin/check_ruby24_syntax    # parses lib/ and bin/ with the Ruby 2.4 grammar
```

`TURBO_TESTS_GC_STAT_EVERY=50` makes a worker run a full GC every 50 jobs and print `GC.stat` counters to stderr,
which tells retained objects apart from heap growth.

## Releasing

Maintainers only:

1. Bump `lib/turbo_tests/version.rb`.
2. Tag with the `tag_and_release` workflow.
3. Keep the 2.x line on `2-x-stable`.

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/serpapi/turbo_tests. This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [code of conduct](https://github.com/serpapi/turbo_tests/blob/master/CODE_OF_CONDUCT.md).


## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Code of Conduct

Everyone interacting in the TurboTests project's codebases, issue trackers, chat rooms and mailing lists is expected to follow the [code of conduct](https://github.com/serpapi/turbo_tests/blob/master/CODE_OF_CONDUCT.md).
