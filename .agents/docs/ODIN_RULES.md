# Odin Engineering Rules — Detailed Reference

Project targets: **correct data first** (no lost or corrupt bytes), **0% idle CPU**, **a fixed, measured RAM ceiling**, **Windows first**, **Linux (Wayland) next**, **macOS later**, and an **OS-agnostic core** with one native backend per OS.
Toolchain: **Odin `dev-2026-12`+** (`/usr/local/Odin`).
This file expands the "Odin Coding Rules - Mandatory for Agents" section of [`AGENTS.md`](../../AGENTS.md), in the same order and with the same titles. The short rules there are the contract; this file is the why and how for the Onaz Odin library collection (protocols, parsers, codecs, database engines and UI).

---

## 1. Data Before Speed

Data is only useful if every byte lands at the right offset. Speed rules apply to the network, disk, parser and scheduling hot paths — never at the expense of a range, an offset, or a flushed file.

- Persistent state (indexes, journals, byte range maps, resume data) is written crash-safe: write the whole new state to a temporary file in the same directory, sync it, then rename it over the old file (pattern 14 in [`ODIN_PATTERNS.md`](ODIN_PATTERNS.md)). A crash leaves either the old state or the new state, never half of one.
- Validate state when it is loaded, before trusting it: magic, lengths, offsets, overlaps, and that every range ends inside the file. A corrupt state header is an error the caller handles (for example by re-checking the ranges), never a length to allocate by (pattern 13).
- Treat every size from the network as untrusted: length fields, range headers, redirect targets, chunk extensions, IPC frame lengths. Check arithmetic with the overflowing helpers (pattern 4) and bounds-check before indexing or slicing. A cast is allowed only after a range check proves it cannot truncate — never a silent `int(big_u64)`.
- Never discard an error in network, parser, storage or filesystem code. There is no `_ = ` on a fallible call on these paths; propagate with `or_return` / `or_else` or handle it explicitly.
- Per-packet and per-byte work may be tuned, but a shortcut that skips a bounds check, a short-write check, or a state flush is a bug, not an optimisation. Measure it, then keep the check.
- Cap a file's size before reading it, check `len(data)` again after the read (the file can grow in between, a TOCTOU gap), and wipe and free the buffer on rejection. Evidence: 7537f2d, `load_file` in `crypto/vault/file.odin` (`MAX_BLOB_FILE_BYTES` = 1 MiB).
- Secrets: never copy a secret by value (`k := key` is a real copy that is never wiped); index the original instead. Wipe with `mem.zero_explicit`, never `mem.zero`, which the compiler may remove. Compare MACs with `crypto.compare_constant_time`, and validate KDF cost parameters before running the KDF. Evidence: 7537f2d (`secret_of` in `crypto/bip32/bip32.odin`), `valid_params` in `crypto/vault/blob.odin`, `keystore_decrypt` in `crypto/vault/keystore.odin`.

## 2. Core / Backend Isolation

Core packages hold everything that is the same on every OS. Backend packages hold everything that is not.

- **Core:** protocols, parsers, codecs, database engines and the UI model: engine state (per-connection state, byte ranges, connection state machines), protocol parsing, retry policy, settings and list models, command handling, IPC message types and framing. Core code can be tested with no OS at all: feed it ranges, bytes and events, and check the state it returns.
- Core packages contain no `foreign` imports, no OS API calls, no `_linux.odin` / `_windows.odin` files and no `when ODIN_OS` branches. Odin's portable standard library is allowed: `core:os`, `core:time`, `core:mem`, `core:net`, `core:container/*`, and so on.
- **Backends:** one package per OS. Windows: Win32 windows, the message loop, IOCP, named pipes or sockets for IPC, OS TLS. Linux: `epoll`, Wayland windows, sockets for IPC. macOS later: a stub backend package with no real code yet.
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
- Cross the boundary with big pieces: one batch of socket events, one buffer of file data (the fixed receive buffer written at an offset, pattern 5), one present per frame in the UI process. Never cross it per byte, per packet, or per line of UI.
- Cut syscalls first. Auto-cork the writes of one callback into one gather `sendmsg`, and cache the clock per second. Evidence: dc90f35 (syscalls per request 4.03 -> 2.02; 138k -> 213k req/s at c=64), b8abeb0 (pool checkout with a non-blocking `MSG_PEEK` instead of a 5 ms wait: 155 -> 36,063 req/s).

