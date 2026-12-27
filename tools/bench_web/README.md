# bench_web: ono vs Bun vs Go, fairly

One machine, loopback only, the same routes and byte-for-byte the same
bodies from five servers:

| server | what runs |
| --- | --- |
| `ono` | `servers/ono/` — this repository's `onaz:ono`, one process, `--loops` event loops |
| `bun` | `servers/bun/server.js` — `Bun.serve` with its `routes` table, one process per loop (`reusePort`) |
| `bun-aot` | the same `server.js`, compiled to machine code at build time with `bun build --compile --aot` (experimental in Bun 1.5) |
| `hono` | `servers/hono/server.js` — Hono on Bun, only when `hono` is already installed; otherwise printed as `skipped`. Nothing is installed for you. |
| `go` | `servers/go/` — Go `net/http` only, no dependencies (`go.mod` has none) |

Routes, identical everywhere:

- `GET /` — plain text `Hello, World!`, made by a handler in every server
- `GET /static` — the same answer; Bun serves it from a ready `Response` in
  its route table, without running JavaScript, the others run the handler
- `GET /user/:id` — JSON `{"id":"<id>","name":"user"}`, built per request
- `POST /json` — reads `{"name":string,"age":int}`, validates it (name
  1–64 chars, age 0–120, both present and correctly typed; otherwise
  `400` with body `invalid json`), answers it back as JSON
- `GET /file` — a 64 KiB body kept in memory, byte `i` is `'a' + i % 26`
- `GET /mw` — the root body behind three middlewares: request id, CORS
  (`Access-Control-Allow-Origin: *`), and a timing header
  (`Server-Timing`; ono, Bun and Go also send `X-Response-Time-Us`)
- `GET /ws` — WebSocket echo of text (and binary) messages; the load
  generator sends 125-byte text messages

## Run it

Prerequisites: Odin (`dev-2026-12+`), Python 3 (standard library only),
Bun 1.5 and Go 1.27 for those two servers. `taskset` is used when present.

```sh
# Everything, all servers, 3 rounds (the long way: estimate below):
python3 tools/bench_web/run.py

# One server, one case, quick check:
python3 tools/bench_web/run.py --servers ono --cases root --seconds 1 --rounds 1 --loops 1

# Two servers on the JSON cases, single loop, 3 rounds:
python3 tools/bench_web/run.py --servers ono,go --cases json,user --loops 1

# Full comparison, single-loop servers:
python3 tools/bench_web/run.py --loops 1
```

Options: `--servers ono,bun,bun-aot,hono,go` (subset), `--cases root,static,user,json,file,mw,ws`
(names or parts of names), `--seconds 3` (measured seconds per run; the
warm-up is always 1 second), `--rounds 3`, `--loops 1|all|<n>`.

The full default is long on purpose:
servers × cases × depths {1,16} × connections {1,16,64} × rounds runs,
each with 1 s warm-up plus `--seconds` measured. With 3 rounds, 5 servers
and `--seconds 3` that is over half an hour of load alone. Narrow it with
`--cases` and `--servers` while developing, then run the full set once.

The runner builds the Odin load generator and the ono server with
`-o:speed -lto:thin -min-link-libs` and the Go server with `go build`,
all into `build/.tmp/bench_web/`. It starts one server at a time, waits
until `GET /` answers, checks every case against the expected bytes
(including the full 64 KiB `/file` body and one WebSocket echo), then
measures. Rounds run in turns — a, b, c, a, b, c — so machine drift hits
every server alike; tables show medians and ranges over the rounds.

Server and client are pinned to different physical cores with `taskset`
when it exists; two logical CPUs of one core are never shared. With
`--loops 1` the server gets one core and the client the others. With
`--loops all` the server gets half of the cores and runs one loop for each
logical CPU of that half.
It prints the CPU model, tool versions and load average first, with a
warning when the 1-minute load average is over 1. It stops only the
processes it started itself.

After the tables comes a summary with one row for each case and server at its
best: max requests per second, CPU milliseconds per 1000 requests, p99, and
peak and idle memory. `--record <file.md>` appends it to a file, with the
machine, the versions and the settings.

Results go to stdout as one Markdown table per case, and to
`build/.tmp/bench_web/results.json` with every sample.

