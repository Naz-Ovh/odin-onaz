# bench_njson

Permanent speed guard for `onaz:encoding/njson`, repeating the `njson` and
`core:encoding/json` columns of the 2026-12-17 benchmark in `docs/benchmarks.md`.
The owner's rule is zero slowdown: any row that gets slower fails the guard.

## Run

From the repository root:

```sh
node tools/bench_njson/run.cjs --after=HEAD
node tools/bench_njson/run.cjs --before=HEAD --after=HEAD --allow-noisy
node tools/bench_njson/run.cjs --before=<repo dir or git ref> --after=<repo dir or git ref>
```

Without `--before`, the fixed reference commit in `record.json` is used. Without
`--after`, the working tree is used. A git ref is unpacked with `git archive`
under `build/bench_njson/trees/`. Binaries are cached under
`build/bench_njson/cache/` by tool and njson/codec content hash. All of `build/`
is git-ignored.

Exit codes:

- `0`: every row is `same` or `faster` and no allocation count or peak rose.
- `1`: at least one row is `slower`, or an allocation count or peak rose.
- `2`: a row is `not proven`, or the machine load average was over `1.5`
  without `--allow-noisy`.

The tool prints the load average and CPU frequency governor, refuses to give a
verdict (exit 2) on a load above 1.5, and pins each benchmark process to one
CPU with `taskset` on Linux.

`node tools/bench_njson/run.cjs --competitors [--onaz=<dir or git ref>]` runs the
separate competitor mode below. Use `--onaz=HEAD` or a git ref to test a committed
njson version instead of the working tree.

## Method

Each row is measured by two builds: `-o:speed -microarch:native` and the
repository release flags `-o:speed -lto:thin -min-link-libs`. The same tool
source compiles against both library versions using only public API at HEAD.

Before and after processes run interleaved in pairs; the side order alternates
each pair. The guard starts with 11 recorded pairs (after one warmup pair) and
keeps adding pairs up to 31, printed at startup, while any row's 99% paired
confidence interval contains 0 but is wider than 0.50%. The table prints
before/after minimum and median time per operation, the paired difference
interval and its width, and the row verdict:

- `faster`: the paired difference interval is below 0.
- `same`: the interval contains 0 and its total width is at most 0.50%.
- `slower`: the interval is above 0.
- `not proven`: the interval still contains 0 after the 31-pair limit.

A row that looks slower gets a second build with `-define:LAYOUT_SHIFT=1`,
which links a generated padding procedure before the tool code and changes
code alignment/link order. The row is cleared if that build is `same` or
`faster`, and confirmed `slower` if it is still slower.

Allocation count and peak bytes per row are measured by wrapping a fresh arena
in `core:mem.Tracking_Allocator` around one operation; either may not rise.
Timed rows use a pre-touched 64 MiB `mem.Arena` buffer, not a growing vmem
arena, so pages are not returned between runs and page faults do not decide
the result.

Exact user-space instructions per operation are counted with the Linux-only
ptrace single-step helper `step.c`, built on demand by `run.cjs` (never by the
Odin gate). `perf stat` is blocked on this machine, so the helper single-steps
only measured regions between `intrinsics.debug_trap` markers and runs freely
through startup/setup. Because stepping is slow, counted rows use small
generated inputs under `build/bench_njson/data/count/`; each row runs the
operation n and 2n times and takes the difference. Each binary is counted
three times in a row (address randomisation is disabled in the traced child),
and the table prints min(max); a rise is real only when the after minimum is
above the before maximum. Count caches are keyed per binary path and binary
hash, so the two sides of a self-check are counted separately. A real
instruction increase must be explained by the timing verdict: with a `same`
time it becomes `not proven`; with `faster` time it is accepted only if the
shifted build also says `faster`, otherwise `not proven`; with `slower` time
it stays a slow row. On a non-Linux host the tool prints that instruction
counting is unavailable and judges by time, allocations and peak bytes.

## Competitor mode

`node tools/bench_njson/run.cjs --competitors` compares the working-tree
`njson` build (`-o:speed -microarch:native`) against pinned stable releases:
`sonic-rs 0.5.12` (crates.io) and `yyjson 0.13.0` (GitHub tag), with versions
recorded in `record.json`. Downloads for this mode are only sonic-rs and its
own crates (into `build/bench_njson/competitors/cargo-home`) and the yyjson
release source; all downloaded sources, generated drivers and build output
stay under `build/bench_njson/competitors/`. Nothing in `lib/` refers to them.

The mode reports two tables that are never mixed:

- **CORE**: DOM parse and DOM write for the six datasets, skip/scan of
  twitter, one-field path lookup, and many small documents. Lookup uses
  `njson.cursor_find_field`, sonic-rs `get_from_slice`/`LazyValue`, and yyjson
  pointer lookup after its per-operation parse+free; the yyjson cell is marked
  "needs full parse" because yyjson has no lazy get. yyjson has no public
  skip-only scan API and is reported `n/a` there.
