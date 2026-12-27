# Benchmarks

Recorded runs of the benchmark tools in `tools/bench_*`. Add each new
run as a new dated section at the top. Never edit an old run.

## How to run

Build each tool from the repository root with the release profile, then run
the binary:

```sh
odin build tools/<tool> -collection:onaz=lib -o:speed -lto:thin -min-link-libs -out:/tmp/<tool>
/tmp/<tool>
```

| Tool | What it measures |
| --- | --- |
| `bench_loop` | `net/loop`: RAM per idle connection, echo messages/s over TCP loopback |
| `bench_http` | `net/http/parse` alone (no I/O), then `net/http` `read_head` through a loopback socket |
| `bench_http_server` | `net/http/server` on `net/loop`: requests/s with keep-alive and pipelining, RAM per idle connection |
| `bench_ws` | `net/ws/codec` alone (no I/O): frame parse, unmask, permessage-deflate |
| `bench_ws_server` | `net/ws/server` on `net/loop`: echo, pub/sub fan-out, RAM per idle connection |
| `bench_encoding` | `encoding/toml`, `encoding/yaml`, `encoding/njson`, and `core:encoding/json` on the same 1,000-entry document |

## Future benchmark protocol

- Add each new run as a new dated section at the top; never edit an earlier run.
- Record the commit or commit range, OS/architecture, CPU, Odin version, exact build flags (`-o:speed -lto:thin -min-link-libs -collection:onaz=lib`), and whether the host was shared or noisy.
- Alternate before and after binaries on the same fixture. Report run count, median and spread. Include P99 latency for request workloads and say whether tracked memory includes fixture storage. Never select only the fastest run.
- Keep shipped `tools/bench_*` output separate from temporary probes or tests; label temporary probes as not shipped.
- Report measured units directly (ns/op, ns/head, ns/event, ns/frame, bytes, allocation counts). Do not add ratings or imply that results guarantee speed elsewhere.

## 2026-12-26: EVM and JSON after the speed work

Commit `43c0a6a` for the EVM table, `91ee61b` for JSON. Linux x86-64, Intel
i3-10100, `powersave` governor, Odin `dev-2026-12-nightly:709b1cf`, desktop
session open but unused. Every table prints medians.

### EVM against Alloy and Ox

`node tools/bench_compare/run.cjs --prepare-base --onaz=build/compare/base/lib
--rounds=9`, baseline CPU builds. Alloy 2.9.1 is the faster of its two builds;
Ox 1.10.7 runs in Node 26.15.1. All libraries produced identical results.

