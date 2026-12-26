# Web server work on `onaz:ono` (owner, 2026-12-26)

Goal, in the owner's words (2026-12-19): a fully functional, super fast web framework, a library like Hono. Findings and acceptance criteria: [ono-audit.md](../Reports/ono-audit.md).

- Work happens on branch `web-next` in its own worktree. `main` stays untouched until the owner agrees to a merge.
- Workers: paused. The owner asked to slow down and start no more Sonnet agents (2026-12-26). Ask before starting any.
- Out of scope: HTTPS inside the server (nginx does it), HTTP/2, UI and blockchain.
- The owner sees API examples and picks one before "answer later" (T6) is built.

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

Done on `web-next`: T1, T2, T3, T4, T5, T14, the stalled upload limit from T8, and cheap zstd for small answers from T21.

Waiting for the owner:

- Hash lookup for levels with 128 or more routes (T21) is ready but not committed. The first routes of such a level cost about 7 ns more.
- T6 and T7: `ono.defer_reply`, `ono.get_blocking`, or both.

Older bugs, found and not fixed:

| Bug | Where |
| --- | --- |
| **A failed accept ends the loop for good.** Reproduced at the connection limit and when file descriptors run out | `accept_ready` in `lib/net/loop/events.odin`; `lib/ono/server.odin` ignores the result of `server_run` |
| After some errors or `Connection: close`, a client that never closes keeps its connection | `send_error_close`, `begin_shutdown` in `lib/net/http/server/connection.odin` |
| No time limit for a client that stops reading an answer | `lib/net/http/server` |
| A bad body after a finished answer gets a second answer | `reject_request` in `lib/net/http/server/connection.odin` |
| `query_all` can return corrupted rows | `_conn_pump_to_ready` in `lib/db/postgres/driver_blocking.odin` |
| The upload buffer may be freed twice when a send fails (not confirmed) | `examples/db_api/handlers.odin` |
| `test_race_picks_fast_address_over_blackhole` fails about 2 times in 30, cause unknown | `lib/net/dial` |

Still to check: the 0% speed rule on an idle PC (timing was too noisy), and the full `just test`.
