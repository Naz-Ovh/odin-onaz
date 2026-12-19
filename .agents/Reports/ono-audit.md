# Ono framework audit and next-session handoff

**2026-12-19 · `c36bad6` · `onaz:ono` · Review only.** Three DeepSeek
V4.1 Flash reviews covered features, CPU/memory costs, and tests. The lead
reviewed the main findings and ran the package checks and release benchmark.
No Ono implementation changes were made. All work items below remain open.

**Scope decision:** Native HTTPS is excluded. Do not add a TLS listener or
count its absence against Ono. Deployments requiring HTTPS can terminate TLS
upstream. IPv6, WebSocket upgrades and trusted proxy handling are separate topics.

## Start here next session

1. Read `AGENTS.md`, [Ono's public API](../../lib/ono/README.md), and
   [Odin patterns 45–51](../docs/ODIN_PATTERNS.md). Check what has
   changed since `c36bad6` in `lib/ono`, `lib/net/http/server` and `tools/bench_ono`.
2. On implementation approval, start with **P0.1: request integrity under
   allocation failure**. Reproduce the failure with a deterministic test,
   then fix it. Keep the first change independent of API expansion.
3. Recheck the benchmark harness before using throughput to accept an
   optimization. Retain the historical results below. Append new measurements
   with the commit, machine, flags and workload.
4. After each reviewed change, record the commit, tests, measurements and
   remaining risks in the progress log. This report is a backlog, not blanket
   authorization to implement every feature.

## Assessment

**6.5/10 overall** against the goal of a complete, very fast, low-memory
HTTP framework. This is an engineering judgment from the original review,
not a weighted average or a ranking against other frameworks. The largest
uncertainties are behavior under slow clients, concurrent uploads and sustained
load. The package's flat layout and file count cost it no points.

| Area | Score | Basis |
| --- | ---: | --- |
| Architecture | 8 | Typed state, precompiled chains, reusable loop-local storage |
| Routing | 8 | Good precedence and allocation behavior; wide tables unmeasured |
| Raw performance | 8 | Strong small responses; middleware and scaling warrant profiling |
| Memory efficiency | 7 | Reuse on ordinary requests; retained buffers and whole bodies |
| Developer experience | 7 | Composable handlers and extractors; binding and testing gaps |
| Middleware | 5 | Useful defaults; limited operational and session support |
| Feature completeness | 5 | Missing deferred work, resumable streams and richer inputs |
| Production readiness | 5 | Allocation failures, overload behavior and shutdown need work |
| Tests and benchmarks | 6 | Functional coverage; limited concurrency and latency evidence |

## What already works

Paths below are relative to `lib/ono/` unless otherwise indicated. Line
numbers refer to the review commit; use the named procedures after edits.

| Source | Existing contract to preserve |
| --- | --- |
| `types.odin:26–32,97–129`, `app.odin:79–426` | Typed `App(State)` and `Ctx(State)`, `Res`, `or_return`, modular routes, global/group/route middleware and precompiled chains. Scoped registration order matters. |
| `router.odin:340–461` | Segment trie, static before parameter before terminal wildcard, HEAD fallback to GET, 404/405 and Allow handling. |
| `extract.odin`, `response.odin:151–356` | Parameter, query, header, cookie and body access; typed JSON and Protobuf binding; raw and encoded responses, redirects, errors and explicit stream writes. |
| `middleware.odin`, `batteries.odin` | CORS, timing, zstd, JWT, keyed rate limiting, multipart parsing and SSE framing. Shared rate limiters require appropriate synchronization or sharding. |
| `files.odin:34–158` | Static mounts and file responses using the HTTP server's range and ETag support. |
| `server.odin:148–307` | Bodyless dispatch avoids pending body copies. Each loop reuses an arena and pending request storage. Linux supports multiple listeners through `SO_REUSEPORT`. |

Keep the common import lightweight. Preserve existing synchronous handlers.
Consider optional integrations only where they have meaningful independent
costs or dependencies. No directory split is required by this review.

## Measured baseline

Linux amd64, shared development host, one optimized loopback run. Strict
host and Windows amd64/macOS arm64 compile checks passed for Ono; **29/29
Ono tests** passed on Linux with bad-memory detection. No runtime results
were collected on Windows or macOS.

| Workload | Loops | Raw server req/s | Ono req/s |
| --- | ---: | ---: | ---: |
| GET health | 1 | 1,418,810 | 1,258,138 |
| GET user, pre-encoded JSON | 1 | 1,502,055 | 1,265,111 |
| GET user, serialize JSON | 1 | — | 612,431 |
| GET user, pre-encoded JSON + CORS + timing | 1 | — | 372,561 |
| POST user, bind JSON | 1 | — | 538,945 |
| Health, separate scaling scenario | 1 | 2,153,661 | 1,707,693 |
| Health, separate scaling scenario | 4 | 4,320,241 | 2,358,242 |

`router_match`: **79.773 ns/match, zero tracked allocations** over one
million matches cycling three paths in a 20-route table. This only measures
matching. It gives no allocation guarantee for complete HTTP requests.

The plain health and pre-encoded JSON cases delivered about 11% and 16%
less throughput than their raw counterparts. The raw user handler does
different routing work. The raw POST handler is a stub and the raw GET
does no serialization, so those rows cannot isolate framework overhead.
The CORS + timing case uses the same raw JSON handler as the simpler Ono
case. Investigate the difference with each middleware enabled separately.
The four-loop result also merits a rerun with independent load generators.

**Evidence limits:** `tools/bench_ono/workloads.odin:13–15,358–445,506–552`
uses four client threads, pipeline depth 64 and 1.5-second samples.
`main.odin:222–250,268–331` probes a response then counts body markers
during load. That method does not verify every status, frame or body.
Client and server share a process, so its high-water memory includes both.
There are no latency percentiles, repeated-run ranges or external framework
comparisons. Do not infer request latency from reciprocal throughput or
claim world leadership from this run.

## Prioritized work and acceptance criteria

### P0.1 — Prevent incomplete request dispatch

`server.odin:43–55,120–145,231–245` shows a useful contrast: request-head
resizes check errors, while `worker_on_body` appends data without checking
the result and dispatches on `last`. A failed growth could expose incomplete
data to a handler. This is a source finding; the review did not force OOM.

- Trace `worker_alloc_pending`, pool registration, `copy_pending_request`,
  `worker_on_body`, the abort callback and shutdown. Verify ownership on
  every failure path, including partial initialization and pool growth.
- Inject failures during setup, first growth, later chunks and the final
  chunk. Cover fixed-length and chunked delivery. Assert no handler receives
  a partial body, failed state cannot be reused as a successful request,
  and each resource is released exactly once.
- Follow the underlying server's error/close contract. Verify subsequent
  healthy requests, aborted uploads and shutdown with allocation tracking
  and AddressSanitizer. Keep size-limit errors distinct from allocator errors.

### P0.2 — Bound memory retained after bursts

`server.odin:43–106` creates pending slots with 4 KiB head capacity, 16
header entries and 16 KiB body capacity. Released slots stay on the free
list. Bodies above 64 KiB capacity are replaced with a fresh 16 KiB buffer.
Head storage and header capacity can retain a previous high-water mark.
The review found no separate idle pool budget. RSS impact is unmeasured.

- Measure cold start, warmed idle, peak traffic, post-burst idle and shutdown.
  Track live slots, retained capacities, allocation counts, peak bytes and
  process RSS separately. Include concurrent uploads, large headers and
  repeated bodies on either side of the 64 KiB threshold.
- Choose a per-loop retention policy from measurements. Verify bounded idle
  storage after bursts, no double-free through the ownership list, no extra
  allocation on warmed small requests and full cleanup at shutdown.

### P1 — Keep the event loop responsive

`dispatch_request` runs handlers on the loop and resets the request arena
after dispatch. `worker_on_body` buffers until the last chunk. Multipart
uses `parse_all`. Stream writers report backpressure, but Ono's handler
registration lacks a writable callback. SSE framing alone cannot resume a
stalled stream. File metadata lookup, compression and user work can delay
other connections on the same loop.

- Define ownership and a bounded lifetime for deferred responses before
  exposing async APIs. Never retain a stack `Ctx`, borrowed body or arena
  slice past dispatch. Return completions to the owning loop.
- Evaluate bounded offload for demonstrated blocking work, cancellation,
  deadlines, resumable writes and incremental upload consumers. Reuse
  `lib/net/http/server` facilities where possible.
- Test a stalled reader beside a fast client, disconnect during upload,
  timeout racing completion, queue saturation and shutdown during pending
  work. Require bounded queued bytes, one terminal outcome per request,
  ordered responses, no busy waiting and no leaked state.

### P2 — Measure and optimize hot paths

- `router.odin:340–375,436–440`: static siblings are searched linearly.
  Compare narrow/deep and wide tables at 20, 100, 1,000 and 10,000 routes.
  Include first/last hits, misses, conflicting branches, HEAD and 405.
  Preserve precedence and zero-allocation matching.
- `types.odin:97–129`, `server.odin:161–196`: inspect generated code and
  profile initialization of the context, including 1 KiB JWT scratch and
  fixed headers. Verify whether clearing costs survive optimization.
- `middleware.odin:88–97,179–207`: isolate timing, CORS, header emission
  and zstd. Measure peak bytes while original and compressed data coexist.
  Include tiny, large, compressible and incompressible responses.
- `app.odin:336–426`: distinguish startup chain duplication from request
  dispatch. Report route compilation time and bytes separately. Keep changes
  only when repeated measurements justify complexity and memory cost.

### P3–P5 — Framework backlog

| Priority | Gap | Acceptance example |
| --- | --- | --- |
| P3 | IPv6 binding, WebSocket upgrade integration, graceful draining | Test IPv4/IPv6, upgrade ownership, active streams and bounded shutdown. Inspect `server.odin:260–307,344–362` and sibling `net/ws` packages first. |
| P4 | Typed query binding, repeated values, URL-encoded forms, content-type checks and schema validation | Define missing/empty/duplicate semantics, limits and field errors. Evaluate `lib/valo` before adding validation machinery. |
| P4 | In-process handler testing, request-scoped values, route registration errors, constraints and named URL generation | Exercise middleware and errors without sockets. Preserve existing route precedence and scoped ordering. |
| P4 | Header and cookie ergonomics | Review `MAX_PARAMS = 8`, `MAX_RESP_HEADERS = 16`, failed header writes, repeated fields, multiple cookies and deletion. Define overflow behavior before increasing fixed storage. |
| P5 | Peer metadata, trusted proxies, request IDs, access logs, metrics and tracing | Document trusted inputs and verify forwarding behavior. Measure disabled and enabled overhead separately. |
| P5 | Security headers, CSRF, Basic auth, sessions, OAuth, caching, gzip/Brotli | Prioritize by application demand. Check sibling libraries and obtain approval before new dependencies. Keep optional work off the default path. |
| P5 | OpenAPI and typed clients | Revisit after route and validation contracts stabilize. Verify generated schemas against actual requests and responses. |

### P6 — Benchmark and regression requirements

Start improving measurement alongside P0. Reserve competitive comparisons
for equivalent workloads with identical response semantics.

1. Validate status, framing, order and content for every response. Track
   errors and timeouts. Test keep-alive at depths 1 and 64 as well as new
   connections. Include persistent connection correctness in the test suite.
2. Separate client and server processes for memory accounting. Warm up,
   alternate baseline and candidate runs, repeat at least five pairs and
   report median, range, CPU time, throughput, P50/P95/P99 and error rate.
3. Include slow readers, uploads, aborts, middleware stacks, mixed routes,
   one/four loops and a sustained run. Record allocator peaks, retained
   bytes after idle and RSS. Check generator saturation before judging scaling.
4. Record OS, CPU, compiler, flags, revision, fixture, concurrency, duration
   and run count. Use [the benchmark protocol](../../docs/benchmarks.md). Preserve
   regressions and inconclusive results alongside improvements.

## Reproduce and verify

From the repository root, use a writable temporary output directory.
Run benchmarks without competing builds. Run the repository gates serially.

```sh
odin test lib/ono -collection:onaz=lib -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:/tmp/ono-test
odin test lib/ono -collection:onaz=lib -sanitize:address -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:/tmp/ono-asan
odin build tools/bench_ono -collection:onaz=lib -o:speed -lto:thin -min-link-libs -out:/tmp/bench-ono
/tmp/bench-ono
just check
just test
```

The sanitizer command is a required follow-up check; this audit did not run
it for Ono. At the review revision `just check` passed 184/184. `just test`
passed 115/128 package commands; 11 failed to link `libonaz_secp256k1.a`
and two lacked `libonaz_qjs.a`. Recheck the current environment and report
new failures separately.

## Progress log

| Date | Revision | Result | Next |
| --- | --- | --- | --- |
| 2026-12-19 | `c36bad6` | Read-only audit, 29 passing tests, one release benchmark | P0.1 failure-injection tests on approval |
