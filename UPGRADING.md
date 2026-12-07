# Upgrading from 2.x to 3.0

1. **`parallel_tests` is no longer a runtime dependency.** If your project uses `parallel_rspec` or `rake parallel:create` directly, add `parallel_tests` to your own `Gemfile`.
2. **Hung workers now fail the run after 60s (`--exit-timeout`).** Pass `--exit-timeout 0` to wait indefinitely as 2.x did.
3. **`TEST_ENV_NUMBER`:** stays `1`, `2`, `3`, ... by default (matching 2.x). Pass `--first-is-blank` if your suite expects `""`, `2`, `3`, ....
4. **Runtime logs:** reads `tmp/turbo_rspec_runtime.log` or `tmp/parallel_runtime_rspec.log` automatically and writes to `tmp/turbo_rspec_runtime.log` (disable with `--no-runtime-log`).
