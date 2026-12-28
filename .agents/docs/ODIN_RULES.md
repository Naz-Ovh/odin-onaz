# Odin Engineering Rules — Detailed Reference

Project targets: **correct data first** (no lost or corrupt bytes), **0% idle CPU**, **a fixed, measured RAM ceiling**, Linux (Wayland) and Windows; macOS where the code supports it, and an **OS-agnostic core** with one native backend per OS.
Toolchain: **Odin `dev-2026-12`+** (`/usr/local/Odin`).
This file expands the "Odin Coding Rules - Mandatory for Agents" section of [`AGENTS.md`](../../AGENTS.md), in the same order and with the same titles. The short rules there are the contract; this file is the why and how for the Onaz Odin library collection (protocols, parsers, codecs, database engines and UI).

**Performance baseline for new libraries and hot-path changes.** Before choosing a layout or algorithm, identify the common operation, the largest supported workload and the limiting resource. Set a measurable target against the current implementation or a comparable reference. Protect the result with the acceptance checks in §16. Use the [worked examples](ODIN_PATTERNS.md#performance-baseline) to select relevant tests.

---

## 1. Data Before Speed

Data is only useful if every byte lands at the right offset. Speed rules apply to the network, disk, parser and scheduling hot paths — never at the expense of a range, an offset, or a flushed file.

- For whole-file state replacement, write a unique temporary file in the destination directory, verify the full write, sync, close and atomically replace the destination. Follow the platform's durability requirements, including directory sync where required. Preserve the old file on pre-commit failure; report any uncertainty after replacement. See [pattern 14](ODIN_PATTERNS.md). Transactional stores follow their journal and recovery protocol.
- Validate state when it is loaded, before trusting it: magic, lengths, offsets, overlaps, and that every range ends inside the file. A corrupt state header is an error the caller handles (for example by re-checking the ranges), never a length to allocate by (pattern 13).
- Treat every size from the network as untrusted: length fields, range headers, redirect targets, chunk extensions, IPC frame lengths. Check arithmetic with the overflowing helpers (pattern 4) and bounds-check before indexing or slicing. A cast is allowed only after a range check proves it cannot truncate — never a silent `int(big_u64)`.
- Never discard an error in network, parser, storage or filesystem code. Propagate or handle it explicitly. Preserve partial progress and the primary failure when cleanup also fails. Report cleanup failures through the owning API or its diagnostics. Never return success simply because the failure happened during cleanup.
- **Validate at the boundary, then reuse the proof.** Check untrusted sizes, offsets and format constraints where they enter the system. Pass a validated slice or normalized value into the hot path. When a fact holds for a whole batch, establish it before the loop instead of retesting it per byte, item or layer. Prefer fixed sizes and compile-time constraints where the format permits.
- Recheck only what can change. A new chunk, resize, callback or ownership transfer can invalidate a previous bound or lifetime. Keep checks for genuinely new results, including each fallible allocation, I/O completion and required flush. Debug assertions may document proven internal invariants; release builds must handle invalid input and real failures.
- Open once. Check the file size and enforce the byte limit **during** the read: a file may grow after inspection. Reject excess data, premature EOF on exact reads and malformed internal lengths. Release partial output and wipe sensitive storage first.
- A capacity limit must have a defined outcome: report overflow, apply backpressure or use a lossless fallback. Never dispatch a partial request, publish an incomplete record or silently clip input to satisfy a limit. Test the last accepted byte and the first rejected one.
- Secrets: never copy a secret by value (`k := key` is a real copy that is never wiped); index the original instead. Wipe with `mem.zero_explicit`, never `mem.zero`, which the compiler may remove. Compare MACs with `crypto.compare_constant_time`, and validate KDF cost parameters before running the KDF. Evidence: 7537f2d (`secret_of` in `crypto/bip32/bip32.odin`), `valid_params` in `crypto/vault/blob.odin`, `keystore_decrypt` in `crypto/vault/keystore.odin`.

## 2. Core / Backend Isolation

Core packages hold everything that is the same on every OS. Backend packages hold everything that is not.

- **Core:** protocols, parsers, codecs, database engines and the UI model: engine state (per-connection state, byte ranges, connection state machines), protocol parsing, retry policy, settings and list models, command handling, IPC message types and framing. Core code can be tested with no OS at all: feed it ranges, bytes and events, and check the state it returns.
- Core packages contain no `foreign` imports, no OS API calls, no `_linux.odin` / `_windows.odin` files and no `when ODIN_OS` branches. Odin's portable standard library is allowed: `core:os`, `core:time`, `core:mem`, `core:net`, `core:container/*`, and so on.
- **Backends:** one backend per OS and subsystem. Windows: Win32 windows, the message loop, IOCP, named pipes or sockets for IPC, OS TLS. Linux: `epoll`, Wayland windows, sockets for IPC. macOS: check the actual subsystem, for example `lib/platform/*_darwin.odin`, before assuming support or adding a stub.
- A backend imports the core; the core never imports or calls a backend. Backends never import or call each other, even when they do similar things. Adding an OS means adding one backend package and one entry-point file; the core does not change.
- Programs with more than one process use this split too: a resident service process and an on-demand UI process are two backend entry points over the same core service. Which process runs is decided in the backend entry point, not in the core.

## 3. Sans-I/O by Default

The protocol core takes bytes in and gives bytes and events out. It does the thinking; thin drivers do the I/O.

- A sans-I/O core has no socket, thread, clock or file access. Input is bytes plus events (data received, timer fired, connection closed); output is bytes to send, bytes to write at an offset, events, and the next deadline.
- Time comes in as a value (a `time.Tick` or a number passed by the driver), never from a clock call inside the core. This keeps tests deterministic.
- Thin drivers (one per backend) own sockets, files, threads and timers. They feed the core and perform exactly what it returns.
- Apply it to protocols, parsers, codecs and state machines. Skip it only where it is truly not needed, for example a one-shot tool or a pure in-memory transform with no I/O to separate.

## 4. Zero-Cost Platform Boundary

The backend is chosen by the compiler, and work crosses the boundary in big pieces.

- Select the backend at compile time: OS file suffixes (`_linux.odin`, `_windows.odin`) or top-of-file `#+build` tags in backend packages and in the entry point (pattern 10). A build for one OS contains no code for another. Never select the platform through a struct of procedure pointers or a runtime check.
- The backend owns the event loop. It translates OS events into core events, calls the core handler once per batch, then performs the file, socket and window work the core asked for in its result.
- The core never calls back into the backend. When it needs OS work, it returns that work in its result (bytes to write at an offset, a frame to read, a window to show).
- Batch socket events, buffered file writes and frame presentation. Bound work per turn so other connections and deadlines make progress. Preserve message boundaries and account for partial completion.
- Profile before batching writes. Gather small writes when ordering, backpressure, flush errors and latency are preserved (patterns 35–36). Cache a formatted HTTP date for its second if useful; use a fresh monotonic time for deadlines. Never apply second-level rounding to an arbitrary clock.

## 5. Zero Idle Cost & RAM Ceiling

A resident process (a service or daemon) lives for days and must cost nothing while idle. Give it a fixed RSS ceiling and measure against it.

- Measure cold idle, first use, steady load, peak concurrency and idle after a burst. Record workload, interval, platform and metric: e.g. Windows working set or Linux RSS and `Private_Dirty` from `/proc/<pid>/smaps_rollup`. Separate process residency, reserved capacity and allocator-tracked live bytes. Include stack and inline buffers when comparing designs.
- Release work state when its lifetime ends. For reusable pools, queues and caches, specify maximum entries **and** retained bytes, at-cap behavior and reclamation point. Count all workers and in-flight requests. Clearing a list can retain its full capacity. Verify reuse and post-burst retention separately (patterns 22, 39, 49).
- Running work is the exception: active tasks live in the process until finished, and their durable state is on disk, so resume works after any restart.
- Block on OS events — IOCP and the message loop on Windows, `epoll` on Linux (patterns 8 and 9). A thread posts a wakeup instead of anyone polling. Never poll, sleep-loop, or keep a timer alive just to check for work.
- On close, finish or cancel outstanding work, wait for users of the storage, release descriptors and destroy session arenas. Measure reclamation; allocator frees alone cannot prove an RSS decrease.
- Keep idle connection state small. Allocate optional buffers on first need when measurements justify it. Check first-use failures and account for activation latency and memory. Prefer shared scratch only when outstanding views cannot overlap its next use.

## 6. Native Per-OS Features

Each OS is used the way that OS wants to be used, inside its backend only.

- Windows first and fast: Win32 windows, IOCP for socket and file completions, the built-in TLS (Schannel) and fonts where they serve. Prefer the bindings in `core:sys/windows` when they exist; verify them locally (section 18).
- Linux is **Wayland only** for windows: never X11 code, fallbacks or bindings. Network and file waiting is `epoll`.
- Keep macOS-specific work inside its native backend. Cross-compilation checks types; runtime and performance claims require execution on the target.
- Never add GTK, Qt, SDL, Electron or WebView. Never bundle one OS's libraries onto another.

## 7. No Distro Assumptions

Linux code must run on any desktop distro, not just the developer's.

- Load only libraries every desktop distro ships, lazily with `core:dynlib` when the feature first needs them (pattern 12) — for example `libwayland-client.so.0` in the Linux window backend. Nothing is loaded at start-up for a window or feature that may never open.
- Never rely on distro packages, hard-coded distro paths, or a package manager at runtime. If a load fails, return the error: the feature that needed the library reports it, and work that does not need it continues.
- Build tools and scripts must run on all three hosts. Judge any library on what it pulls in on Windows, Linux and macOS before asking for it (the dependency rule in `AGENTS.md` still applies).

## 8. Explicit Allocators & Arenas

Memory is grouped by how long it lives, so whole groups can be released at once.

- Typical lifetimes: process (listening sockets), per-request (state loaded to answer one call), per-event batch (scratch), per-session (receive buffers and connection records), per-window-process (everything, until the last window closes).
- Group lifetimes with `core:mem/virtual` arenas. Only applications owning the frame or event loop may use `context.temp_allocator` and call `free_all(context.temp_allocator)` at the end of each batch or frame. Move retained data to longer-lived storage before resetting scratch.
- Accept `allocator := context.allocator` or use the explicitly supplied owner’s allocator. Pair acquisition with immediate cleanup. For ownership transfer, keep rollback armed until the receiver has accepted the complete value. Preserve the original allocation base, size and allocator, including its data pointer.
- Check allocation, append counts and resize errors before publishing state. On failure release the new partial result, preserve any previous valid value and report the error. Test failure at each growth or transfer boundary. See patterns 18–26 and 46.
- Library code never uses `context.temp_allocator`. A library cannot control the caller's reset schedule. Use bounded stack scratch, caller-allocator scratch freed by `defer`, or storage the object owns. See `lib/net/http/temp_allocator_test.odin`: the test harness tracks temporary allocations across repeated calls and restores the previous allocator before inspecting results.
- `defer` runs at the end of its block, not of the procedure. Memory that must outlive a block is owned by a struct and released once at procedure scope. Evidence: c00ed02, a use-after-free crash where a block-scoped `defer` freed the pools before they were bound; `A11y_Pools` in `playground/snapshot_frame.odin` now owns them.
- Reuse fixed I/O buffers (pattern 5). Avoid a heap allocation per packet, token or row. Offer caller storage or a streaming path where full materialization would exceed the budget. Count intermediate copies, growth overlap and decoder scratch in peak memory. A caller-buffer API must disclose any internal scratch allocation.
- Under `when ODIN_DEBUG`, initialize `mem.Tracking_Allocator` with a longer-lived backing allocator. Pass it explicitly to the tested owner. Stop and join all users, destroy their resources, restore any replaced context allocator, then inspect leaks and bad frees before destroying the tracker. Keep reporting allocations outside the tracker under inspection. See pattern 3 and `lib/net/loop/loop_test.odin` (`test_lazy_buffers_and_accounting`).

## 9. Modern 2026 Odin Only

Target `odin dev-2026-12+` and current idioms only. No legacy APIs, no deprecated tags.

- Use the new `core:os`: pass an explicit allocator to allocating calls and handle `os.Error`. `os.write_at` returns a count and reports short writes as errors. Never import `core:os/old` or assume legacy `(data, bool)` signatures.
- Use `#+build`, `#+private` and `#+vet` tags; never `//+`.
- Ban `do` and `using` statements and parameters. `using` on struct fields only.

## 10. Data-Oriented Flat Layouts

Store connections, records and per-connection state in flat, contiguous storage and refer to them by handle.

- Prefer `[]T`, `[dynamic]T`, `#soa`, fixed arrays, `core:container/small_array` and ring buffers over pointer graphs and linked lists. Consider `#soa` when hot scans touch only a few columns. Measure cache behavior and the cost of updating all fields together.
- Exercise realistic table widths, misses and worst-case repeated inputs. A flat zero-allocation loop can still rescan or shift the entire collection per item. Choose indexing or batching only after measuring the time saved against construction cost and retained bytes.
- Start with the work the caller needs. Prefer a cursor or direct decode when only a few fields are consumed, and reusable caller storage when the result need not escape. Move stable preparation out of repeated calls. Remove redundant passes, copies and syscalls before adding instruction-specific paths or threads. Measure preparation, reuse and teardown separately so shifting costs into setup stays visible.
- Refer to a connection, record or per-connection state by a generational handle, never by a raw pointer into a growing array or by a pointer a completion handed back earlier (patterns 6 and 7). Slot order is storage order: if display order matters, keep a separate list of handles in display order.
- Model protocol messages, connection states and persistent states with a tagged `union` or `enum` and `switch`, not OOP or vtables.
- `core:container/handle_map` suits growable tables. A fixed-capacity hot table may use its own `u64` handle (`gen << 32 | index`) with an intrusive free list, as `net/loop/socket.odin` does.

## 11. Explicit Errors & Valid Zero-Init

Failures are values in the open, and the zero value is a safe starting point.

- Design structs so `T{}` is valid and safe whenever possible: a zero handle is invalid and rejected by lookup, a zero range fails validation, an empty bounded list is empty. Where a container needs an explicit init (a handle map does), name it and pair it with its destroy.
- Return named `(value, Error)` or `(value, bool)` and propagate with `or_return`, `or_else`, `or_break`, `or_continue`. Use the loop forms only where skipping that one item is correct and loses no data — never to skip past corrupt range state.
- Mark fallible or allocating procedures `@(require_results)`. Expose the allocator directly or through an explicit owner initialized with it. Document who frees each result, the expiry of borrowed views and the state of the owner after an error. Never use an empty result alone to signal allocation failure when empty input is valid.

## 12. Concurrency

Threads are a measured optimisation, not a default shape.

- Keep callbacks on a shared loop short and bounded. A blocking file operation or long computation delays unrelated connections. Prefer incremental work or existing asynchronous backends. Add threads only where measurement shows they help; test a slow task alongside a latency-sensitive one.
- For deferred work, state who owns the payload on success, rejection, timeout, cancellation and shutdown. A timeout alone does not retire a callback. Drain or cancel and join before reclaiming referenced storage.
- Prefer bounded queues between threads (pattern 7). A full queue is back-pressure or an error to report, never a reason to grow memory without bound at idle.
- Hold a lock only for short, plain-memory work: copy out a snapshot under the lock, then do socket and file I/O unlocked. Never hold a lock across blocking I/O.
- Holding a short lock across a non-blocking syscall (for example an `eventfd` write) is allowed. Blocking I/O under a lock never is. Evidence: `loop_defer` in `net/loop/loop.odin`.
- Atomics need a comment stating the ordering and why it is correct, must be accessed only through `sync.atomic_*` everywhere, and must pass `-vet-atomic-access` (pattern 17).

## 13. Bounds & Raw Memory

Checked code is the default. Raw tricks are allowed on a measured hot path, with proof.

- `#no_bounds_check`, `transmute`, raw `[^]T` and pointer arithmetic only where a measurement justifies them, each with a comment proving bounds, alignment, lifetime and aliasing.
- Validate length, alignment and endianness before reinterpreting bytes. Headers from disk or the network — state files, IPC frames — are decoded field by field from bytes (patterns 13 and 16), never transmuted into a struct: padding, alignment and endianness would silently decide the layout.
- A bound that held when a buffer was filled must still be the bound when it is sliced. If the length can change between the check and the use, check again at the use.
- Compare lengths in a type wide enough for both operands before narrowing. Prove they fit `max(int)` on the target, including 32-bit targets, and the actual byte budget. Bound nesting, expanded output and work even when each item consumes few or zero bytes.
- Compute output totals with checked arithmetic. For fixed-width output, prove the full span fits once and write within that slice (pattern 30). For variable output, check each fallible write or use a writer that records failure. Check the final count too: a full buffer can hide a rejected write.
- Non-zeroed storage requires proof that every byte read, compared or transmitted was initialized on all paths, including reuse and short reads. Keep checked reference behavior for optimized scans and test partial blocks, malformed input and target fallbacks.

## 14. Idiomatic Style & Exhaustive Switches

Names say what the thing does, in the standard Odin case rules.

- `Ada_Case` for types, structs, enums and unions; `snake_case` for procedures, variables, fields and packages; `SCREAMING_SNAKE_CASE` for constants.
- Hard tabs for indentation, trailing commas on multiline literals, no unnecessary semicolons.
- Keep `switch` exhaustive on enums and unions. `#partial switch` only when matching a subset is intentional, with unknown values treated as an explicit error where they come from the network or another process.

## 15. Files

Split by responsibility, and keep tests beside the code.

- One package per flat, single-purpose area (ranges, connections, IPC framing, a backend). One file per responsibility inside it: range map, receive buffer, connection map, atomic save, epoll wait, IOCP wait.
- Sweet spot 300–550 lines per file, hard cap 800 per file and 100 per procedure. Split by responsibility when a file grows, not by line count alone.
- Tests live in a sibling `*_test.odin` file. Core logic is tested without any OS: bytes in, bytes and events out.

## 16. Mandatory Vet & Test Gate

Every change passes the gate, with no warnings. Never claim an unrun check passed.

- After a change, check and test only the module you changed, and only the tests that confirm the change (`-define:ODIN_TEST_NAMES`); never use `just test-changed` for it. Once, at the very end of the whole work, such as before a release, run `just check` and then `just test` serially; both of these recipes build the same gate executable. `tools/gate` discovers collection packages and programs. Library checks use `-no-entry-point`; programs must have an entry point. Flags: `-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors`.
- `just test-changed`: `odin test` on the packages that changed since their tests last passed and every package that imports them (`tools/test_changed`). It cannot see changes outside the repository.
- `just test`: `odin test` on every package with a `*_test.odin` file, same flags plus `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, so a leak fails the test.
- Release builds use `-o:speed -lto:thin -min-link-libs`.
- Check each changed standalone Odin example in a scratch package with the same strict flags on its stated target. Run examples containing tests. A compile check alone does not verify rollback, ownership or runtime behavior.
- Never delete tests or weaken asserts to pass the gate.

**Performance acceptance.** Apply these checks to new performance-sensitive paths and changes to existing ones, including correctness fixes. Scale the workload to the change; a local formatter needs no network load test.

1. **Prove equivalent work.** Compare output, progress, errors and ownership. Exercise boundary and failure cases. Cross-check affected targets; run optimized and sanitizer tests for raw memory or SIMD changes.
2. **Measure the real path.** Follow the [benchmark protocol](../../docs/benchmarks.md). Run the public operation as callers use it, including required preparation and cleanup. Isolate the inner loop separately to explain the result. Compare CPU cost per completed operation and memory at the same workload. For services include throughput, P99 latency and errors at matched offered load.
3. **Guard the gain.** Put deterministic properties such as zero warmed allocations, capacity bounds or exact output in sibling tests. Keep timing comparisons in reproducible release benchmarks. Run allocation tracking, profiling and differential checks separately from release timing.
4. **Decide from evidence.** Drop optional complexity when the claimed gain falls within run-to-run variation. Investigate regressions in other common cases, peak RAM or tail latency. Retain required correctness fixes, minimize their cost and disclose remaining tradeoffs. If measurement is blocked, say which claim remains unverified.
5. **Scope comparisons.** A local improvement proves only the measured result. For a competitive claim, compare against a strong current implementation with equivalent validation, ownership, concurrency and output on the same hardware. Record versions and any unavoidable differences.

## 17. Strict C FFI

Foreign code is isolated, converted at the boundary, and never trusted.

- Isolate `foreign` bindings and `core:dynlib` symbol tables in dedicated backend files. Validate pointer, length, alignment and lifetime before constructing Odin views. Require a termination guarantee before scanning a C string. Copy data that must outlive the callback.
- Match the callback ABI exactly. Prefer `proc "contextless"` where the ABI permits it. If the callback allocates or logs, restore a valid stored context (pattern 11). Ensure its allocator is safe on the calling thread.
- Validate what a callback hands back — pointer, handle, length — before use, exactly like network input. A stale completion handle is rejected by its generation (pattern 6).
- Ship only the C code an app reaches. The Odin compiler cannot remove unused code from compiled C; only the linker can, and only from a static archive split into sections. On Linux, every C binding builds its archive with `-ffunction-sections -fdata-sections` and puts `@(extra_linker_flags="-Wl,--gc-sections")` on its `foreign import`. List the binding in `tools/native_libs/pins.odin`, whose test enforces both. Large tables that reached code uses stay in; shrink those with the library's own build options.

## 18. Verify Local Stdlib & Stay Flat

Never guess a signature. Read the installed toolchain, then build only what the plan specifies.

- Check `/usr/local/Odin/core/` and `/usr/local/Odin/vendor/` before calling an unfamiliar procedure — including the surprises: `os.write_at` returns an `int` count, `GetQueuedCompletionStatusEx` takes `win.c_ulong` counts, handle-map add returns an allocator error, and a backend package named `linux` collides with `core:sys/linux` (name it `linux_backend`).
- Keep packages flat and single-purpose. Build strictly what the plan specifies, with no speculative abstractions: no general reactor framework, no plugin system, no second IPC design, unless the plan calls for it.

---

> **Hard & Complex Scenarios:** Follow the reference patterns in [`ODIN_PATTERNS.md`](ODIN_PATTERNS.md).