| Row | Odin (ns) | Alloy (ns) | Ox (ns) | Odin against Alloy |
| --- | ---: | ---: | ---: | --- |
| `keccak_32` | 407.2 | 352.3 | 2,115 | 1.16x slower |
| `keccak_68` | 407.5 | 354.8 | 1,605 | 1.15x slower |
| `keccak_4096` | 12,146 | 9,742 | 51,041 | 1.25x slower |
| `address_parse_lower` | 25.8 | 16.0 | 312.0 | 1.61x slower |
| `address_parse_checksum` | 539.3 | 422.3 | 6,557 | 1.28x slower |
| `address_checksum_write` | 608.9 | 393.4 | 4,059 | 1.55x slower |
| `u256_dec_read` | 28.1 | 45.0 | 265.8 | 1.60x faster |
| `u256_hex_read` | 13.5 | 24.1 | 244.9 | 1.79x faster |
| `u256_dec_write` | 23.8 | 69.6 | 250.9 | 2.92x faster |
| `u256_hex_write` | 9.9 | 59.8 | 425.0 | 6.04x faster |
| `erc20_encode_static` | 220.9 | 72.9 | 2,205 | 3.03x slower |
| `erc20_encode_dynamic` | 666.7 | 967.4 | 9,673 | 1.45x faster |
| `erc20_decode_static` | 138.5 | 11.2 | 4,355 | 12.37x slower |
| `erc20_decode_dynamic` | 584.0 | 916.6 | 6,627 | 1.57x faster |
| `tuple_array_encode` | 1,624 | 1,214 | 15,885 | 1.34x slower |
| `tuple_array_decode` | 1,163 | 774.9 | 28,753 | 1.50x slower |
| `tx1559_encode` | 276.6 | 291.9 | 7,406 | 1.06x faster |
| `tx1559_decode` | 380.4 | 417.4 | 21,357 | 1.10x faster |
| `tx1559_hash` | 874.3 | 808.0 | 19,564 | 1.08x slower |
| `tx7702_encode` | 345.1 | 405.9 | 10,552 | 1.18x faster |
| `eip712_permit_hash` | 4,962 | 4,553 | 62,313 | 1.09x slower |
| `eip712_mail_hash` | 7,252 | 7,121 | 77,648 | 1.02x slower |
| `secp256k1_sign` | 23,563 | 28,474 | 699,517 | 1.21x faster |
| `secp256k1_recover` | 34,265 | 37,721 | 1,714,806 | 1.10x faster |
| `rpc_logs_1` | 614.4 | 802.0 | 6,324 | 1.31x faster |
| `rpc_logs_1000` | 347,597 | 760,863 | 1,473,902 | 2.19x faster |
| `rpc_logs_4000` | 1,893,459 | 3,456,880 | 6,893,723 | 1.83x faster |
| `rpc_receipt` | 1,661 | 3,031 | 10,112 | 1.82x faster |
| `rpc_block` | 1,126 | 2,471 | 10,806 | 2.20x faster |
| `rpc_get_balance_request` | 413.7 | 211.6 | 1,119 | 1.96x slower |

Alloy has no `userop_v08_hash`; ours takes 3,538 ns, Ox 71,710 ns.

- Odin is faster than Alloy on 16 of 30 rows and faster than Ox on all 31.
- `erc20_encode_static` and `erc20_decode_static` compare our general ABI API,
  which works with any type at run time, with code that Alloy generates for one
  contract at compile time. Code from `tools/abigen` is not in this table yet.
- Peak memory for 1,000 and 4,000 logs is higher than in Alloy (918 KB against
  350 KB, 3.7 MB against 1.4 MB). Receipt and block need less than Alloy.
- Our WebAssembly build is slower than Ox by median on `rpc_receipt` (2.2x),
  `rpc_get_balance_request` (1.7x), `rpc_logs_1000` (1.1x) and `rpc_block`
  (1.1x). These rows vary by more than 2x between rounds.
- Smallest "sign and send a transfer" program, stripped: Odin 486,336 bytes,
  Alloy 466,856, Odin WebAssembly 419,970, Ox bundle 85,091.

### Full client call, exact instruction counts

Native `-o:speed`, transport stub, request included, before and after `43c0a6a`.

| Call | Before | After | Change |
| --- | ---: | ---: | ---: |
| `get_balance` | 4,692 | 4,406 | -6% |
| receipt | 28,672 | 20,628 | -28% |
| block with transactions | 20,575 | 15,767 | -23% |
| 10 logs | 74,800 | 52,453 | -30% |
| 1,000 logs | 8,364,797 | 5,525,105 | -34% |
| 1,000 logs, Geth field order | 9,065,599 | 6,068,914 | -33% |

### JSON against the fixed reference `07d91ea`

`node tools/bench_njson/run.cjs`, 31 paired runs, native and release builds:
of the 48 `njson` rows, 30 are faster, 0 slower and 18 not proven. No row needs
more allocations or memory. The other 46 rows run `core:encoding/json`, which did
not change, and only show the noise of the machine. The reference stays at
`07d91ea`, because it moves only when every row is proven.

An earlier run on `43c0a6a` found `struct_unmarshal/flat_1000` 5% slower in the
release build. The cause was a split of `unmarshal.odin`; `c4d523f` joined the
file again.

