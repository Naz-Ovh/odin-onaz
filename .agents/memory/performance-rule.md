# Performance rule (owner, 2026-12-25)

The level is decided by the API layer, not by the package. Most packages have both.

| Layer | Examples | Allowed slowdown |
| --- | --- | --- |
| Low-level: the engine | `njson` cursor, scanner, DOM parser and writer; RLP and ABI codecs; hashing and crypto; `jsonrpc` framing; RPC decoding; protocol and database cores; `ui` primitives | **None (0%)** |
| Higher-level: the elegant, easy API for users | `njson.marshal()` and `njson.unmarshal()`; `client`; `wallet`; `wallet_calls` | Aim for 0%. At most 1% in TOTAL, never per change |

- A higher-level API may lose up to 1% only in its own layer. The engine it calls stays at 0%.
- Speed records in `docs/benchmarks.md` are kept, also for higher-level rows such as `struct_marshal`: use the 1% only when there is no other way, and tell the owner.
- The rule covers every change: bug fixes, safety checks, refactors and cleanups. It covers time, CPU, allocations and peak memory.
- Why: 1% per change adds up. Many small losses become a big one.
- Compare with a fixed reference commit, not only the previous commit. Move the reference only when nothing got slower.
- Never remove a safety check to win speed. Win the time back elsewhere in the same path, or ask the owner.
- Noise is not an excuse. Use paired, interleaved runs and exact instruction counts. "Not proven" is not a pass.
- If no benchmark covers the changed code, add one before the change. T12 (`85edc44`) was accepted under a wrong 1% allowance, and its type parser got an extra scan that no benchmark covered.
- When unsure which level applies, use 0%.

## Splitting a hot file can cost speed (measured 2026-12-26)

Release builds (`-lto:thin`) compile every file on its own. Moving code to another
file, with no other change, made `njson` struct decoding 6% slower. Joining the
file again won it back. So: after a split of a hot file, run
`node tools/bench_njson/run.cjs` (or the bench of that package) in the release
build, not only step counts of a plain `-o:speed` build.
