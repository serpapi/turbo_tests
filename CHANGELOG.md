# Changelog

## 3.0.1

### Improvements
- Live single-bar `Fuubar` output across parallel workers (`turbo_tests -r fuubar -f Fuubar` or `--format Fuubar` in `.rspec` / `.rspec_parallel` / `SPEC_OPTS`), streaming failures and messages in real time without an extra `--dry-run` pass (#23).
- `--profile[=N]` and `config.profile_examples` merge all workers' timings into one global top-N slowest examples and example groups report (and merge `"profile"` in `-f json -o FILE` reports) instead of printing a separate list per worker (#39).

### Fixes
- `-f FORMATTER -o FILE` writes only that formatter's report to `FILE`; other formatters stay on stdout. `json` and JUnit reports from all workers are merged into one valid file (#78).
- Formatters set in `.rspec_parallel`, `.rspec` or `SPEC_OPTS` are used when `-f` is not given. A formatter in `SPEC_OPTS` no longer makes every worker report as crashed (#45).

## 3.0.0

### Breaking changes
- Dropped the `parallel_tests` runtime dependency (`rspec-core >= 3.10` only; Ruby `>= 2.4`).
- Workers that finish RSpec but fail to exit within `--exit-timeout` (default 60s) are terminated (`TERM`, then `KILL`) and fail the run instead of hanging indefinitely. Pass `--exit-timeout 0` for the old unbounded wait.

### Improvements
- Single-pool architecture: spawns one `rspec` process per LPT-balanced group, driven by a single `IO.select` event loop with `SIGCHLD`/`INT`/`TERM` self-pipe handling and non-blocking deferred exit classification.
- Runs RSpec's own formatters natively inside workers with `SummaryFormatter` emitting a single summary/close frame per worker; measures top-level example group monotonic wall time (`before(:context)` and `it_behaves_like` shared examples included) and records raw per-file runtimes without boot-duration inflation.
- Security & cross-platform hardening: `RUBYLIB` instead of `-I` in `RUBYOPT`, POSIX `Shellwords.split` + Windows backslash-safe `split` for `RSPEC_EXECUTABLE`, exclusive random temp files for atomic `RuntimeLog.save`.
