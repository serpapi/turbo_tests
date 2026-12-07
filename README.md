# TurboTests

Run an RSpec suite across parallel `rspec` worker processes and read it as one incremental RSpec run. Depends on `rspec-core` only (no `parallel_tests`).

## Installation

```ruby
gem "turbo_tests", group: :test
```

## Usage

```sh
bundle exec turbo_tests
bundle exec turbo_tests -n 8 spec/models spec/requests
bundle exec turbo_tests -f documentation -f json -o tmp/rspec.json
bundle exec turbo_tests --seed 1234 --fail-fast --exit-timeout 30
bundle exec turbo_tests -- --example "renders"
```

Each worker receives `ENV['TEST_ENV_NUMBER']` (`1`, `2`, `3`, ...; pass `--first-is-blank` for `""`, `2`, `3`, ...) and runs a runtime-balanced LPT group of spec files (falling back to file size on a fresh checkout). Runtimes are recorded to `tmp/turbo_rspec_runtime.log` unless `--no-runtime-log` is passed.

### Options

- `-n`, `-w`, `--workers N` — worker count (default: `PARALLEL_TEST_PROCESSORS` or `Etc.nprocessors`)
- `-f`, `--format FORMATTER` / `-o`, `--out FILE` — any built-in or custom RSpec formatter
- `-r`, `--require PATH` — require a file in the parent process (e.g. custom formatter)
- `-t`, `--tag TAG` — filter by tag
- `--seed SEED`, `--order TYPE`, `--fail-fast[=N]`, `--profile[=N]`, `--only-failures`, `--next-failure`, `--failure-exit-code CODE`
- `--pattern`, `--exclude-pattern`, `--default-path`
- `--group-by runtime|filesize|found`, `--groups N`, `--only-group LIST`
- `--runtime-log FILE`, `--no-runtime-log`, `--record-runtime`
- `--first-is-1`, `--first-is-blank`, `--nice`, `--print-failed-group`, `-v`/`--verbose`
- `--exit-timeout SECONDS` — kill workers that do not exit after finishing RSpec (default: `60`, `0` = wait forever)
- `--test-options OPTIONS`, `-- rspec options [-- files]`

### Environment variables

- `RSPEC_EXECUTABLE` — override worker command (default: `bundle exec rspec` under Bundler, else `rspec`)
- `PARALLEL_TEST_PROCESSORS` — default worker count
- `PARALLEL_TEST_FIRST_IS_1=true` — number first worker `1`

## Development

```sh
bundle install
bundle exec rspec
bundle exec turbo_tests --no-runtime-log -n 4 spec
bundle exec bin/check_ruby24_syntax
```

## License

MIT
