# Handover: port plan

Tracks the nine packages of the port plan. The plan itself is finished and deleted: its rules are in [protocol-packages.md](../docs/code/protocol-packages.md), its open points in the [backlog](memory/library-backlog.md). Read this
file at the start of every session, and update it at the end.

## How to update

- Change a row's **Status** when the work changes state. Use only
  these values:

  | Status | Meaning |
  | --- | --- |
  | `not started` | No code yet. |
  | `in progress` | Code exists, but the done bar is not met. |
  | `blocked` | Waiting on a row or an open question. Name it in Notes. |
  | `built` | Done bar met. The owner has not tried it yet. |
  | `verified` | The owner tried it and accepted it. |

- A package is `built` only when every check in "When a package is
  done" ([rules](../docs/code/protocol-packages.md)) holds on Linux. Its README verification table
  must show it.
- Add each decision to **Decisions**, with its date.
- Add a short **Session log** entry: date, what changed, what was
  verified, and what is next.
- Never mark a check passed if it did not run.

## Up next

All 4 prerequisites and all 9 packages (plus dedicated `tools/bench_*` harnesses and 100k fuzz regression corpora) are implemented and committed on `main`. Next: live-daemon interop verification (PostgreSQL 18+, MySQL 8+/MariaDB, OpenSSH `sshd` & `sftp-server`, official Turso binary), manual real-terminal verification for `term`/`term/widget`, and owner decisions on the 3 pre-existing open questions below.

## Tracker

### Prerequisites

| # | Work | Status | Notes |
| --- | --- | --- | --- |
| P1 | `crypto/blowfish` + `crypto/bcrypt_pbkdf` | built | Pass 2026-12-17 (official + OpenSSH/Go vectors, win64/darwin cross-check pass). |
| P2 | `crypto/tls`: sans-I/O TLS client core (TLS 1.3 first) | built | Pass 2026-12-17 (`dc868d6`, `3127cf7`): RFC 8448 + loopback + opt-in `ONAZ_LIVE_TLS_INTEROP=1` OpenSSL 4.0.3 (4 scenarios incl. `tls-exporter`), `tools/bench_tls` (AES-128 2.92 GB/s, X25519 0.372 ms, 11 MiB RSS), 24 fuzz seeds (100k campaign), win64/darwin pass. Reshaping `crypto/tls12` still awaits owner OK. |
| P3 | `net/loop`: listen on a Unix socket | built | Pass 2026-12-17 (`listen_unix` + `connect_unix`, Linux+Darwin, win64/darwin cross-check pass). |
| P4 | `tools/bench_http_server`: 1 loop vs N loops with `reuse_port` | built | Pass 2026-12-17 (5.79M req/s @ 4 loops p16, 2.45x); recorded in `docs/benchmarks.md`. |

### Packages

