# Web server work on `onaz:ono` (owner, 2026-12-26)

Goal, in the owner's words (2026-12-19): a fully functional, super fast web framework, a library like Hono. Findings and acceptance criteria: [ono-audit.md](../Reports/ono-audit.md).

- Owner, 2026-12-27: work goes to `main` directly, there is no other branch. Each part is committed on `main` after its review and checks; unfinished parts stay in their workers' worktrees. `web-next` was merged as `ceb8ea1`. Never push.
- Owner, 2026-12-27: `lib/encoding/njson` is tuned and stays as it is. Web server work does not edit it.
- Owner, 2026-12-27, folders of `lib/ono`: the path says what a thing is, and no `helpers` folder. Packages: `ono/router`, `ono/request`, `ono/middleware` and `ono/middleware/<name>` for each large middleware; OpenAPI counts as one. Settings are written `middleware.Cors{...}` through the root file `ono/middleware/middleware.odin`, procedures as `session.get(c, ...)`. Only the new names exist. No `mw_*` files stay in `lib/ono`: small middleware is one file each in `ono/middleware/`, and a run procedure gets the context type and `next` as compile-time parameters, so it needs no import of `ono`. The handler side stays as it is: `c.path`, `ono.param(c, ...)`, `c.request`.
- Workers (owner, 2026-12-28): Muse Ember 1.1 through opencode, and Codex with GPT-6.1 Terra for the harder work. Terra runs at
  medium effort, at high for the hardest work only, never above. Claude workers only when the owner says so.
  Tests never run for everything after a change (owner, 2026-12-28): only the tests of the edited package while working, and
  never `just test-changed` or `just test` unless the owner asks for it (owner, 2026-12-28). `just check` is fine at any time. The lead picks the model for each task, reviews every change and makes the commits.
- Out of scope: HTTPS inside the server (nginx does it), HTTP/2, UI and blockchain.
- "Answer later" gets both forms, as agreed with the owner: `ono.defer_reply` and `ono.get_blocking`.

## Agreed list of 12 (owner, 2026-12-27)

Hono version 5 is the model. Fix the accept bug first (see "Older bugs"), then build in this order. One commit per feature, nothing slower than before.

| # | Feature | Contents |
| --- | --- | --- |
| 1 | Full routing | `all`, `on` (any method, many paths), optional `:type?`, rules like `:id{[0-9]+}`, `*` in the middle, host routing, named routes, request values, `some` / `every` / `except`, group middleware also for unmatched paths, faster route lookup |
| 2 | Middleware: protection | Settings form, faster core, real client address behind nginx; CORS, security headers, CSRF, IP filter, rate limit, body limit per route |
| 3 | Middleware: login | Basic, Bearer / API key, JWT / JWK, sessions |
| 4 | Middleware: speed and logs | Compression (gzip, zstd), ETag, response cache, idempotency, URL rules, request ID, access log, metrics, Server-Timing |
| 5 | Graceful stop | Finish running requests within a time limit (T13) |
| 6 | Input and validation | Repeated query values, forms, uploads in pieces, `valo` with an error for each field (T11, T16) |
| 7 | Slow work without blocking | Late answers, blocking work on threads, Timeout middleware, cancelling, Redis stores for sessions and idempotency (T6 to T9) |
| 8 | Live streams | Long-lived text and SSE streams (T10) |
| 9 | WebSocket | On the same port (T12) |
| 10 | Proxy and mount | Forward to another server, one app inside another |
| 11 | HTML pages | Safe templates, layouts, language detection with `i18n` |
| 12 | Tests and API docs | Handlers without a network (T18), route list, OpenAPI from `valo` rules |

