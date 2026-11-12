# Measurements

Numbers recorded while building 3.0. Each paragraph says how it was measured and what it does not show.

## Generated suites

`bin/benchmark` on a 16-core arm64 laptop, 4 workers, median wall time of 5 runs (`fixtures/benchmark`, generated; `--json FILE` keeps the raw samples, and the CI perf job is configured to upload them as `perf-artifacts`):

| suite | serial `rspec` | turbo_tests 2.2.5 | v3 fork | v3 spawn | v3 command |
|---|---|---|---|---|---|
| `uneven_8` (8 files, sleeps 4/0.2/3/0.2/2/0.2/1/0.2 s) | 11.06 s | 4.53 s | 4.39 s | 4.35 s | 4.53 s |
| `uneven_64` (64 files, log-normal sleeps) | 27.33 s | 7.27 s | 7.77 s (7.15 s with `--static`) | 7.60 s (7.17 s with `--static`) | 7.31 s |
| `slow_boot` (spec_helper sleeps 2 s, 8 files) | 2.26 s | 2.45 s | 2.39 s | 2.36 s | 2.42 s |
| mean CPU user+sys on `uneven_64` | 0.22 s | 1.11 s | 0.57 s (0.44 s with `--static`) | 0.96 s | 1.01 s |
| largest process RSS on `uneven_64` | 34.9 MB | 39.2 MB | 26.4 MB | 26.5 MB | 28.1 MB |

Sleep-bound suites sit at the 4-worker bound in every configuration; the fork pool's gain on this hardware is CPU
(one boot instead of N) and per-process memory, not wall time. The RSS column is what `time -l` reports: the largest
resident set of any process in the run, parent or worker. Dynamic dispatch costs a few milliseconds per job, which
shows on 64 one-example files: all five dynamic fork runs (7.46–8.39 s) were slower than all five 2.2.5 runs
(7.24–7.30 s), while `--static` runs (7.11–7.17 s) were faster. It pays off when file runtimes are uneven and not yet
recorded. Other work shared the machine during the measurement; single-run outliers up to +2.3 s were kept in the
medians. Running this repository's own suite through `bin/turbo_tests -n 8`
takes 17 s against 118 s serial. `bin/leak_check` (300 files through one worker, Ruby 3.4.8): RSS +0.6 % (fork) and
+0.3 % (spawn) over the last third of the run, live objects flat after a full GC.

## A real application suite

On a real application suite (private Rails 6.1 + Mongoid app, 1,645 spec files, 151,132 examples, Ruby 2.7.8, 8 workers,
cold start with no runtime log, single runs on a laptop shared with other heavy jobs, so these are observations rather
than a controlled comparison): turbo_tests 2.2.4 378 s wall / 1,132 s CPU / 2.10 GB largest process; v3 fork 293 s /
1,086 s / 1.68 GB in the closest load window, 1-minute load 31→49 against 90→40 (an observed −23 % wall under
uncontrolled load; CPU was within run-to-run noise, 964–1,086 s across identical v3 runs); 418 s on a v3 run under three times that load once a runtime log existed. flatware 2.3.4
took 936 s at a much higher load, which is not comparable to either. Every run reported the same examples and the same
two baseline failures; two of four v3 runs had additional failures that did not reproduce under serial `rspec` and are
unresolved. No worker hung. The first v3 run on that suite took 1,720 s because the example status file was rewritten
once per job; it is written once per run now (see above).