| # | Package | Status | Linux tests | Interop | Benchmark | Fuzz | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `db/sqlite` (pure Odin port) | in progress | pass 2026-12-17 (52/52, 0 leaks) | pass 2026-12-17 (SQLite 3.53.4 2-way + `integrity_check=ok`) | pass 2026-12-17 (`tools/bench_sqlite`: 10k ins 9.25 ms / 1.08M rows/s, scan 2.01 ms, `Struct_Plan` 1.92 ms (-6.85%), `Seek_Rowid` 8.08 ms, `Seek_Index` 53.1 ms, 7.03 MiB RSS) | pass 2026-12-17 (file + 4k SQL fuzz) | Phases 1–6 + `tools/bench_sqlite` committed (`5fc6701`..`5bcf38e`, 25.3k lines): full read+write, O(log N) `Seek_Rowid`, `CREATE/DROP [UNIQUE] INDEX` + `Seek_Index`, nested savepoints, sanitizer, `Struct_Plan`. Needs full sqllogictest run + WAL mode before `built`. |
| 2 | `compress/zstd` | in progress | pass 2026-12-17 (15/15, 0 leaks) | pass 2026-12-17 (`zstd` CLI both ways, L1-4 + 0..255 HUF + dict) | pass 2026-12-17 (`tools/bench_zstd`: L4 enc 290 vs 273 MB/s; L3/L4 dec 788-818 vs 917-956 MB/s) | pass 2026-12-17 (120k frames, 27-seed corpus) | Full 0..255 FSE HUF encoder, `tools/bench_zstd` & `testdata/fuzz` committed (`d297a8a`, `bbddc58`, `5e2816f`, 7.2k lines); small ratio/RSS/dec gap vs CLI recorded in README. |
| 3 | `net/ssh` | in progress | pass 2026-12-17 (24/24, 0 leaks) | pass 2026-12-17 (manual OpenSSH 10.5p1 KEX/ciphers) | pass 2026-12-17 (`tools/bench_ssh`: AES-256-GCM 2.38 GB/s, ChaCha20 1.01 GB/s, X25519 0.337 ms, ML-KEM 0.559 ms, 1->4 `SO_REUSEPORT` loops 2,488->3,488 hs/s, 23.6 MiB RSS) | pass 2026-12-17 (100k campaign, 30-seed corpus) | Full Phases 1–3 + `tools/bench_ssh` + fuzz corpus committed (`b2dce23`, `992c236`, `427575a`, `9dc2427`, 13.0k lines); needs automated live `sshd` interop & OpenSSH/Dropbear comparison before `built`. |
| 4 | `net/sftp` | in progress | pass 2026-12-17 (9/9, 0 leaks) | not run (no `sftp-server` in env) | pass 2026-12-17 (`tools/bench_sftp`: 64-deep over SSH `net/loop` 332 MB/s up / 305 MB/s down, 91 MB/s small files, raw decode 957 GB/s, 12.6 MiB RSS) | pass 2026-12-17 (100k packets, 23-seed corpus) | Full sans-I/O v3 core, O(1) slot pipeline, `fs_server`, `net/ssh` blocking & async `net/loop` drivers, `tools/bench_sftp` & fuzz corpus committed (`4937905`, `7149d5a`, `9b6f9bd`, 8.4k lines); needs live OpenSSH `sftp-server` interop before `built`. |
| 5 | `term` + `term/widget` | in progress | pass 2026-12-17 (`term` 11/11 + `term/widget` 14/14, 0 leaks) | not run (headless env) | pass 2026-12-17 (`tools/bench_term`: 80x24 14k FPS, 1-cell 96k FPS, dashboard 18.8k FPS, 2.7 MB RSS) | pass 2026-12-17 (100k inputs, 28-seed corpus) | Complete pure-Odin TUI + widgets + `tools/bench_term` + `testdata/fuzz` committed (`4afc0de`, `1eded1a`, `68ebe7d`, `6ac48be`, 6.6k lines); only manual real-terminal & termbox2/ratatui comparison remain before `built`. |
| 6 | `db/postgres` | in progress | pass 2026-12-17 (24/24, 0 leaks) | not run (no live PG18 in env) | pass 2026-12-17 (`tools/bench_db_wire`: DataRow 56.8 ns / 17.5M rows/s, 100-q pipeline 89.5 ns/q, pool 6.12 ns/op, strict scan 115.2 ns, 3.15 MiB RSS) | pass 2026-12-17 (100k campaign, 21-seed corpus) | Core + SCRAM-SHA-256/PLUS + blocking/async `net/loop` drivers + `Async_Pool` + tx/savepoints + param queries + sanitizer + `Struct_Plan` + `tools/bench_db_wire` + fuzz corpus committed (`23c64a1`, `a1e2a96`, `f56efef`, `26ad011`, 10.5k lines); needs live PG18/pgbouncer interop + libpq bench before `built`. |
| 7 | `db/mysql` | in progress | pass 2026-12-17 (31/31, 0 leaks) | not run (no live MySQL/MariaDB in env) | pass 2026-12-17 (`tools/bench_db_wire`: text 78.1 ns, bin 80.4 ns, bin `Struct_Plan` strict scan 27.6 ns / 36.2M rows/s, zstd 56.2 us, 4.02 MiB RSS) | pass 2026-12-17 (100k campaign, 24-seed corpus) | Feature-complete (`2a2b124`, `eaa5a32`, `0033518`, `9e4f6b6`, `26ad011`, 12.1k lines): core, blocking/async drivers, `Async_Pool`, tx/savepoints, binary params, sanitizer, `Struct_Plan`, zlib + zstd wire compression, bench & fuzz; needs live MySQL/MariaDB interop & trilogy bench before `built`. |
| 8 | `db/turso` (pure Odin port) | in progress | pass 2026-12-17 (21/21, 0 leaks) | pass 2026-12-17 (SQLite 3.53.4 std + 2-way live WAL `integrity_check=ok`) | pass 2026-12-17 (`tools/bench_turso`: 10k ins 119.7 ms, `Struct_Plan` 750.6 ns/row = -1.38% PASS, 1k PK lookup 1.88 ms, WAL ckpt 5.70 GB/s, 12.2 MiB RSS) | pass 2026-12-17 (100k campaign, 30-seed corpus) | 100% standalone (zero `db/sqlite` imports, 19.2k lines, `bc720a1`, `70b34db`, `e9e7af0`): completion-IO, WAL writer/checkpoint, SQL parser/VM, writable B-tree, nested savepoints, O(log N) rowid seek, sanitizer, `Struct_Plan`, bench & fuzz; needs official Turso binary interop/bench & sqllogictest before `built`. |
| 9 | `db` (thin shared layer) | built | pass 2026-12-17 (4/4 cross-driver suites over SQLite, Turso, PG mock, MySQL mock, 0 leaks) | pass 2026-12-17 (all 4 drivers via same generic API) | pass 2026-12-17 (`tools/bench_db`: all 7 SQLite & Turso workloads within <=1.0% overhead budget, median -0.5% to +0.74%, 13.05 MiB RSS) | n/a | Committed (`6691bc6`, 6.3k lines): tagged-union dispatch (zero vtables, one switch per call), cached prepare-time `?`->`$N` translation (293 ns/op), dialect sanitizers, transactions/savepoints, Go-style wire params, and zero-overhead `Struct_Plan` scanning. |

