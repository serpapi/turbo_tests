# Changelog

## Unreleased

### Fixes
- `-f FORMATTER -o FILE` writes only that formatter's report to `FILE`; other formatters stay on stdout. `json` and JUnit reports from all workers are merged into one valid file.
- Formatters set in `.rspec_parallel`, `.rspec` or `SPEC_OPTS` are used when `-f` is not given. A formatter in `SPEC_OPTS` no longer makes every worker report as crashed.

## 3.0.0

### Breaking changes
- Dropped the `parallel_tests` runtime dependency (`rspec-core >= 3.10` only; Ruby `>= 2.4`).
- Workers that finish RSpec but fail to exit within `--exit-timeout` (default 60s) are terminated (`TERM`, then `KILL`) and fail the run instead of hanging indefinitely. Pass `--exit-timeout 0` for the old unbounded wait.

### Improvements
- Single-pool architecture: spawns one `rspec` process per LPT-balanced group, driven by a single `IO.select` event loop with `SIGCHLD`/`INT`/`TERM` self-pipe handling and non-blocking deferred exit classification.
- Runs RSpec's own formatters natively inside workers with `SummaryFormatter` emitting a single summary/close frame per worker; measures top-level example group monotonic wall time (`before(:context)` and `it_behaves_like` shared examples included) and records raw per-file runtimes without boot-duration inflation.
- Security & cross-platform hardening: `RUBYLIB` instead of `-I` in `RUBYOPT`, POSIX `Shellwords.split` + Windows backslash-safe `split` for `RSPEC_EXECUTABLE`, exclusive random temp files for atomic `RuntimeLog.save`.