### JSON against yyjson 0.13.0 and sonic-rs 0.5.12

`node tools/bench_njson/run.cjs --competitors`, against the fastest rival of
each row, with a 99% interval.

| Result | Rows |
| --- | --- |
| Faster (15) | `marshal/bench_config` -58%, `marshal/flat_1000` -57%, `unmarshal/owned/bench_config` -42%, `unmarshal/owned/flat_1000` -41%, `skip_scan/twitter` -24%, `dom_parse/citm_catalog` -23%, `dom_parse/twitter` -18%, `dom_write/gsoc-2018` -18%, `dom_write/bench_config` -16%, `dom_write/twitter` -15%, `dom_parse/canada` -10%, `dom_write/canada` -9%, `dom_write/citm_catalog` -6%, `get_field/nested_config` -6%, `dom_parse/bench_config` -4% |
| Not proven (1) | `dom_parse/gsoc-2018` -4% |
| Slower (5) | `marshal/nested_config` +81%, `many_small_docs` +34%, `unmarshal/owned/nested_config` +27%, `dom_parse/book` +6%, `dom_write/book` +6% |

The two `nested_config` losses are the default mode without a `Schema_Cache`.
The cached mode is not in this comparison.

## 2026-12-19: `id/nuuid` parsing and generation

`cdffde9` to `e7f15f0`, same Linux host as below. A temporary UUID-only
probe alternated 10 runs pinned to CPU 1. It cycled through 64 inputs,
with 5 million iterations for parsing, 500,000 for v5 and 1 million for
`to_string`. Both versions used `-o:speed` without LTO: the original
decoder failed LLVM instruction selection with ThinLTO.

| Operation | Before (median ns) | After (median ns) |
| --- | ---: | ---: |
| `parse_canonical` | 6.02 | 5.88 |
| `parse`, canonical | 7.37 | 7.54 |
| `parse`, compact | 5.49 | 5.56 |
| `parse`, braced | 8.29 | 7.87 |
| `parse`, URN | 12.05 | 9.79 |
| `v5` | 209.32 | 190.30 |
| `to_string` | 25.90 | 23.94 |

The general parser measured slightly slower on canonical and compact inputs.
Treat sub-nanosecond differences cautiously on this shared host. The final
UUID package passed ThinLTO tests both with the default target and with
`-microarch:x86-64`. The separate `bench_id` program also imports NanoID;
its original ThinLTO failure is outside this UUID comparison.

## 2026-12-19: HTTP server header handling

`tools/bench_http_server`, same Linux host and release flags as below.
Three alternating pairs compared the server before and after `25137b6`.
Both binaries already included the loop and parser updates. At 100 TCP
loopback connections, median requests per second were:

| Pipeline depth | Before (range) | After (range) |
| --- | ---: | ---: |
| 1 | 253,989 (234,477–258,530) | 249,981 (204,054–290,428) |
| 16 | 2,075,926 (1,856,933–2,241,607) | 2,226,961 (1,726,745–2,312,293) |

The ranges overlap. These runs establish no consistent throughput gain.
The median process RSS increase was 335.87 B per keep-alive connection
in both versions, including the client and first-use buffers. In a separate
test, `test_keepalive_requests_no_allocations` observed no new allocations
through the server allocator over 64 requests after warmup.

## 2026-12-19: library performance and memory checks

**Setup:**

- **Commit range:** `cdffde9 -> 5b91d36`.
- **Machine and toolchain:** Linux amd64, Intel Core i3-10100, `odin dev-2026-12-nightly:709b1cf`.
- **Build:** `-o:speed -lto:thin -min-link-libs -collection:onaz=lib`.
- **Caveat:** shared noisy host; these are targeted checks and resource guards, not a controlled comparison. Temporary probes were not shipped, and these measurements do not guarantee speed elsewhere.