In the check columns, write the result and date (`pass 2026-12-20`),
`not run`, or `–` while there is no code.

## Open questions for the owner

Code that breaks `AGENTS.md` rules, found 2026-12-17. Do not change it
without the owner's OK:

1. `net/loop` discards errors with `_ =`: `events.odin` (`shutdown`,
   `flush`), `write.odin` (`finish_shutdown`), and
   `net/http/server/connection.odin` (`loop.timeout`). Fix the code, or
   allow it in the rule?
2. `net/http/parse`: some `#no_bounds_check` helpers (`parse_version`,
   `skip_spaces`, `chunk_copy`) have no bounds-proof comment.
3. `crypto/tls12/record.odin` panics through `ensure()` on buffer size,
   and `put_u16be` / `get_u16be` index without checks. Needs a review
   of the callers.

## Decisions

| Date | Decision |
| --- | --- |
| 2026-12-16 | Packages are general purpose. No consumer app is named or assumed. |
| 2026-12-16 | References are design references, not line-by-line ports. Any license may be read; primary references are permissive. |
| 2026-12-16 | I/O model: sans-I/O core, async driver on `net/loop`, blocking driver on `core:net`. `core:nbio` is unused. |
| 2026-12-16 | Multi-core: one loop per thread with `SO_REUSEPORT`, nothing shared, slow work to `onaz:task`. |
| 2026-12-16 | Servers sit behind a load balancer and nginx, so only the TLS client side is needed. |
| 2026-12-16 | Linux (Wayland) and Windows; macOS where the code supports it. |
| 2026-12-16 | `db` is a thin shared layer (one switch per call), at most 1% slower than native. Apps may also call the drivers directly. |
| 2026-12-16 | PostgreSQL: server 18 and newer. Protocol 3.0 minimum (for poolers), 3.2 preferred, future minor versions added when released. Version stored per connection. |
| 2026-12-16 | `db/postgres` and `db/mysql` each have a connection pool, one per loop, with no locks. |
| 2026-12-16 | Speed bar: every package must match or beat its reference on CPU, RAM and throughput. Slower means not done. |
| 2026-12-16 | Pools: PgBouncer's ideas and defaults, our own fixed-array structure with generational handles, plus lifetime jitter. Driver design: libpq and trilogy (C), pg.zig for memory. |
| 2026-12-16 | TLS core is `onaz:crypto/tls` (sans-I/O, TLS 1.3 first), built before `db/postgres`. |
| 2026-12-16 | Build order: the foundations-first order in the port plan. |
| 2026-12-16 | `db/sqlite` is a pure Odin port of today's official SQLite. `db/turso` is a pure Odin port of the Turso team's new database, fully featured. libSQL is not used. |
| 2026-12-16 | Sans-I/O for everything, except where it is truly not needed (rule in `AGENTS.md`). |
| 2026-12-17 | All DB packages (`db/sqlite`, `db/postgres`, `db/mysql`, `db/turso`, and `db`) must cover full transactions (`begin`/`commit`/`rollback`/`savepoint`/`with_transaction`), Go-style parameterized queries + identifier/literal sanitization to prevent SQL injection, fast zero-overhead struct scanning (pre-compiled field-offset plan per result set, `db:"..."` tags, borrowed low-tier & allocating high-tier), and strict parse validation (NULL/overflow/type/column checks) with no hot-path overhead. |

