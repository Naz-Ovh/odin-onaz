# bench_web: ono vs Bun vs Go, fairly

One machine, loopback only, the same routes and byte-for-byte the same
bodies from every server. Servers are compared at fair levels: a bare C
program with a bare Odin program, a low-level library with our low-level
library, a framework with ono. **ono is a framework, and it is compared
with frameworks** (and with Bun and Hono, which are frameworks too).

| level | server | what runs |
| --- | --- | --- |
| bare | `bare-c` | `servers/bare_c/main.c` — only epoll, recv and send, one loop thread per `--loops` value on `SO_REUSEPORT` listeners. Cases `root` and `static` only. |
| bare | `bare-odin` | `servers/bare_odin/main.odin` — the same program in Odin (same threads, same 16-byte scan for the end of a request head). Cases `root` and `static` only. |
| bare | `odin-loop` | `servers/odin_loop/main.odin` — the same work on `onaz:net/loop`. **Our own program of this level.** Cases `root` and `static` only. |
| library | `go` | `servers/go/` — Go `net/http` only, no dependencies (`go.mod` has none). |
| library | `uws` | `servers/uws/main.cpp` — uWebSockets, no TLS, JSON by hand. |
| library | `h2o` | `servers/h2o/main.c` — libh2o-evloop, HTTP/1 only, JSON by hand. No WebSocket: the `ws` case is reported as `not supported`. |
| library | `odin-http` | `servers/odin_http/main.odin` — `onaz:net/http/server` without ono, `onaz:net/ws/server` for `/ws`, `onaz:encoding/njson` for JSON. **Our own program of this level.** |
| framework | `ono` | `servers/ono/` — this repository's `onaz:ono`, one process, `--loops` event loops. **Our own program of this level.** |
| framework | `bun` | `servers/bun/server.js` — `Bun.serve` with its `routes` table, one process per loop (`reusePort`). |
| framework | `bun-aot` | the same `server.js`, compiled to machine code at build time with `bun build --compile --aot` (experimental in Bun 1.5). |
| framework | `hono` | `servers/hono/server.js` — Hono on Bun, only when `hono` is already installed; otherwise printed as `skipped`. Nothing is installed for you. |
| framework | `actix` | `servers/actix/` (`Cargo.toml`, `src/main.rs`) — actix-web with actix-ws, serde and mimalloc. |
| framework | `drogon` | `servers/drogon/main.cc` — Drogon `registerHandler` routes and a WebSocket controller; jsoncpp only validates `/json`. |

Routes, identical everywhere (the bare servers answer only the first two):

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
  (`Server-Timing`; ono, Bun, Go, actix, drogon, uws, h2o and odin-http also
  send `X-Response-Time-Us`)
- `GET /ws` — WebSocket echo of text (and binary) messages; the load
  generator sends 125-byte text messages (h2o has no WebSocket and is
  reported as `not supported` for this case)

Versions of the native opponents: actix-web 4.25, actix-ws 0.3, serde 1,
serde_json 1, mimalloc 0.1 (see `servers/actix/Cargo.toml`). Drogon,
uWebSockets and h2o are whatever you build into the native folder below;
the runner reports the `gcc`, `g++` and `cargo` versions it finds.

## Run it

Prerequisites: Odin (`dev-2026-12+`), Python 3 (standard library only),
Bun 1.5 and Go 1.27 for those two servers. The native servers need `gcc`
and `g++` (C and C++), and `cargo` for actix (run offline: the runner
passes `--offline` and downloads nothing). `taskset` is used when present.

The native libraries are looked for in the folder named by the
environment variable `BENCH_NATIVE` (default `build/.tmp/bench_native`),
with this layout:

```text
<BENCH_NATIVE>/
  include/                       drogon headers (drogon/drogon.h, json/)
  lib/                           libdrogon, libtrantor, libjsoncpp, libuuid (.a or .so)
  uWebSockets/src/               App.h and friends
  uWebSockets/uSockets/src/      libusockets.h and friends
  uWebSockets/uSockets/uSockets.a
  h2o/include/                   h2o.h and friends
  h2o/deps/                      picotls and quicly headers
  h2o/libh2o-evloop.a
```

A server whose compiler or library is missing is skipped with the reason
and does not fail the run. Nothing is downloaded by `run.py`. To get the
libraries, clone and build them yourself, for example:

```sh
# Drogon (needs CMake, a C++20 compiler, and OpenSSL, zlib, jsoncpp and libuuid development files):
git clone https://github.com/drogonframework/drogon.git
cmake -S drogon -B drogon/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_FLAGS="-O3 -march=native" \
  -DBUILD_SHARED_LIBS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_CTL=OFF -DBUILD_ORM=OFF
cmake --build drogon/build -j
cmake --install drogon/build --prefix "$BENCH_NATIVE"
# copy libjsoncpp.a, libuuid.a and the json/ headers there too when they are not in the system folders

# uWebSockets (plus its uSockets submodule), then build uSockets:
git clone --recursive https://github.com/uNetworking/uWebSockets.git
make -C uWebSockets/uSockets CFLAGS="-O3 -march=native -DNDEBUG -DLIBUS_NO_SSL -std=c11 -Isrc -flto"
mkdir -p "$BENCH_NATIVE/uWebSockets"
cp -r uWebSockets/src uWebSockets/uSockets "$BENCH_NATIVE/uWebSockets/"
# cp keeps uWebSockets/uSockets/uSockets.a after the make above

# h2o, evloop library only:
git clone --recursive https://github.com/h2o/h2o.git
cmake -S h2o -B h2o/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS="-O3 -march=native" -DWITH_MRUBY=OFF
cmake --build h2o/build -j --target libh2o-evloop
mkdir -p "$BENCH_NATIVE/h2o"
cp -r h2o/include h2o/deps "$BENCH_NATIVE/h2o/"
cp h2o/build/libh2o-evloop.a "$BENCH_NATIVE/h2o/"
```

