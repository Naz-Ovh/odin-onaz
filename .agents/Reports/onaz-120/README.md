# Onaz library audit — 2026-12-19

Historical baseline at `cdffde9`, before the ten-package optimization round.

- [120-package table](onaz-120.tsv): source and test counts, host test status,
  temporary allocator references, and sampled code review findings by package.
- [Benchmark output](onaz-benchmarks.txt): selected workloads. Temporary file
  paths in this log identify the original runs.
- [Isolated runs](onaz-isolated.txt): additional measurements for selected workloads.

Of 120 packages, 106 passed host tests, 13 were marked failed or blocked,
and one had no direct test run. The original repository gate had 13 link
failures due to missing secp256k1 and QuickJS archives.

The table includes `lib/ono`. The code observations are hypotheses for
measurement, not performance rankings. The logs do not cover every package.
Paths and line numbers refer to the original tree; `lib/app` later moved to
`lib/ui/app`. See [subsequent measurements](../../../docs/benchmarks.md)
and the [detailed Ono review](../ono-audit.md) before selecting new work.
