# Changelog

## 3.0.0

### Breaking changes
- Dropped the `parallel_tests` runtime dependency (`rspec-core >= 3.10` only; Ruby `>= 2.4`).
- Workers that finish RSpec but fail to exit within `--exit-timeout` (default 60s) are terminated (`TERM`, then `KILL`) and fail the run instead of hanging indefinitely. Pass `--exit-timeout 0` for the old unbounded wait.

### Improvements
- Single-pool architecture: spawns one `rspec` process per LPT-balanced group, driven by a single `IO.select` event loop with `SIGCHLD`/`INT`/`TERM` self-pipe handling and non-blocking deferred exit classification.
- Delegates formatting, summaries, custom formatters, and output file lifecycle directly to `RSpec::Core::Reporter` and `RSpec::Core::Formatters::Loader`.
- Buffered UTF-8 JSON-lines streaming (`Protocol::Writer#write_buffered`), zero-copy UTF-8 fast path, frozen templates for passed examples, and lazy `FakeExample#metadata`.
- Security & cross-platform hardening: `RUBYLIB` instead of `-I` in `RUBYOPT`, POSIX `Shellwords.split` + Windows backslash-safe `split` for `RSPEC_EXECUTABLE`, exclusive random temp files for atomic `RuntimeLog.save`.