- **USER API**: unmarshal and marshal of `bench_config`, `nested_config`, and
  `flat_1000` against sonic-rs serde. Borrowed (`&str`) and owned (`String`)
  fields are separate rows, as are validated `from_slice` and unchecked
  `from_slice_unchecked` rows. njson always validates UTF-8 and owns strings,
  so unchecked and borrowed rows are `n/a` for njson and named as validation
  differences. yyjson has no struct API and is `n/a` for these rows.

sonic-rs is built twice with `lto = "fat"`, `codegen-units = 1`,
`opt-level = 3`: once with `RUSTFLAGS="-C target-cpu=native"` and once with
empty `RUSTFLAGS` as the portable baseline. yyjson is built with
`cc -O3 -march=native -DNDEBUG`. Its Value DOM uses sonic-rs's own internal
thread-local staging buffer; njson main column uses the normal heap allocator with real destruction each
run (njson has no public struct destroy proc, so the driver frees struct
fields with the caller allocator); the separate `njson (arena)` column uses
`mem.Arena` over a pre-touched 64 MiB buffer and is never part of the loss
verdict. yyjson uses its default allocator. DOM write and marshal timing
reuse the output buffer in all three (yyjson `yyjson_write_buf`); peak bytes
are measured with a fresh output allocation. All operations free inside the
timed operation alike, and each row's result is checked equal across
implementations with a canonical recursive DOM/struct digest. Five rotated
interleaved rounds run per implementation. The verdict compares the main njson
column with every rival round by round (99% paired interval) and lists the
rows as loses, not proven, same or wins; a win must be proven against all
rivals, and "not proven" is not a pass. The two tables follow with min/median
time, spread, MB/s, peak bytes, minor faults and check string.

The old 2026-12-17 record showed sonic-rs struct decode at 333 MB/s. In this
mode sonic-rs owned-string deserialization is compared separately from borrowed
`&str`; borrowed strings avoid per-field String allocations and are the
relevant best-supported comparison. The recorded 333 MB/s matches the
owned-string path, so that old row did not give sonic-rs its borrowed best
case; the current table reports both paths (plus unchecked UTF-8) separately.

## Fixed reference record

`record.json` names the fixed `reference_commit`. The guard always compares
with that commit, not only with the previous commit, so small losses cannot
add up over many changes. Move the reference only to a commit where every row
is `same` or `faster` and no allocation count or peak rose; never move it down.

## Fixtures

The five public datasets are fetched once into `build/bench_njson/data/` from
the pinned `cloudwego/sonic-rs` testdata URLs in `run.cjs`, with each file's
SHA-256 pinned there. The files there are already in the minified form used by
the recorded table, so their sizes match 466,906; 500,299; 2,090,234;
3,070,045; and 367 bytes. Requests are plain GETs with no user or project
details. A file that cannot be found is reported and its rows are left out;
nothing else is downloaded.

`bench_config.json` is generated locally (125,378 bytes) from the same
1,000-entry configuration as `tools/bench_encoding`. The original struct used
for the recorded `struct_unmarshal`/`struct_marshal` rows was lost with the
temporary `/tmp` harness, so the tool defines its own realistic nested config
in `fixtures.odin` and generates both it and its reversed-field variant. Other
generated fixtures are a flat array of 1,000 small records, a 10,000-key
object, many short escaped strings, and 32/128/512/1024-byte documents.

## Rows

For every dataset present (`twitter`, `citm_catalog`, `canada`, `gsoc-2018`,
`book`, `bench_config`):

- `njson.dom_parse/<dataset>`, `json.dom_parse/<dataset>`
- `njson.dom_serialize/<dataset>`, `json.dom_serialize/<dataset>`

Synthetic and targeted rows:

- `*.struct_unmarshal/nested_config`, `*.struct_marshal/nested_config`
- `*.struct_unmarshal_reversed/nested_config`
- `*.struct_unmarshal/flat_1000`, `*.struct_marshal/flat_1000`
- `*.map_unmarshal/10k_keys`
- `njson.cursor_skip/twitter`
- `*.dom_parse/escaped_strings`
- `*.dom_parse/tiny_32`, `tiny_128`, `tiny_512`, `tiny_1024` (batched per sample)

`*.` is `njson` or the `core:encoding/json` column, except where the row is
njson-specific (`cursor_skip`). Document sizes of 1 KB or less are timed in
batches calibrated to about 0.5 ms per sample.

## Files

- `main.odin`: measurement loop, row operations, allocation and count modes.
- `fixtures.odin`: config/record structs and deterministic fixture generation.
- `step.c`: Linux x86_64 ptrace single-step instruction counter (built on demand).
- `competitors.cjs` and `competitors/`: `--competitors` driver and its C/Rust/Odin worker templates.
- `run.cjs`: data fetch/pinning, builds, paired statistics, verdict, exit code.
- `record.json`: fixed reference commit and pinned competitor versions.
- `README.md`: this file.