## 5. Zero Idle Cost & RAM Ceiling

A resident process (a service or daemon) lives for days and must cost nothing while idle. Give it a fixed RSS ceiling and measure against it.

- Measure, never estimate, every change that adds resident memory: on Windows the Task Manager figure; on Linux RSS and Private_Dirty from `/proc/<pid>/smaps_rollup`, idle and after a request.
- At idle the process holds only its listening sockets, its UI hook (if any) and the log. No list, settings cache or engine state stays loaded: a handler loads what it needs, answers, saves with a checked flush when state changed, then drops it (patterns 1 and 2).
- Running work is the exception: active tasks live in the process until finished, and their durable state is on disk, so resume works after any restart.
- Block on OS events — IOCP and the message loop on Windows, `epoll` on Linux (patterns 8 and 9). A thread posts a wakeup instead of anyone polling. Never poll, sleep-loop, or keep a timer alive just to check for work.
- An on-demand UI process exits when its last window closes and releases everything before it goes. On close, destroy session arenas (`vmem.arena_destroy`), trim or decommit what is kept, and close descriptors so RSS returns to the idle level.
- Per-connection memory is allocated on first need and released when idle. Evidence: df83367 (idle HTTP keep-alive connection 5,312 B -> 119 B), 3a52165 (ws 1,687 -> 242 B per connection), dc90f35 (slot stride 960 -> 128 B).

## 6. Native Per-OS Features

Each OS is used the way that OS wants to be used, inside its backend only.

- Windows first and fast: Win32 windows, IOCP for socket and file completions, the built-in TLS (Schannel) and fonts where they serve. Prefer the bindings in `core:sys/windows` when they exist; verify them locally (section 18).
- Linux is **Wayland only** for windows: never X11 code, fallbacks or bindings. Network and file waiting is `epoll`.
- macOS later: its own stub backend package. Until it is built, a macOS build provides the backend stub and no more.
- Never add GTK, Qt, SDL, Electron or WebView. Never bundle one OS's libraries onto another.

## 7. No Distro Assumptions

Linux code must run on any desktop distro, not just the developer's.

- Load only libraries every desktop distro ships, lazily with `core:dynlib` when the feature first needs them (pattern 12) — for example `libwayland-client.so.0` in the Linux window backend. Nothing is loaded at start-up for a window or feature that may never open.
- Never rely on distro packages, hard-coded distro paths, or a package manager at runtime. If a load fails, return the error: the feature that needed the library reports it, and work that does not need it continues.
- Build tools and scripts must run on all three hosts. Judge any library on what it pulls in on Windows, Linux and macOS before asking for it (the dependency rule in `AGENTS.md` still applies).

## 8. Explicit Allocators & Arenas

Memory is grouped by how long it lives, so whole groups can be released at once.

- Typical lifetimes: process (listening sockets), per-request (state loaded to answer one call), per-event batch (scratch), per-session (receive buffers and connection records), per-window-process (everything, until the last window closes).
- Group them with `core:mem/virtual` arenas and `context.temp_allocator`. Call `free_all(context.temp_allocator)` at the end of each event batch or frame. Scratch that must outlive the batch is copied into the longer-lived arena — never retained past the `free_all`. This applies to applications that own their frame or batch loop, never to library packages (next point).
- Every allocating procedure accepts `allocator := context.allocator` (or an arena) and pairs acquisition with an immediate `defer`.
- Library code never uses `context.temp_allocator`: a library cannot know when, or whether, the caller calls `free_all`, so scratch there grows without bound. Use a stack buffer (with an allocator-backed overflow path), caller-allocator scratch freed by `defer`, or memory the object already owns. Evidence: commit 58bfa30. Before the fix, 100,000 requests grew 34 MB (high-level) and 21 MB (low-level); after it, peak RSS was 3.7-3.9 MB. Guard test: `net/http/temp_allocator_test.odin` swaps `temp_allocator` for a tracking allocator and asserts zero use.
- `defer` runs at the end of its block, not of the procedure. Memory that must outlive a block is owned by a struct and released once at procedure scope. Evidence: c00ed02, a use-after-free crash where a block-scoped `defer` freed the pools before they were bound; `A11y_Pools` in `playground/snapshot_frame.odin` now owns them.
- I/O buffers are fixed-size and reused (pattern 5). There is no heap allocation per received packet.
- In debug builds, run under `mem.Tracking_Allocator` and report leaks and bad frees on shutdown. Keep the tracking in its own always-compiled procedure: if `core:mem` is used only inside a `when ODIN_DEBUG` block, non-debug builds fail the vet gate with "'mem' declared but not used".

