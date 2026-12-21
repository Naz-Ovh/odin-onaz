# bench_rpc

Release benchmark baseline for one hand-written low-level `eth_getBalance`
read through `chain/evm/rpc`: `rpc.async_begin_builder` with typed params
(`param_address`, `param_block_tag`), `rpc.async_complete` with a fixed
response, a typed `types.U256` decode, and caller cleanup. Fixed iteration
counts, no runtime options, native and `js_wasm32`.

Timing and allocation tracking are separate passes:

- **Timing** calls the public API with the normal allocator, including the
  caller's `delete` for the request and result strings. Native Linux reports
  wall-clock time and process CPU time (`CLOCK_PROCESS_CPUTIME_ID`); if that
  clock call fails, the row prints `n/a` instead of a fabricated value. Other
  targets and `js_wasm32` print wall clock only (`cpu_ns_op=n/a`).
- **Allocations** run afterward for 1,000 operations under
  `core:mem.Tracking_Allocator`. Each row reports total allocations, requested
  bytes, peak tracked live bytes, and asserts no leak or bad free. It also
  asserts allocation count, requested bytes and peak tracked bytes do not
  exceed ceilings matching the recorded baseline; lower values are allowed.
- **Memory** checkpoints print `memory.grow 0` on `js_wasm32` (pages × 64 KiB)
  and `n/a` on native. Linear memory is monotonic, so post-row checkpoints
  cover the high-water mark.
- **Checksums and sinks**: printed `fixture_checksum` is FNV-1a/64 over the
  preflight fixture outputs produced in `init_fixtures` (request bytes, raw
  result, canonical decoded balance), independent of the timed results, and is
  hard-coded and asserted on both targets. Separately, each timing and
  allocation row accumulates a `sink` from its actual results or lengths and
  asserts it outside the measured pass against the expected value for every
  counted operation, including warmup when warmup accumulates into that row.
  Fixtures also assert the exact request bytes, raw result string and decoded
  `10^18` wei.

Fixture: address `0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266`, block `latest`,
response `{"jsonrpc":"2.0","id":1,"result":"0xde0b6b3a7640000"}`, balance
`1000000000000000000` wei. The request/result are the same as
`lib/chain/evm/rpc/async_test.odin:253-283`.

## Reproducible commands

From the repository root.

Native:

```sh
odin build tools/bench_rpc -collection:onaz=lib -o:speed -lto:thin -min-link-libs -out:/tmp/bench_rpc_native
/usr/bin/time -v /tmp/bench_rpc_native
```

`js_wasm32` (Odin compiles `*_test.odin` files too, and tests import
`core:testing -> core:os`, unsupported on js/wasm; `make_overlay.cjs` writes
the same test-exclusion overlay the gate uses):

```sh
node tools/bench_rpc/make_overlay.cjs /tmp/bench_rpc_overlay.json
odin build tools/bench_rpc -collection:onaz=lib -overlay:/tmp/bench_rpc_overlay.json -target:js_wasm32 -o:speed -lto:thin -min-link-libs -out:/tmp/bench_rpc.wasm
/usr/bin/time -v node tools/bench_rpc/run_node.cjs /tmp/bench_rpc.wasm
```

Strict check of the tool (native, and js_wasm32 with the overlay):

```sh
odin check tools/bench_rpc -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
odin check tools/bench_rpc -collection:onaz=lib -overlay:/tmp/bench_rpc_overlay.json -target:js_wasm32 -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
```

The Node runner uses Odin's `core/sys/wasm/js/odin.js` runtime and finds it
through `ODIN_ROOT` or `odin root`. No `core:os` import appears in the Odin
harness; the only OS-specific files are the Linux process-CPU helper and the
wasm linear-memory helper.

### Bounded repeat runs and metadata

For a baseline capture, build both targets first as above, then run three
sequential runs per target. Each invocation is bounded by `timeout 60`
(seconds); a complete run takes about 1.2–1.7 s, so the limit only turns a
hang into exit status 124.

```sh
mkdir -p /tmp/bench_rpc_runs
for i in 1 2 3; do
  timeout 60 /usr/bin/time -v /tmp/bench_rpc_native \
    > /tmp/bench_rpc_runs/native_$i.out 2> /tmp/bench_rpc_runs/native_$i.time
  timeout 60 /usr/bin/time -v node tools/bench_rpc/run_node.cjs /tmp/bench_rpc.wasm \
    > /tmp/bench_rpc_runs/wasm_$i.out 2> /tmp/bench_rpc_runs/wasm_$i.time
done
```