### `bench_loop`

```
10k TCP pairs, 20,001 slots, ext=0:
  process RSS delta: unchanged, 64.10 B/endpoint
  total storage incl Loop before first use: 1837544 -> 1296832 B (91.88 -> 64.84 B/endpoint)
tools/bench_loop storage cap=2:
  base 16896 B, cork +16384 B, receive +524352 B, all freed
```

### Targeted examples and limitations

Temporary probes (not shipped):

- HTTP head parse, response 37-byte chunks (3 paired runs, median): `934 -> 253.6 ns/head`.
- SSE feed/drain, 128 B chunks (3 paired runs, median): `665.7 -> 139.0 ns/event`.
- WebSocket 1 MiB incompressible roundtrip: tracked peak including fixture `10,374,705 -> 8,211,845 B`; allocations `18 -> 15`.
- SSH capture finalize, 5000 B: tracked peak `18,192 -> 13,192 B`.

Shipped tool and test checks:

- `tools/bench_term`, full 80x24 redraw (single rerun): CPU `98,370 -> 30,891 ns/frame`; output `2,095 B` both runs; unchanged-frame row `0 B` both runs.
- App headless two-window idle guard: 64 iterations, zero allocations; this is an allocation guard, not a live CPU measurement.
- `bench_encoding` njson 122 KB fixture at 100 iterations was too noisy for stable timing; use the new sequence-shrinking tests as the guard.

## 2026-12-17: `onaz:encoding/njson` vs `yyjson`, `sonic-rs`, and `core:encoding/json`

**Setup:**

- **Commit:** `a9558a9` (`docs-site`, merged `feat/encoding-json` renamed to `lib/encoding/njson`).
- **Toolchains:** `odin dev-2026-12-nightly:709b1cf`, `gcc 15.3.0` (`-O3 -march=native -DNDEBUG`), `rustc 1.100.1` (`RUSTFLAGS="-C target-cpu=native" --release`).
- **Machine:** Intel Core i3-10100 (4 cores, 8 threads, 3.60 GHz), single-core, warmup `max(1, iters/10)`, median of 5 timed runs.
- **Reference harness:** `/tmp/onaz-json-ref/bench/` (`baseline.txt` + `bench_onaz.odin`).

### Head-to-head (`njson` vs `yyjson` vs `sonic-rs` vs `core:encoding/json`)

| Operation | Dataset | Bytes | `core:encoding/json` | `sonic-rs` (native) | `yyjson` (native) | `njson` (`-o:speed -microarch:native`) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `dom_parse` | `twitter.json` | 466,906 | 92.35 MB/s | 1,148.24 MB/s | 1,647.78 MB/s | **1,918.53 MB/s** |
| `dom_parse` | `citm_catalog.json` | 500,299 | 51.54 MB/s | 691.86 MB/s | 1,068.31 MB/s | **1,311–1,419 MB/s** |
| `dom_parse` | `canada.json` | 2,090,234 | 104.72 MB/s | 705.22 MB/s | 713.48 MB/s | **722.90 MB/s** |
| `dom_parse` | `gsoc-2018.json` | 3,070,045 | 303.81 MB/s | 2,182.95 MB/s | 1,743.10 MB/s | **2,365–2,420 MB/s** |
| `dom_parse` | `book.json` | 367 | 73.93 MB/s | 573.00 MB/s | **941.78 MB/s** | 897–945 MB/s |
| `dom_parse` | `bench_config.json` | 125,378 | 62.71 MB/s | 1,121.56 MB/s | 1,307.65 MB/s | **1,335.12 MB/s** |
| `dom_serialize` | `twitter.json` | 466,906 | 24.08 MB/s | 1,505.82 MB/s | **3,099.61 MB/s** | 3,033.22 MB/s |
| `dom_serialize` | `citm_catalog.json` | 500,299 | 43.03 MB/s | 590.44 MB/s | **1,926.03 MB/s** | 1,646.70 MB/s |
| `dom_serialize` | `canada.json` | 2,090,234 | 138.65 MB/s | 475.40 MB/s | **673.82 MB/s** | 648.39 MB/s |
| `dom_serialize` | `gsoc-2018.json` | 3,070,045 | 41.00 MB/s | **4,055.34 MB/s** | 2,653.22 MB/s | 3,813–3,952 MB/s |
| `dom_serialize` | `book.json` | 367 | 38.47 MB/s | 505.15 MB/s | **1,253.65 MB/s** | 1,094.41 MB/s |
| `dom_serialize` | `bench_config.json` | 125,378 | 43.54 MB/s | 757.00 MB/s | **1,934.29 MB/s** | 1,867.83 MB/s |
| `struct_unmarshal` | `bench_config.json` | 125,378 | 66.92 MB/s | 333.28 MB/s | 961.23 MB/s | **1,071–1,083 MB/s** |
| `struct_marshal` | `bench_config.json` | 125,378 | 50.08 MB/s | 888.75 MB/s | 1,182.65 MB/s | **2,047–2,098 MB/s** |