Then run:

```sh
# Everything, all servers, 3 rounds (the long way: estimate below):
python3 tools/bench_web/run.py

# One server, one case, quick check:
python3 tools/bench_web/run.py --servers ono --cases root --seconds 1 --rounds 1 --loops 1

# Two servers on the JSON cases, single loop, 3 rounds:
python3 tools/bench_web/run.py --servers ono,go --cases json,user --loops 1

# Full comparison, single-loop servers:
python3 tools/bench_web/run.py --loops 1

# One level only (bare, library or framework; combine freely):
python3 tools/bench_web/run.py --level bare
python3 tools/bench_web/run.py --level library,framework --loops 1
```

Options: `--servers ono,bun,bun-aot,hono,go,actix,drogon,uws,h2o,odin-http,bare-c,bare-odin,odin-loop`
(subset), `--level bare,library,framework` (subset of levels),
`--cases root,static,user,json,file,mw,ws` (names or parts of names),
`--seconds 3` (measured seconds per run; the warm-up is always 1 second),
`--rounds 3`, `--loops 1|all|<n>`.

The full default is long on purpose:
servers × cases × depths {1,16} × connections {1,16,64} × rounds runs,
each with 1 s warm-up plus `--seconds` measured. With 3 rounds, 13 servers
and `--seconds 3` that is over half an hour of load alone (the bare servers
run 2 cases). Narrow it with `--cases`, `--servers` and `--level` while
developing, then run the full set once.

The runner builds the Odin programs with
`-o:speed -lto:thin -min-link-libs -microarch:native`, the C and C++
servers with `-O3 -march=native -flto`, and the Rust server with the
release profile (`lto = "fat"`, `codegen-units = 1`, `panic = "abort"`)
and `RUSTFLAGS=-C target-cpu=native`, all into `build/.tmp/bench_web/`.
It starts one server at a time, waits until `GET /` answers, checks every
supported case against the expected bytes (including the full 64 KiB
`/file` body and one WebSocket echo; unsupported cases are reported as
`not supported`), then measures. Rounds run in turns — a, b, c, a, b, c —
so machine drift hits every server alike; tables show medians and ranges
over the rounds.

Server and client are pinned to different physical cores with `taskset`
when it exists; two logical CPUs of one core are never shared. With
`--loops 1` the server gets one core and the client the others. With
`--loops all` the server gets half of the cores and runs one loop for each
logical CPU of that half.
It prints the CPU model, tool versions and load average first, with a
warning when the 1-minute load average is over 1. It stops only the
processes it started itself.

After the tables comes a summary with one row for each case and server at
its best: max requests per second, CPU milliseconds per 1000 requests, p99,
and peak and idle memory. The tables and the summary are grouped by level
(`bare`, `library`, `framework`), our own program of the level is in bold,
and after the summary the winner of each case is named: the winner of each
level and the overall winner. `--record <file.md>` appends the summary
(and the winners) to a file, with the machine, the versions and the
settings.

Results go to stdout as one Markdown table per case and level, and to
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
The tables are grouped by level, and our own program of each level is in
bold: **ono** (framework), **odin-http** (library) and **odin-loop**
(bare).

| column | meaning |
| --- | --- |
| `req/s` | checked answers per measured second (warm-up excluded) |
| `CPU us/req` | server CPU time (user + system, the server process and its children from `/proc`) from the start of the warm-up to the end, divided by all answers of that time; `n/a` when it could not be read |
| `p50/p95/p99/max us` | latency percentiles from the load generator's histogram; with pipelining an answer's latency runs from its batch's send |
| `peak KiB` | highest sampled resident memory of the server tree while it was loaded (sampled every 50 ms, so it is a sampled peak, not a kernel peak) |
| `idle KiB` | median resident memory of the server tree just before the load |
| flags | `CLIENT-BOUND` when the load generator itself ran over 85% busy on its cores (the server may have had more to give); `FAILED` when any round had wrong, missing or timed-out answers |

## What is not comparable

- **Levels first.** A bare program (epoll only), a low-level library and a
  framework do different amounts of work per request. Compare within a
  level; the winners list names one per level for that reason.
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
- **Actix** runs one process with `--loops` workers (the actix equivalent
  of loop threads). **Drogon** likewise sets its thread number from
  `--loops`. **uWS** and **h2o** run one event loop thread per `--loops`
  value, each with its own `SO_REUSEPORT` listener, like the Odin servers.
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
| `servers/actix/Cargo.toml`, `src/main.rs` | the Actix Web server (actix-ws, serde, mimalloc) |
| `servers/drogon/main.cc` | the Drogon server (registerHandler, WebSocketController, jsoncpp for `/json` only) |
| `servers/uws/main.cpp` | the uWebSockets server (JSON by hand, no TLS) |
| `servers/h2o/main.c` | the libh2o-evloop server (HTTP/1 only, no WebSocket) |
| `servers/odin_http/main.odin` | the `onaz:net/http/server` + `onaz:net/ws/server` + njson server |
| `servers/bare_c/main.c` | the bare C server (epoll only, `root` and `static`) |
| `servers/bare_odin/main.odin` | the bare Odin server (epoll only, `root` and `static`) |
| `servers/odin_loop/main.odin` | the bare `onaz:net/loop` server (`root` and `static`) |