Record host and build metadata alongside those logs (date, OS, CPU, Odin and
Node versions, build flags, binary sizes, commit or working-tree state, run
count, and whether runs were pinned):

```sh
date -u +%Y-%m-%dT%H:%M:%SZ
uname -srm
grep -m1 'model name' /proc/cpuinfo
odin version
node --version
git rev-parse HEAD
git status --short
stat -c '%n %s' /tmp/bench_rpc_native /tmp/bench_rpc.wasm
```

Each stdout log prints its target label (no hard-coded release label), state
sizes, memory checkpoints, fixture checksums and sinks; each `/usr/bin/time -v`
log records whole-process CPU and peak RSS. Repeat counts are medians with
min–max ranges, not single values. Do not rely on scratch files from an earlier
build; rebuild both targets from the current tree.

## Workloads and iteration counts

| Row | Operation | Timing iterations |
| --- | --- | ---: |
| `full_round_trip` | begin_builder + delete request + complete + typed decode + delete result, reused session; `next_id` reset inside the timed op | 200,000 |
| `round_trip_oneshot` | same plus `async_session_init(1)` and destroy per op | 100,000 |
| `begin_builder` | begin_builder + delete request; `next_id` reset and pending `count` cleared inside the timed op | 500,000 |
| `complete_only` | complete + delete result; 64-request batch reset/registered outside the timed block | 320,000 |
| `decode_only` | typed decode of a fixed raw result | 300,000 |
| `batch16_round_trip` | 16 requests begun with one `next_id` reset inside the timed batch, then completed in reverse order and decoded | 160,000 |

A 100,000-iteration global warmup runs before any timed row so later rows do
not benefit from wasm tier-up or cold caches. Rows reset
`Async_Session.next_id = 1` (and clear `count` for `begin_builder`) so request
ids match the precomputed response table and response bytes stay identical
across variants. These resets are synthetic benchmark-only bookkeeping, not
real public session-id behaviour, and exclude `async_cancel`; cancellation is
not covered by any row. Where a reset is inside the timed loop
(`full_round_trip`, `begin_builder`, `batch16_round_trip`), it is included in
the measured cost and in the corresponding allocation rows.
`round_trip_oneshot` instead creates a fresh session per op; `complete_only`
resets and registers each 64-request batch outside its timed block, while its
allocation row registers with the backing allocator outside tracked
completions. Future variants must keep reset and response-setup costs
equivalent. Allocation rows use 1,000 operations each, with 64 precomputed
response strings allocated before tracking starts. Reused-session allocation
rows exclude the 128-byte pending table (allocated with the backing allocator);
one-shot includes it.

## Visibility note

This package uses only public onaz API. `rpc.decode_result_u256` is package
private (`lib/chain/evm/rpc/decode_results.odin:215-223`), so
`decode_result_u256_public` repeats its exact steps with
`core:encoding/json` and `rpc.parse_quantity_u256`. If the private decode path
changes, update the replicated row. A public typed decoder would remove this
duplication, but is out of scope here.

## Measurement limits

- `cpu_ns_op` is process CPU time and is available only on native Linux; other
  native platforms and `js_wasm32` report `n/a`. `/usr/bin/time -v` process CPU
  and peak RSS cover the whole process, including startup, fixtures, timing
  and allocation passes.
- Native RSS includes the binary and fixtures. On `js_wasm32`, Node/V8 RSS
  dominates the number; wasm linear memory is reported separately and is
  checkpointed, not continuously sampled.
- Tracked allocations cover only calls inside the allocation pass; they exclude
  runtime overhead, fixture storage and the tracking map's own bookkeeping.
  `peak_bytes` is the maximum tracked live bytes at one time, not process RSS.
- Timings are single-threaded wall/process CPU per completed operation on an
  unpinned shared host. Run repeatedly and use the spread; do not compare
  across different hosts or workloads as a ranking. One native `batch16`
  outlier appears in the recorded range; the median is stable.

## Recorded baseline (2026-12-21)