### `tools/bench_encoding` (1,000 entries x 100 iters)

```
=== -o:speed (portable baseline) ===
toml.parse (DOM)               195.61 MB/s     0.660 ms/op   (132 KB, 100 iters)
toml.unmarshal (arena)         112.17 MB/s     1.151 ms/op   (132 KB, 100 iters)
toml.marshal (arena)           219.23 MB/s     0.589 ms/op   (132 KB, 100 iters)
yaml.parse (DOM)               204.14 MB/s     0.646 ms/op   (135 KB, 100 iters)
yaml.unmarshal (arena)         119.51 MB/s     1.104 ms/op   (135 KB, 100 iters)
yaml.marshal (arena)           229.98 MB/s     0.574 ms/op   (135 KB, 100 iters)
json.unmarshal (arena)          68.16 MB/s     1.754 ms/op   (122 KB, 100 iters)
json.marshal (arena)            49.51 MB/s     2.415 ms/op   (122 KB, 100 iters)
njson.parse (DOM)             1257.97 MB/s     0.095 ms/op   (122 KB, 100 iters)
njson.emit (DOM)              1747.07 MB/s     0.068 ms/op   (122 KB, 100 iters)
njson.unmarshal (arena)        892.76 MB/s     0.134 ms/op   (122 KB, 100 iters)
njson.marshal (arena)         1468.51 MB/s     0.081 ms/op   (122 KB, 100 iters)

=== -o:speed -microarch:native ===
toml.parse (DOM)               218.82 MB/s     0.590 ms/op   (132 KB, 100 iters)
toml.unmarshal (arena)         135.66 MB/s     0.952 ms/op   (132 KB, 100 iters)
toml.marshal (arena)           238.76 MB/s     0.541 ms/op   (132 KB, 100 iters)
yaml.parse (DOM)               208.16 MB/s     0.634 ms/op   (135 KB, 100 iters)
yaml.unmarshal (arena)         143.63 MB/s     0.919 ms/op   (135 KB, 100 iters)
yaml.marshal (arena)           237.79 MB/s     0.555 ms/op   (135 KB, 100 iters)
json.unmarshal (arena)          75.43 MB/s     1.585 ms/op   (122 KB, 100 iters)
json.marshal (arena)            49.64 MB/s     2.409 ms/op   (122 KB, 100 iters)
njson.parse (DOM)             1288.27 MB/s     0.093 ms/op   (122 KB, 100 iters)
njson.emit (DOM)              1630.27 MB/s     0.073 ms/op   (122 KB, 100 iters)
njson.unmarshal (arena)       1031.98 MB/s     0.116 ms/op   (122 KB, 100 iters)
njson.marshal (arena)         2019.00 MB/s     0.059 ms/op   (122 KB, 100 iters)
```

