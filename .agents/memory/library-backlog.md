# Onaz library backlog

Saved 2026-12-20 after reviewing [Rattle libraries](https://github.com/johnpyp/rattle-libs/tree/e5e4f1ad5a638eefd3b581063ae24d91573d05be/lib).
Use Rattle as a design reference for native Odin implementations.
These are candidates for future work. Implementation and external dependencies still require approval.

**P0** foundational · **P1** high practical value · **P2** later expansion · **P3** specialized.
Dependencies and complexity are preliminary. A dash means no specific Onaz prerequisite identified.

## New packages

| Priority | Package | Purpose | Proposed dependencies | Complexity |
|---|---|---|---|---|
| P0 | `net/hpack` | HTTP/2 header compression with bounded tables | — | Medium |
| P0 | `net/http2` | Multiplexed streams, flow control and cancellation | `net/hpack` | High |
| P0 | `encoding/jsonschema` | Compile and validate JSON Schema Draft 2020-12 with offline references | `encoding/njson` | High |
| P1 | `gfx/svg` | Parse and rasterize static SVG, starting with icons | `gfx/canvas` | High |
| P1 | `db/query` | Compose dynamic SQL with bound parameters | `db` | Medium |
| P1 | `platform/watch` | Native filesystem change notifications | OS backends | Medium |
| P1 | `text/search` | Streaming text search with bounded context and reusable buffers | — | Medium |
| P1 | `platform/process` | Subprocesses, pipes, deadlines and cancellation | OS backends | Medium |
| P1 | `net/grpc` | Unary and streaming RPC | `net/http2`, `encoding/protobuf` | High |
| P1 | `text/charset` | Stream conversions between Unicode and legacy character encodings | — | Medium |
| P1 | `text/highlights` | Incremental syntax highlighting | — | High |
| P1 | `valo/schema_export` | Export compatible Valo rules as JSON Schema | `valo`, `encoding/jsonschema` | Medium |
| P2 | `text/collation` | Unicode-aware sorting and reusable sort keys | `text/unicode_norm` | High |
| P2 | `encoding/flatbuffers` | Read binary tables without copying | — | High |
| P2 | `otel` | Export OpenTelemetry traces, metrics and logs | `net/http`, `encoding/protobuf` | High |
| P2 | `text/ndiff` | Parse patches and align changes side by side | `core:diff` | Medium |
| P2 | `text/nregex` | Bounded-memory regex engine, conditional on benchmarks against `core:text/regex` | — | Very high |
| P2 | `math/constraint` | Incremental Cassowary constraint solver | — | High |
| P3 | `text/emoji` | Emoji shortcodes and completion | — | Low |
| P3 | `text/latex` | Render mathematical formulas | `gfx/canvas`, `gfx/text` | Very high |
| P3 | `text/mermaid` | Parse and render diagrams | `gfx/canvas`, `gfx/text` | Very high |

## Extensions to existing packages

| Priority | Package | Addition | Proposed dependencies | Complexity |
|---|---|---|---|---|
| P0 | `net/http` | HTTP/2 integration, automatic ALPN negotiation and explicit protocol selection | `net/http2`, `crypto/tls` | High |
| P1 | `encoding/protobuf` | Parse `.proto` files and generate Odin bindings | — | High |
| P1 | `text/glob` | Recursive traversal with ignore rules and file-type filters | Filesystem driver | Medium |
| P1 | `net/mcp` | Validate tool arguments against supplied schemas | `encoding/jsonschema` | Low |
| P1 | `sdk/*` | Structured output schemas for AI SDKs | `encoding/jsonschema` | Medium |
| P1 | `gfx/image` | Additional raster and animated image formats | `nimage/*` | High |
| P2 | `net/ws` | WebSocket over HTTP/2 | `net/http2` | Medium |
| P2 | `text/markdown` | Syntax highlighting and graphical rendering | `text/highlights`, `gfx/*` | High |
| P2 | `term` | Sanitize control characters and truncate by display width | — | Low |
| P2 | `gfx/text` | Unicode word and sentence segmentation | Unicode tables | Medium |
| P2 | `compress/*` | Fill demonstrated gaps in streaming codec support | — | High |
| P2 | `i18n` | Localized date, time and number formatting | Unicode locale data | High |
| P2 | `cron` | Time-zone-aware scheduling | Time-zone data | Medium |
| P3 | `platform/linux/dbus` | Broader service and object support | — | Medium |

## Open points from the old plans

Checked against the code on 2026-12-28, when the five old plans were deleted (`port-plan.md`, `ecosystem-plan.md`, `next-wave-plan.md`, `let-ai-learn.md`, `ui-next-handover.md`; read them in the git history before `6ef41a3`). None of it is started, and each needs the owner's yes. The lasting rules of the port plan are in [protocol-packages.md](../../docs/code/protocol-packages.md).

| Package | Not built yet | Not checked yet |
|---|---|---|
| `db/sqlite` | WAL commit mode, triggers, views, FTS5, R-tree, window functions, JSON functions, ANALYZE, upsert, INSERT...SELECT, RETURNING, column constraints on write | sqllogictest |
| `db/turso` | Rollback journal, MVCC writes, async disk backends (io_uring and others), encryption at rest, Change Data Capture, vector search, extensions and virtual tables, FTS, JSON functions, window functions, CTEs, views and triggers, PRAGMAs and full compatibility | sqllogictest, Turso's own test suites |
| `db/postgres` | — | Live PostgreSQL 18+ and pgbouncer; speed against libpq and pg.zig |
| `db/mysql` | — | Live MySQL and MariaDB; speed against trilogy and mariadb-connector-c |
| `compress/zstd` | Encoder levels above 4 | — |
| `net/ssh` | Host-based login, OpenSSH certificates, agent client and forwarding, X11 and tun forwarding, PEM and PKCS#8 keys, zlib, old ciphers (off by default) | Live `sshd` and OpenSSH client; speed against OpenSSH or Dropbear |
| `net/sftp` | — | OpenSSH `sftp-server` and `sftp` client |
| `term` | Windows console, kitty images | Real terminals |
| `nimage/webp` | Lossy encoding | — |
| `cache` (new) | S3-FIFO or W-TinyLFU cache | — |
| `compress/ndeflate` (new) | Own deflate | — |
| `text/nhtml` (new) | HTML parser | — |
| `encoding/ncbor` (new) | CBOR; `crypto/webauthn` reads CBOR with its own helper today | — |

| Docs | Open |
|---|---|
| Change list | There is no `CHANGELOG.md` |
| `CLAUDE.md` | No pointer to `AGENTS.md` in the repository root |
| `docs/gui-plan.md` | Still names a design file of another repository |
| Publishing | Context7, Software Heritage and links from outside. Public actions: only with the owner's yes |

## Suggested order

| Round | Scope |
|---|---|
| R1 | HPACK → HTTP/2 → HTTP client integration |
| R2 | JSON Schema → optional Valo exporter, MCP and AI SDK integration |
| R3 | SVG and raster image extensions |
| R4 | SQL query builder |
| R5 | Filesystem notifications and process management |
| R6 | Streaming search, directory traversal and character conversion |
| R7 | Protobuf code generation and gRPC |
| R8 | Syntax highlighting, patch handling, Markdown and terminal text |
| R9 | Collation, segmentation, localization and time-zone scheduling |
| R10 | FlatBuffers, OpenTelemetry, WebSocket over HTTP/2 and compression gaps |
| R11 | Constraint solver and regex benchmark decision |
| R12 | Emoji, math rendering, diagrams and D-Bus extensions |

## Decisions to preserve

- **SQL:** [`db`](../../lib/db/README.md) already supports SQLite, Turso, PostgreSQL and MySQL, including binding, placeholder translation, transactions and result mapping. `db/query` is an optional builder for composing statements. Reuse existing execution and binding.
- **Validation:** Keep [`valo`](../../lib/valo/README.md) independent for Odin-defined validation, transformation and typed binding. `encoding/jsonschema` handles external schemas shared across languages. Compile once, enforce resource limits and resolve references offline. The optional exporter must flag rules it cannot represent, including transformations such as `.Trim`.
- **Names:** Prefer distinct package names and follow the [core collision convention](naming.md). `encoding/codec` already declares `codec` for serialization helpers. `net/ws/codec` declares `ws_codec` for WebSocket framing, masking, fragmentation, compression and control events. Neither converts character sets. Use `text/charset`, `text/ndiff`, `text/nregex` and `valo/schema_export`. Recheck names before implementation.
- **HTTP:** Preserve HTTP/1.1. HPACK compresses HTTP/2 headers only. Keep the protocol core independent of transport. Compare both protocols on segmented downloads before changing download defaults.
- **Resources:** Use bounded buffers, explicit allocators and sans-I/O cores. Use native filesystem events instead of snapshot polling. Measure memory and benchmark speedups before adding SIMD or alternative implementations. Follow the repository's `just check` and `just test` gates.
