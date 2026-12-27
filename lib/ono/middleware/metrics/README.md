# Metrics

This package keeps per-loop request counters and writes Prometheus text. The `ono` middleware supplies request events and serves the output.

`table_init` prepares labels, `begin_shard` and `end_shard` count requests, and `write` produces a scrape.