### Next Optimization Targets (for future pass)
- `dom_serialize` on `citm_catalog` (1,647 vs `yyjson` 1,926 MB/s), `book` (1,094 vs `yyjson` 1,254 MB/s), `canada` (648 vs `yyjson` 674 MB/s), and `gsoc-2018` (3,813–3,952 vs `sonic-rs` 4,055 MB/s): remaining gap is mostly compact-emitter frame-pop overhead on deeply nested short containers, small-buffer setup cost for `book.json`, and 32-byte SIMD escape-loop unrolling for `gsoc-2018`.

## 2026-12-16: baseline before the port plan

**Setup:**

- **Commit:** `58bfa30`, clean apart from docs.
- **Odin:** `dev-2026-12-nightly:709b1cf`, built with `-o:speed`.
- **Machine:** Intel Core i3-10100 (4 cores, 8 threads, 3.6 GHz), 22 GiB RAM, Linux 7.3.0.
- **Caveat:** the machine was not idle (desktop session open, load average 1.4, 15 GiB RAM in use). Each tool ran once, and the tools take medians where they say so. Treat small differences as noise.

### What it shows about the cost of the protocol/I-O split

`bench_http` measures the same HTTP head two ways: the parser alone
(sans-I/O, bytes already in memory), and the full read through a
socket.

| Browser response head (367 bytes) | Time |
| --- | --- |
| Parser alone (`response/browser`) | 129.8 ns |
| Full read through loopback socket (`head/browser`) | 2,510.5 ns |
| Parser's share of the full read | **5.2%** |

So 94.8% of the time is the socket, syscalls and waiting, not the
protocol logic. One procedure call between a driver and a core costs
about a nanosecond. That is about 0.04% of one socket read. The split
is not a measurable cost. Per-byte calls, copies and allocations are,
which is why [the rules](code/protocol-packages.md) forbid them.

### `bench_loop`

```
TCP loopback, 10000 idle connections, RSS 2396160 -> 3678208 B, 128.20 B/pair, 64.10 B/endpoint
slot 64 B, stride 64 B, loop total 1837544 B, 91.88 B/endpoint including loop
TCP loopback, 64 B, 1 connections, inflight 1, 185418 messages/s (median of 5)
TCP loopback, 64 B, 100 connections, inflight 1, 195541 messages/s (median of 5)
TCP loopback, 64 B, 1000 connections, inflight 1, 131414 messages/s (median of 5)
TCP loopback, 4096 B, 1 connections, inflight 1, 148907 messages/s (median of 5)
TCP loopback, 4096 B, 100 connections, inflight 1, 157093 messages/s (median of 5)
TCP loopback, 4096 B, 1000 connections, inflight 1, 101268 messages/s (median of 5)
TCP loopback, 64 B, 1 connections, inflight 16, 2794950 messages/s (median of 5)
TCP loopback, 64 B, 100 connections, inflight 16, 1980579 messages/s (median of 5)
TCP loopback, 64 B, 1000 connections, inflight 16, 351633 messages/s (median of 5)
TCP loopback, 4096 B, 1 connections, inflight 16, 514076 messages/s (median of 5)
TCP loopback, 4096 B, 100 connections, inflight 16, 363770 messages/s (median of 5)
TCP loopback, 4096 B, 1000 connections, inflight 16, 216456 messages/s (median of 5)
```

### `bench_http`