```odin
import "core:fmt"
import "core:mem"
import "core:os"

run_with_leak_report :: proc(args: []string) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	defer {
		for _, leak in track.allocation_map {
			fmt.eprintf("%v leaked %m\n", leak.location, leak.size)
		}
		for bad in track.bad_free_array {
			fmt.eprintf("%v bad free\n", bad.location)
		}
	}
	_ = args
	return run_app(args)
}

run_app :: proc(args: []string) -> int {
	_ = args
	return 0
}

main :: proc() {
	exit_code := 0
	when ODIN_DEBUG {
		exit_code = run_with_leak_report(os.args[1:])
	} else {
		exit_code = run_app(os.args[1:])
	}
	if exit_code != 0 {
		os.exit(exit_code)
	}
}
```

## 9. Modern 2026 Odin Only

Target `odin dev-2026-12+` and current idioms only. No legacy APIs, no deprecated tags.

- Use the new `core:os`: allocating calls take an explicit allocator and return `os.Error`, for example `os.read_entire_file(path, context.temp_allocator) or_return`. `os.write_at` returns an error when it writes short. Never import `core:os/old` or assume legacy `(data, bool)` signatures.
- Use `#+build`, `#+private` and `#+vet` tags; never `//+`.
- Ban `do` and `using` statements and parameters. `using` on struct fields only.

## 10. Data-Oriented Flat Layouts

Store connections, records and per-connection state in flat, contiguous storage and refer to them by handle.

- Prefer `[]T`, `[dynamic]T`, `#soa`, fixed arrays, `core:container/small_array` and ring buffers over pointer graphs and linked lists. A `#soa` layout fits parallel columns (range starts, lengths, states) that scans read together.
- Refer to a connection, record or per-connection state by a generational handle, never by a raw pointer into a growing array or by a pointer a completion handed back earlier (patterns 6 and 7). Slot order is storage order: if display order matters, keep a separate list of handles in display order.
- Model protocol messages, connection states and persistent states with a tagged `union` or `enum` and `switch`, not OOP or vtables.
- `core:container/handle_map` suits growable tables. A fixed-capacity hot table may use its own `u64` handle (`gen << 32 | index`) with an intrusive free list, as `net/loop/socket.odin` does.

## 11. Explicit Errors & Valid Zero-Init

Failures are values in the open, and the zero value is a safe starting point.

- Design structs so `T{}` is valid and safe whenever possible: a zero handle is invalid and rejected by lookup, a zero range fails validation, an empty bounded list is empty. Where a container needs an explicit init (a handle map does), name it and pair it with its destroy.
- Return named `(value, Error)` or `(value, bool)` and propagate with `or_return`, `or_else`, `or_break`, `or_continue`. Use the loop forms only where skipping that one item is correct and loses no data — never to skip past corrupt range state.
- Mark fallible or allocating procedures `@(require_results)`. No hidden control flow, and no hidden allocations: if a procedure allocates, its signature says so with the allocator parameter.

## 12. Concurrency

Threads are a measured optimisation, not a default shape.