- **Settings form:** `ono.use(&app, my_middleware, ono.Cors_Config{...})`. A small test of a union of procedures and settings structs compiled and ran. Every built-in middleware also takes a `skip` rule. Settings are checked and fixed headers prepared once at startup. Unused middleware costs nothing.
- **Known cost to remove:** the audit measured 1,265,111 requests per second for one route and 372,561 with CORS and timing.
- **Route lookup for number 1:** routes without parameters through one hash of method and path; the others through a compressed prefix tree without recursion. Keep today's order of precedence. This replaces the uncommitted hash change for wide levels unless measuring says otherwise.
- **Router from `matchit`'s ideas (owner, 2026-12-27):** read the source of the Rust router [`matchit`](https://github.com/ibraheemdev/matchit) to learn how it gets its speed, then write our own implementation with our own data layout. Do not copy or translate its code. Make it better where measuring proves it. The owner wants their licenses honored in any case: the commit that adds the router also adds a credit line in `lib/ono/README.md` and both full license texts, MIT (Ibraheem Ahmed) and BSD-3-Clause (Julien Schmidt, `httprouter`). Its README reports about 19 ns per lookup with 130 routes; for a comparison, write our own list of 130 routes from the public GitHub REST API paths.
- **The owner is asleep during the first run (2026-12-27, from 06:36):** make small design choices alone, inside the limits above, and list them in the report. Leave out anything that needs approval and go on with the next part.

## Earlier rounds

| Round | Tasks |
| --- | --- |
| 1 Safe base | T1 benchmark, T2 incomplete uploads, T3 memory after bursts, T4 database timeouts, T5 name lookup memory |
| 2 Answer later | T6 deferred replies, T7 blocking work on threads, T8 deadlines and cancellation, T9 Postgres example |
| 3 Live | T10 event streams, T11 uploads in pieces, T12 WebSocket on the same port |
| 4 Behind nginx | T13 finish requests before stopping, T14 IPv6 and Unix sockets, T15 client address, request IDs, access log, metrics |
| 5 Everyday | T16 query, forms and `valo`, T17 request values, route rules, named routes, T18 handler tests without a network, T19 sessions, CSRF, Basic auth, security headers, T20 gzip and response cache |
| 6 Speed | T21 middleware, context setup, header limit, wide route tables, T22 comparison with other frameworks |

Known trap for T12: the HTTP server and the WebSocket hub both store their own pointer in `Loop.user_data` (`lib/net/http/server/connection.odin`, `lib/net/ws/server/hub.odin`).

## State on 2026-12-26

Done: T1, T2, T3, T4, T5, T14, the stalled upload limit from T8, and cheap zstd for small answers from T21.

Not committed: hash lookup for levels with 128 or more routes (T21). The first routes of such a level cost about 7 ns more, so number 1 looks for a better way.

Older bugs, found and not fixed. Only the first one is approved:

| Bug | Where |
| --- | --- |
| **A failed accept ends the loop for good.** Fix approved, comes before number 1. Reproduced at the connection limit and when file descriptors run out | `accept_ready` in `lib/net/loop/events.odin`; `lib/ono/server.odin` ignores the result of `server_run` |
| After some errors or `Connection: close`, a client that never closes keeps its connection | `send_error_close`, `begin_shutdown` in `lib/net/http/server/connection.odin` |
| No time limit for a client that stops reading an answer | `lib/net/http/server` |
| A bad body after a finished answer gets a second answer | `reject_request` in `lib/net/http/server/connection.odin` |
| `query_all` can return corrupted rows | `_conn_pump_to_ready` in `lib/db/postgres/driver_blocking.odin` |
| The upload buffer may be freed twice when a send fails (not confirmed) | `examples/db_api/handlers.odin` |
| `test_race_picks_fast_address_over_blackhole` fails about 2 times in 30, cause unknown | `lib/net/dial` |

Still to check: the 0% speed rule on an idle PC (timing was too noisy), and the full `just test`.

## Open speed work (2026-12-28, waits for the owner's go)

One-core numbers: `docs/benchmarks.md`, section "web servers compared, one core". `ono` is first of the frameworks in all seven cases. What is left:

1. **JSON in `ono`: done.** One plan cache per loop, 16 shards picked by typeid (`lib/ono/json_cache.odin`): `/json` 0.60 M to 1.04 M, `/user/:id` 1.00 M to 1.63 M requests/s. njson was not touched. Still ahead of us: uWebSockets 1.38 M (JSON written by hand) and `odin-http` 1.11 M for `/json`, `odin-http` 1.95 M for `/user/:id`.
2. **64 KB file:** `ono` 84,932, `odin-http` 89,717, uWebSockets 90,504 requests/s.
3. **All-loops comparison:** stopped by the owner, run it next time: `python3 tools/bench_web/run.py --loops all --seconds 3 --rounds 3` with `BENCH_NATIVE` set. It takes about two hours on a quiet PC.