```
== parse throughput ==
request/small        20.68 ns/op    1706.2 MB/s  (37 bytes)
request/browser     157.79 ns/op    3221.4 MB/s  (533 bytes)
response/small       28.12 ns/op    1288.6 MB/s  (38 bytes)
response/browser    129.83 ns/op    2695.9 MB/s  (367 bytes)
response/cdn20      269.96 ns/op    2607.1 MB/s  (738 bytes)
headers/small        13.39 ns/op    1495.8 MB/s  (21 bytes)
headers/browser     145.75 ns/op    3094.8 MB/s  (473 bytes)
chunked/small        15.96 ns/op    1254.6 MB/s  (21 bytes)
chunked/multi       536.63 ns/op    7970.5 MB/s  (4485 bytes)
== net/http read_head (loopback) ==
head/browser         2510.5 ns/response   5021.08 us total  (2000 responses)
head/cdn20           2269.3 ns/response   4538.69 us total  (2000 responses)
allocations/head  browser=1  cdn20=1
```

### `bench_http_server`

```
Idle keep-alive RSS: 3514368 -> 3715072 B for 1000 connections, 200.70 B/conn (server+client endpoints in this process)
TCP loopback: conns=   1 pipeline= 1 requests/s=77151 responses=154303 elapsed=2.00s
TCP loopback: conns= 100 pipeline= 1 requests/s=301579 responses=603161 elapsed=2.00s
TCP loopback: conns=1000 pipeline= 1 requests/s=233202 responses=466404 elapsed=2.00s
TCP loopback: conns=   1 pipeline=16 requests/s=918964 responses=1837936 elapsed=2.00s
TCP loopback: conns= 100 pipeline=16 requests/s=2552428 responses=5104864 elapsed=2.00s
TCP loopback: conns=1000 pipeline=16 requests/s=2113725 responses=4227872 elapsed=2.00s
```

### `bench_ws`

```
== parse (zero-copy, unmasked) ==
parse 64 B (header only)       200000 iters  106383997.294 frames/s (header only)  (64 B msgs)
parse 4 KiB (header only)       20000 iters  98500332.439 frames/s (header only)  (4096 B msgs)
parse 1 MiB (header only)         200 iters  57587100.489 frames/s (header only)  (1048576 B msgs)
== parse + unmask (masked client frames) ==
parse+unmask 64 B              200000 iters       7.149 GB/s (payload touched)  (64 B msgs)
parse+unmask 4 KiB              20000 iters      28.506 GB/s (payload touched)  (4096 B msgs)
parse+unmask 1 MiB                200 iters      12.561 GB/s (payload touched)  (1048576 B msgs)
== permessage-deflate round trips ==
deflate round trip              20000 iters      206444 round trips/s  (64 B msgs)
deflate round trip               2000 iters       93500 round trips/s  (4096 B msgs)
deflate round trip                 20 iters         606 round trips/s  (1048576 B msgs)
```

### `bench_ws_server`

```
echo conns=1 size=64B msgs=20000 elapsed_ms=130 msgs_s=152735
echo conns=100 size=64B msgs=20000 elapsed_ms=120 msgs_s=166045
echo conns=1000 size=64B msgs=20000 elapsed_ms=198 msgs_s=100705
echo conns=1 size=4096B msgs=20000 elapsed_ms=171 msgs_s=116482
echo conns=100 size=4096B msgs=20000 elapsed_ms=162 msgs_s=122738
echo conns=1000 size=4096B msgs=20000 elapsed_ms=268 msgs_s=74350
pubsub subscribers=1000
pubsub rounds=1024 burst=64 deliveries=1024000 elapsed_ms=157 publishes_s=6491 deliveries_s=6491252 iterations=32 sends_per_sub_per_iteration=1
idle_rss conns=1000 before=16433152 during=16461824 delta=28672 per_conn_bytes=28
```

### `bench_encoding`