Linux 7.3.0-15-generic amd64, Intel Core i3-10100, Odin
`dev-2026-12-nightly:709b1cf`, Node v26.14.0, build flags
`-o:speed -lto:thin -min-link-libs -collection:onaz=lib`. Three sequential runs
per target on an unpinned shared host using the bounded repeat commands
above; per-op values are medians with the min–max range in parentheses.
Binaries: native 601,624 bytes; wasm 355,088 bytes.

| Operation | Native wall ns/op | Native CPU ns/op | `js_wasm32` wall ns/op |
| --- | ---: | ---: | ---: |
| `full_round_trip` | 1044.983 (1009.859–1074.168) | 1044.924 (1009.670–1074.138) | 1287.290 (1281.163–1325.087) |
| `round_trip_oneshot` | 1052.689 (1028.609–1057.023) | 1051.354 (1028.617–1057.025) | 1328.252 (1325.128–1334.618) |
| `begin_builder` | 545.225 (540.965–566.182) | 545.199 (540.945–566.184) | 721.112 (712.768–725.448) |
| `complete_only` | 243.667 (240.879–246.574) | 243.701 (240.974–246.756) | 331.422 (330.611–335.170) |
| `decode_only` | 206.289 (205.001–214.863) | 206.274 (205.005–214.869) | 189.309 (186.045–195.882) |
| `batch16_round_trip` | 1082.266 (1075.695–1099.340) | 1082.210 (1075.582–1099.285) | 1328.491 (1312.675–1329.548) |

Allocation pass (identical on native and `js_wasm32`, 1,000 operations each):

| Operation | allocs/op | requested bytes/op | peak tracked bytes | leaks/bad frees |
| --- | ---: | ---: | ---: | ---: |
| `full_round_trip` | 6 | 341 | 230 | 0/0 |
| `round_trip_oneshot` | 7 | 349 | 238 | 0/0 |
| `begin_builder` | 4 | 304 | 230 | 0/0 |
| `complete_only` | 1 | 19 | 19 | 0/0 |
| `decode_only` | 1 | 18 | 18 | 0/0 |

WASM linear memory was 1,245,184 bytes at the `fixtures`, `timing`, `alloc`
and `end` checkpoints.

State sizes (native / `js_wasm32`): `Async_Session` 56 / 40 B, `Client` 88 /
56 B, `Block_Tag` 16 B, `Call_Request` 328 / 296 B, `U256` 32 B, `Address`
20 B, `Balance_Params` 40 B, 16-entry pending table 128 B,
`DEFAULT_MAX_RESPONSE_BYTES` 4,194,304.

Whole-process `/usr/bin/time -v` medians (ranges over 3 runs): native user CPU
1.21 s (1.19–1.23), system CPU 0.00 s, max RSS 2,512 KiB (2,500–2,568);
`js_wasm32` Node user CPU 1.62 s (1.61–1.63), system CPU 0.01 s
(0.01–0.02), max RSS 64,540 KiB (64,140–65,128).

Fixture checksums (FNV-1a/64 preflight values, asserted on both targets and
printed as `fixture_checksum`): `full_round_trip`, `round_trip_oneshot`,
`batch16_round_trip` `46f7d17da20caa7e`; `begin_builder` `3831d5fb0c00bd69`;
`complete_only` `6504a74c2b2229e3`; `decode_only` `cab445b446cc2c20`. Row
sinks are asserted separately against the expected values at run time.

## Future paired comparison protocol

When a higher-level API is accepted for comparison (for example the
`client.async_balance_request` + `async_read_begin`/`complete` +
`async_balance_result` path), add its rows to this tool without changing the
baseline rows or fixtures. For every comparison:

- Build both variants with identical release flags from the same commit, or
  record both commits, and assert the same checksum table on every run.
- Run variants in alternating order A, B, B, A for at least three cycles per
  target, pinned to one CPU (`taskset -c 3`), keeping the global warmup and
  fixed iteration counts.
- Report per-run values, median, min–max and paired deltas (B − A per cycle),
  plus the observed spread or uncertainty. Do not hide an outlier.
- Never dismiss a difference below 5% as noise, and flag any credible overhead
  even below 1% (for example consistent same-sign paired deltas or identical
  allocation deltas). Overlapping ranges alone do not prove no difference.
- Compare equal work: keep request cleanup, complete, typed decode and result
  cleanup inside both timed paths, and keep any cache or buffer reuse visible
  as state/allocation numbers. Allocation count, bytes, peak tracked bytes,
  leaks and bad frees are exact integers; report any tradeoff for approval.
