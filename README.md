# TurboTests

Run an RSpec suite across parallel `rspec` worker processes and read the combined result: each worker's RSpec output is printed as its own block when the run ends, followed by the totals. Depends on `rspec-core` only (no `parallel_tests`).

## Installation

```ruby
gem "turbo_tests", group: :test
```

## Usage

```sh
bundle exec turbo_tests
bundle exec turbo_tests -n 8 spec/models spec/requests
bundle exec turbo_tests -f documentation -f json -o tmp/rspec.json
bundle exec turbo_tests -r fuubar -f Fuubar --profile 10
bundle exec turbo_tests --seed 1234 --fail-fast --exit-timeout 30
bundle exec turbo_tests -- --example "renders"
```

Each worker receives `ENV['TEST_ENV_NUMBER']` (`1`, `2`, `3`, ...; pass `--first-is-blank` for `""`, `2`, `3`, ...) and runs a runtime-balanced LPT group of spec files (falling back to file size on a fresh checkout). Runtimes are recorded to `tmp/turbo_rspec_runtime.log` unless `--no-runtime-log` is passed.

### Options

- `-n`, `-w`, `--workers N` — worker count (default: `PARALLEL_TEST_PROCESSORS` or `Etc.nprocessors`)
- `-f`, `--format FORMATTER` / `-o`, `--out FILE` — any built-in or custom RSpec formatter
- `-r`, `--require PATH` — require a file in the parent process and in every worker (e.g. custom formatter)
- `-t`, `--tag TAG` — filter by tag
- `--seed SEED`, `--order TYPE`, `--fail-fast[=N]`, `--profile[=N]` (single merged top-N across workers), `--only-failures`, `--next-failure`, `--failure-exit-code CODE`
- `--pattern`, `--exclude-pattern` (RSpec globs such as `'spec/system/**/*_spec.rb'`, not `parallel_tests` regexes), `--default-path`
- `--group-by runtime|filesize|found`, `--groups N`, `--only-group LIST`
- `--runtime-log FILE`, `--no-runtime-log`, `--record-runtime`
- `--first-is-1`, `--first-is-blank`, `--nice`, `--print-failed-group`, `-v`/`--verbose`
- `--exit-timeout SECONDS` — kill workers that do not exit after finishing RSpec (default: `60`, `0` = wait forever)
- `--test-options OPTIONS`, `-- rspec options [-- files]`

### CI reports

`--out` belongs to the `--format` before it. Reports from all workers are merged into one file for `json` and JUnit:

```sh
bundle exec turbo_tests -f progress -r rspec_junit_formatter -f RspecJunitFormatter -o tmp/junit.xml
```

Without `-f`, formatters from `.rspec_parallel` (used instead of `.rspec` when present), `.rspec` or `SPEC_OPTS` apply. Give each worker its own file there: `--out tmp/junit<%= ENV["TEST_ENV_NUMBER"] %>.xml`.

### SimpleCov

Write each worker's coverage to its own directory, then collate once:

```ruby
# spec/spec_helper.rb, before loading the app
require "simplecov"
if (worker = ENV["TURBO_TESTS_WORKER"])
  SimpleCov.command_name "rspec#{worker}"
  SimpleCov.coverage_dir "coverage/turbo_tests/#{worker}"
  SimpleCov.formatter SimpleCov::Formatter::SimpleFormatter
end
SimpleCov.start

# Rakefile
task :coverage do
  require "simplecov"
  SimpleCov.collate(Dir["coverage/turbo_tests/*/.resultset.json"]) { minimum_coverage 90 }
end
```

```sh
rm -rf coverage/turbo_tests && bundle exec turbo_tests && bundle exec rake coverage
```

Set `minimum_coverage` only in `collate`: a single worker covers only part of the code.

### Databases

Use `TEST_ENV_NUMBER` in `config/database.yml` (`database: my_app_test<%= ENV["TEST_ENV_NUMBER"] %>`) and create one database per worker:

```sh
for i in $(seq 1 8); do TEST_ENV_NUMBER=$i RAILS_ENV=test bin/rails db:create db:schema:load; done
```

If you create them with `parallel_tests`, run `PARALLEL_TEST_FIRST_IS_1=true bundle exec rake parallel:setup`, or keep its default names and run `turbo_tests --first-is-blank`.

### Environment variables

- `RSPEC_EXECUTABLE` — override worker command (default: `bundle exec rspec` under Bundler, else `rspec`)
- `PARALLEL_TEST_PROCESSORS` — default worker count
- `PARALLEL_TEST_FIRST_IS_1=true` — number first worker `1`

## Development

```sh
bundle install
bundle exec rspec
bundle exec turbo_tests --no-runtime-log -n 4 spec
```

## License

MIT