## The load generator

`load/` is an Odin program on `onaz:net/loop`: one or more loop threads,
HTTP/1.1 keep-alive, a fixed request repeated to the pipeline depth,
every answer checked (status, content type, expected headers, exact body
when one is given, otherwise exact body length), 1 second of warm-up
that is not counted, then one JSON line:

```json
{"requests":123,"answered":164,"errors":0,"wrong":0,"missing":0,"seconds":3.000,"req_s":456.7,"p50_us":12.3,"p95_us":34.5,"p99_us":67.8,"max_us":901.2,"connections":16,"depth":1,"loops":4}
```

Settings: `--port`, `--host`, `--connections`, `--depth` (pipeline
depth), `--loops`, `--seconds`, `--warmup-seconds`, `--method`, `--path`,
`--header` (repeatable), `--body`, `--expect-status`,
`--expect-body-length`, `--expect-body`, `--expect-content-type`,
`--expect-header` (repeatable), `--ws` with `--ws-payload-length`.

Latency is recorded per answer, from the moment its batch was sent.
`load --self-test` needs no other program: it starts a tiny HTTP and
WebSocket echo server on a loop thread of the same process and loads it
(depth 1, depth 16, and WebSocket), printing `self-test ok`.

## Reading the tables

One row is one server at one pipeline depth and connection count;
numbers are medians over the rounds, with the req/s range in brackets.

| column | meaning |
| --- | --- |
| `req/s` | checked answers per measured second (warm-up excluded) |
| `CPU us/req` | server CPU time (user + system, the server process and its children from `/proc`) from the start of the warm-up to the end, divided by all answers of that time; `n/a` when it could not be read |
| `p50/p95/p99/max us` | latency percentiles from the load generator's histogram; with pipelining an answer's latency runs from its batch's send |
| `peak KiB` | highest sampled resident memory of the server tree while it was loaded (sampled every 50 ms, so it is a sampled peak, not a kernel peak) |
| `idle KiB` | median resident memory of the server tree just before the load |
| flags | `CLIENT-BOUND` when the load generator itself ran over 85% busy on its cores (the server may have had more to give); `FAILED` when any round had wrong, missing or timed-out answers |

## What is not comparable

- **Bun with `--loops all`** is several processes sharing one port with
  `reusePort`; ono with `--loops all` is threads in one process. The CPU
  and memory columns sum the Bun processes, but idle memory and startup
  behaviour still differ by construction. `--loops 1` is the only
  like-for-like setting, and the runner's default is `--loops all`
  because that is how each server is usually deployed.
- **Go** has no framework: routing is `net/http.ServeMux` patterns, one
  goroutine per connection, `--loops` sets `GOMAXPROCS`. Its WebSocket
  echo is hand-rolled on `http.Hijacker` (the standard library has no
  server WebSocket). The timing middleware wraps the `ResponseWriter`
  to set its headers at the first write.
- **Headers beyond the checked ones differ** — `Date`, header casing and
  order, and ono's extra `X-Response-Time-Us` on `/mw`. Bodies and the
  content types of the routes are compared byte-for-byte before any
  measuring; during the load, `/file` is checked by length (its full
  bytes are checked in the correctness phase).
- **Invalid-input answers** are only required to share the `400` status
  and the body `invalid json` where the runner checks them; error pages
  for unknown routes are each framework's own and are not measured.
- Everything is **loopback, plaintext, keep-alive, one machine**. There
  is no TLS, no network, and the client shares the machine (pinned to
  other cores, but still sharing memory bandwidth and caches).
- The load generator rejects chunked answers and `Connection: close`;
  every server here is written to send a `Content-Length`.

## Files

| path | what |
| --- | --- |
| `run.py` | builds, correctness-checks, measures, samples `/proc`, prints tables, writes `results.json` |
| `load/` | the Odin load generator (`main`, `client`, `response`, `histogram`, `selftest`) |
| `servers/ono/main.odin` | the ono server |
| `servers/bun/server.js` | the `Bun.serve` server |
| `servers/hono/server.js` | the Hono-on-Bun server (skipped when `hono` is absent) |
| `servers/go/main.go`, `go.mod` | the Go standard-library server |