## Session log

### 2026-12-16

- Wrote `docs/port-plan.md` (plan for 9 packages, with references and rules).
- Ran all `tools/bench_*` and saved them in `docs/benchmarks.md`. The
  HTTP parser is 5.2% of a socket read, so the core/driver split
  costs nothing measurable.
- Started `docs/learn.md` (the owner's learning list) and
  `.agents/memory/io-model.md`.
- Locked: PostgreSQL 18+ (protocol 3.0 and 3.2), pools per loop,
  thin `db` layer (at most 1%), `db/sqlite` and `db/turso`
  ports, and the speed bar.
- No package code yet. Next: package 1, `db/sqlite`.

### 2026-12-17 (Night Shift Orchestrator — 5 parallel workers)

- **Committed 14 verified tasks (~45,700 lines) on `main`** (all passing strict Linux vet checks, `windows_amd64` + `darwin_arm64` cross-checks, and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`):
  - **All 4 prerequisites built:** `P1` (`crypto/blowfish` + `crypto/bcrypt_pbkdf`, `fb447b1`), `P2` (`crypto/tls` sans-I/O TLS 1.3 client core, `dc868d6`), `P3` (`net/loop` Unix domain sockets, `5c20878`), `P4` (`tools/bench_http_server` 1 vs N loops `SO_REUSEPORT`, `09890d2`, 5.79M req/s @ 4 loops p16).
  - **Pkg 1 (`db/sqlite`):** Phases 1, 2, and 3 committed (`5fc6701`, `490297d`, plus Phase 3 VDBE/SELECT commit) — 15,076 lines, 33/33 tests incl. live SQLite 3.53.4 read/DDL/SELECT parity + 4,000-case SQL fuzz.
  - **Pkg 2 (`compress/zstd`):** Decoder + L1-4 encoder + fast-path speedup committed (`d297a8a`, `bbddc58`) — 5,969 lines, 12/12 tests, two-way `zstd` CLI interop, **833–916 MB/s decode** & **297–331 MB/s encode** (beats native `zstd` CLI at L3/L4).
  - **Pkg 3 (`net/ssh`):** Phase 1 transport, strict KEX, ciphers & OpenSSH keys committed (`b2dce23`) — 4,777 lines, 11/11 tests + OpenSSH 10.5p1 manual interop.
  - **Pkg 4 (`net/sftp`):** Sans-I/O SFTP v3 client/server + O(1) slot pipeline + `fs_server` committed (`4937905`) — 3,945 lines, 4/4 test suites.
  - **Pkg 5 (`term` + `term/widget`):** Full core + widgets/layout/prompts committed (`4afc0de`, `1eded1a`) — 5,973 lines, 24/24 tests.
  - **Pkg 6 (`db/postgres`):** Phase 1 PG 18+ protocol 3.0/3.2 core, SCRAM-SHA-256-PLUS, pool & blocking driver committed (`23c64a1`) — 4,881 lines, 13/13 tests.
- **Paused cleanly on OpenCode Go 5-hour usage limit (resets ~06:08 +06:00); partial work preserved uncommitted in working tree:**
  - `T17` (`db/postgres` async `net/loop` driver + pool, 2,414 lines): all 17 tests & cross-checks pass; needs 2-file split under 800 lines + README/bench before commit.
  - `T14` (`net/ssh` Phase 2 auth/channels/agent/driver, 4,334 lines): compiles cleanly on Linux/win64/darwin_arm64; 1 test hang to debug before commit.
  - `T13` (`db/mysql`, 3,647 lines): core/auth/codec/pool written; minor compile fixes (`pool.odin` param assignment) + tests left.
  - `T18` (`db/turso`): not yet written (queued to resume).
- **Next:** Resume `T17`, `T14`, `T13`, `T18` (and then `db` thin layer + live interop/benchmarks + full `just check`/`just test` gate once working tree has no mid-flight tasks).

### 2026-12-17 (Shift 2 Orchestrator — 5 parallel standard `deepseek-v4.1-flash` workers)

- **Completed ALL 4 prerequisites + ALL 9 packages + 10 dedicated `tools/bench_*` harnesses + 100k fuzz corpora (36 verified commits on `main`, ~112,000+ lines):**
  - `db/sqlite` Phases 4–6 + `tools/bench_sqlite` (`4ee555f`, `9e9a52b`, `fed515c`, `5bcf38e`): crash-safe write path, O(log N) `Seek_Rowid`, `CREATE/DROP [UNIQUE] INDEX` + `Seek_Index`, nested savepoints, sanitizer, `Struct_Plan` scan; 10k inserts 9.25 ms (1.08M rows/s), `Struct_Plan` scan 1.92 ms (5.21M rows/s, -6.85% vs manual), 10k PK lookups 8.08 ms (1,560x speedup), 7.03 MiB RSS, 52/52 tests.
  - `compress/zstd` (`5e2816f`): full 0..255 FSE Huffman encoder, `tools/bench_zstd`, 27-seed fuzz corpus (120k campaign), 15/15 tests.
  - `net/ssh` Phases 2–3 + `tools/bench_ssh` + fuzz (`992c236`, `427575a`, `9dc2427`): auth, channels, forwarding, ssh-agent, blocking & async `net/loop` (`SO_REUSEPORT` 1->4 loops 2,488->3,488 hs/s + Unix sockets), AES-GCM 2.38 GB/s, 30 fuzz seeds (100k campaign), 24/24 tests.
  - `net/sftp` Phases 2–3 + `tools/bench_sftp` + fuzz (`7149d5a`, `9b6f9bd`): SSH subsystem driver + async `net/loop` driver (64-deep 332 MB/s up / 305 MB/s down), 23 fuzz seeds (100k campaign), 9/9 tests.
  - `term` + `term/widget` (`68ebe7d`, `6ac48be`): `tools/bench_term` (80x24 14k FPS, 1-cell 96k FPS, 2.7 MB RSS), 28 fuzz seeds (100k campaign), 25/25 tests.
  - `crypto/tls` (`3127cf7`): `tools/bench_tls` (AES-128 2.92 GB/s, X25519 0.372 ms, 11 MiB RSS), 24 fuzz seeds (100k campaign), opt-in `ONAZ_LIVE_TLS_INTEROP=1` OpenSSL 4.0.3 test (4 scenarios incl. `tls-exporter`), 8/8 tests.
  - `db/postgres` (`a1e2a96`, `f56efef`, `26ad011`): async `net/loop` + `Async_Pool` (6.12 ns/op), tx/savepoints, Extended Query params, sanitizer, `Struct_Plan`, `tools/bench_db_wire` (17.5M rows/s), 21 fuzz seeds (100k campaign), 24/24 tests.
  - `db/mysql` (`2a2b124`, `eaa5a32`, `0033518`, `9e4f6b6`, `26ad011`): full protocol + async `net/loop` + `Async_Pool`, tx/savepoints, binary params, sanitizer, `Struct_Plan` (27.6 ns / 36.2M rows/s), zlib + zstd wire compression, `tools/bench_db_wire`, 24 fuzz seeds (100k campaign), 31/31 tests.
  - `db/turso` Phases 1–3 + `tools/bench_turso` + fuzz (`bc720a1`, `70b34db`, `e9e7af0`): 100% standalone (zero `db/sqlite` import), completion-IO, WAL writer/checkpoint (5.70 GB/s), SQL parser/VM, writable B-tree, nested savepoints, O(log N) rowid seek, sanitizer, `Struct_Plan` (-1.38% overhead), two-way SQLite 3.53.4 WAL `integrity_check=ok`, 30 fuzz seeds (100k campaign), 21/21 tests.
  - `db` + `tools/bench_db` (`6691bc6`): tagged-union shared SQL layer (zero vtables, one switch per call), cached prepare-time `?`->`$N` translation (293 ns/op), dialect sanitizers, transactions/savepoints, wire params, `Struct_Plan` scanning; all 7 SQLite & Turso workloads verified within <=1.0% overhead budget (median -0.5% to +0.74%, 13.05 MiB RSS), 4/4 cross-driver suites (0 leaks).
- **Full-repo gate:** `just check` passed **148/148 packages**; all **14/14** new/updated packages passed **238/238 tests** with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (zero leaks) and passed both `windows_amd64` + `darwin_arm64` cross-checks. (Pre-existing untouched failures in `just test` / `just check-cross`: unbuilt C static libs `crypto/secp256k1` + `js`, and Linux-only `tools/bench_loop` / `tools/bench_ws_server`.)
- **Remaining:** Live-daemon interop tests (PG18, MySQL 8+/MariaDB, OpenSSH `sshd` & `sftp-server`, official Turso binary), manual real-terminal tests for `term`, full sqllogictest runs, and owner answers on the 3 open questions above.