```
=== Encoding CPU Benchmark (1,000 entries x 100 iters, -o:speed) ===
toml.parse (DOM)               230.79 MB/s     0.559 ms/op   (132 KB, 100 iters)
toml.unmarshal (arena)         141.74 MB/s     0.911 ms/op   (132 KB, 100 iters)
toml.marshal (arena)           240.83 MB/s     0.536 ms/op   (132 KB, 100 iters)
yaml.parse (DOM)               268.62 MB/s     0.491 ms/op   (135 KB, 100 iters)
yaml.unmarshal (arena)         183.36 MB/s     0.720 ms/op   (135 KB, 100 iters)
yaml.marshal (arena)           268.00 MB/s     0.492 ms/op   (135 KB, 100 iters)
json.unmarshal (arena)          79.61 MB/s     1.502 ms/op   (122 KB, 100 iters)
json.marshal (arena)            53.71 MB/s     2.226 ms/op   (122 KB, 100 iters)
```

### `bench_http_server` — 1 loop vs N loops (`SO_REUSEPORT`, 2026-12-17)

```
SO_REUSEPORT scaling (keep-alive, TCP loopback):
loops client_threads conns pipeline requests/s speedup VmRSS_kB VmHWM_kB
    1              1   100        1     274121   1.00x     4976     4976
    1              1   100       16    2360023   1.00x     4976     4976
    2              2   100        1     401184   1.46x     6112     6112
    2              2   100       16    3751973   1.59x     6112     6112
    4              4   100        1     584556   2.13x     8384     8384
    4              4   100       16    5788482   2.45x     8524     8524
    8              8   100        1     547165   2.00x    10000    10000
    8              8   100       16    5335427   2.26x    13280    13280
```

### `bench_valo` — Single-core & OS-thread Multicore (2026-12-18, `-o:speed -lto:thin`, 4c/8t i3-10100)

```
Layer 0 primitives (2,000,000 iters):
trim                      3.25 ns/op   307.25 Mops/s   2637.13 MB/s
to_lower_into             5.65 ns/op   176.90 Mops/s   1349.63 MB/s
is_date_iso               7.67 ns/op   130.31 Mops/s   1242.69 MB/s
is_ipv4                  11.54 ns/op    86.63 Mops/s    908.81 MB/s
is_semver                14.00 ns/op    71.42 Mops/s    749.22 MB/s
is_rfc3339               15.11 ns/op    66.16 Mops/s   1451.18 MB/s
is_uuid                  21.82 ns/op    45.84 Mops/s   1573.69 MB/s
is_email                 30.30 ns/op    33.01 Mops/s    472.15 MB/s
is_url                   33.22 ns/op    30.11 Mops/s    775.21 MB/s

Single-object JSON (161 B, 9 fields) & zero-alloc engines:
validate_into (0-alloc)          179.07 ns/op    5.58 Mops/s
parse_kv_into (0-alloc)          421.01 ns/op    2.38 Mops/s
validate_json_into (.Fail_Fast)  127.44 ns/op    7.85 Mops/s   927.90 MB/s
validate_json_into (0-alloc)    1295.22 ns/op    0.77 Mops/s   118.54 MB/s
parse_json_into (0-alloc)       1358.16 ns/op    0.74 Mops/s   113.05 MB/s
njson.unmarshal (baseline)      1254.87 ns/op    0.80 Mops/s   122.36 MB/s

Multicore auto-switch scaling (workers=8, min_items=128, min_bytes=4096, min_shard_items=32):
items  validate_batch      parse_ndjson_batch   parse_json_array_batch
   64   413.1 ns (1.00x)     729.7 ns (0.99x)     815.0 ns (1.01x)  [1 shard, single-core]
  128   276.7 ns (1.38x)     442.4 ns (1.59x)     505.6 ns (1.58x)  [4 shards, crossover]
  256   172.3 ns (2.14x)     265.7 ns (2.56x)     352.9 ns (2.31x)  [8 shards]
 1024   122.8 ns (2.87x)     196.8 ns (3.41x)     276.1 ns (2.79x)  [8 shards]
16384   111.5 ns (3.20x)     170.0 ns (4.14x)     249.4 ns (3.03x)  [8 shards]
65536    95.4 ns (3.70x)     171.6 ns (3.88x)     273.9 ns (2.75x)  [8 shards]
```