- Add a thread only where measurement shows it helps: a connection reader, a disk writer, hashing. The default shape is one event loop calling service functions directly, any OS-owned UI hook on its own thread posting messages, and an on-demand UI as a separate process — not extra service threads.
- Prefer bounded queues between threads (pattern 7). A full queue is back-pressure or an error to report, never a reason to grow memory without bound at idle.
- Hold a lock only for short, plain-memory work: copy out a snapshot under the lock, then do socket and file I/O unlocked. Never hold a lock across blocking I/O.
- Holding a short lock across a non-blocking syscall (for example an `eventfd` write) is allowed. Blocking I/O under a lock never is. Evidence: `loop_defer` in `net/loop/loop.odin`.
- Atomics need a comment stating the ordering and why it is correct, must be accessed only through `sync.atomic_*` everywhere, and must pass `-vet-atomic-access` (pattern 17).

## 13. Bounds & Raw Memory

Checked code is the default. Raw tricks are allowed on a measured hot path, with proof.

- `#no_bounds_check`, `transmute`, raw `[^]T` and pointer arithmetic only where a measurement justifies them, each with a comment proving bounds, alignment, lifetime and aliasing.
- Validate length, alignment and endianness before reinterpreting bytes. Headers from disk or the network — state files, IPC frames — are decoded field by field from bytes (patterns 13 and 16), never transmuted into a struct: padding, alignment and endianness would silently decide the layout.
- A bound that held when a buffer was filled must still be the bound when it is sliced. If the length can change between the check and the use, check again at the use.
- `int` is 32-bit on wasm32, so `int(max(u32))` is -1. Compare a wire length as `u64` before narrowing. Evidence: 6cc2070, `fits_u32` in `chain/wallet/storage.odin`.
- Compute an output total with overflow-checked adds, and refuse to send if the exact-length pass and the write pass disagree. A fixed-capacity builder silently drops bytes past its size, so a mismatch would send a truncated message. Evidence: 58bfa30, `head_length_add` and `request_head_length` in `net/http/request.odin`.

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

- `just check`: `odin check` on `src` and every package below it with `-no-entry-point`, flags `-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors`.
- `just test`: `odin test` on every package with a `*_test.odin` file, same flags plus `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, so a leak fails the test.
- Release builds use `-o:speed -lto:thin -min-link-libs`.
- The samples in [`ODIN_PATTERNS.md`](ODIN_PATTERNS.md) are checked the same way in scratch packages under `/tmp` (Linux samples on `linux_amd64`; the IOCP and backend-selection samples also with `-target:windows_amd64`). Re-run them when a sample changes.
- Never delete tests or weaken asserts to pass the gate.

## 17. Strict C FFI

Foreign code is isolated, converted at the boundary, and never trusted.

- Isolate `foreign` bindings and `core:dynlib` symbol tables in dedicated backend files. Convert `cstring` / `[^]T` / `rawptr` to Odin `string` / `[]T` immediately at the boundary, and copy anything that must outlive the callback — the C string is not yours to keep.
- Prefer `proc "contextless"` callbacks. When a callback allocates or logs, restore an explicit stored context (pattern 11); never assume an Odin context on a thread or callback the OS owns.
- Validate what a callback hands back — pointer, handle, length — before use, exactly like network input. A stale completion handle is rejected by its generation (pattern 6).

## 18. Verify Local Stdlib & Stay Flat

Never guess a signature. Read the installed toolchain, then build only what the plan specifies.

- Check `/usr/local/Odin/core/` and `/usr/local/Odin/vendor/` before calling an unfamiliar procedure — including the surprises: `os.write_at` returns an `int` count, `GetQueuedCompletionStatusEx` takes `win.c_ulong` counts, handle-map add returns an allocator error, and a backend package named `linux` collides with `core:sys/linux` (name it `linux_backend`).
- Keep packages flat and single-purpose. Build strictly what the plan specifies, with no speculative abstractions: no general reactor framework, no plugin system, no second IPC design, unless the plan calls for it.

---

> **Hard & Complex Scenarios:** Follow the reference patterns in [`ODIN_PATTERNS.md`](ODIN_PATTERNS.md).
