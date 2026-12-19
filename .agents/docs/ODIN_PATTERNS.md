# Odin Complex Scenarios — Reference Patterns

**Mandate:** When solving hard systems, memory, byte ranges, event loops, IPC, FFI, error-handling, protocol parsing, server memory or core/backend problems, follow these patterns instead of improvising C/Go/Rust idioms.

- Verified against local **Odin `dev-2026-12-nightly`** (`/usr/local/Odin/core/`, `/usr/local/Odin/core/sys/windows/`). Re-check a signature there before using it in anger.
- Every sample below passes `odin check` in a scratch package under `/tmp` with `-no-entry-point` and the vet flags from `AGENTS.md` (`-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors`). Samples omit the `package` clause unless the build tag or filename is the point; add one when placing them in scratch.
- Linux samples were checked on `linux_amd64`. Pattern 9 (Windows IOCP) carries `#+build windows` and was checked with `-target:windows_amd64`; pattern 10 was checked on both targets. Type and procedure names are illustrative — follow the collection `README.md` and the current plan for real names.

---

## Memory & Lifetimes

### 1. Scoped Virtual Arena & Physical RSS Trim (`core:mem/virtual`)
**Use when:** A request to a resident service loads state (settings, a record list) that must not stay resident after the answer is sent.

The request borrows a scratch region of the state arena for its strings and snapshots, then gives it back. When the handler is done, freeing all and trimming decommits pages to the OS, so the idle RAM ceiling is measured after the work, not before it. `arena_trim` reports how much it decommitted; ignoring that count is fine — it is information, not an error.

**Precondition (corrected after the memory audit, T2-01/T3):** a whole-arena `free_all` is only safe when *no* returned slice, retained frame or queued value outlives the request. Anything that must survive — a half-read frame body, a connection buffer — lives on the persistent/heap allocator, never in scratch that gets freed per batch (pattern 20). Prefer one scratch owner per thread with one visible reset point.
```odin
import vmem "core:mem/virtual"

serve_request :: proc(state_arena: ^vmem.Arena) {
	scratch := vmem.arena_temp_begin(state_arena)
	defer vmem.arena_temp_end(scratch)

	alloc := vmem.arena_allocator(state_arena)
	snapshot := make([]string, 32, alloc)
	_ = snapshot
}

on_request_done :: proc(state_arena: ^vmem.Arena) {
	vmem.arena_free_all(state_arena)
	_ = vmem.arena_trim(state_arena, 0)
}
```

### 2. Self-Bootstrapping Arena Subsystem (`core:mem/virtual`)
**Use when:** One session (or one window-process session) owns its arena, so creation and destruction are single calls and every buffer the session allocates dies together.

Allocate the session's buffer from `vmem.arena_allocator(&session.arena)` at start-up, in the fixed size the connection needs. Destroy copies the arena out first, because destroying it frees the memory the session struct itself lives in.
```odin
import vmem "core:mem/virtual"

Session :: struct {
	arena:   vmem.Arena,
	owner:    u32,
	buffer:   []byte,
}

@(require_results)
session_create :: proc(owner: u32) -> (session: ^Session, err: vmem.Allocator_Error) {
	session = vmem.arena_growing_bootstrap_new_by_name(Session, "arena") or_return
	session.owner = owner
	return session, nil
}

session_destroy :: proc(session: ^Session) {
	if session == nil {
		return
	}
	arena := session.arena
	vmem.arena_destroy(&arena)
}
```

### 3. Zero-Leak Verification in Tests (`core:mem` + `core:testing`)
**Use when:** A test exercises range lists, framing or parsing and must prove it neither leaks nor frees badly.

Run the test body under a tracking allocator and assert both maps are empty at the end. This is the per-test version of the `just test` gate (`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`); use the explicit version when the leak is in code the test flag cannot see. Pass the tracking allocator explicitly into the code under test (or rely on the test flag): assigning the global `context.allocator` from a test races other tests under `-thread-count:4` and can leak context between them (audit T4).
```odin
import "core:mem"
import "core:testing"

@(test)
test_range_list_no_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	buf := make([]byte, 128, alloc)
	delete(buf, alloc)

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
```

---

## Ranges, Connections & Buffers

### 4. Range Map with Checked Arithmetic
**Use when:** A byte range, a range header from a peer, or a chunk entry from a state file needs its end computed or two ranges intersected.

Ranges are half-open: `[start, start+len)`. The end is computed with `bits.overflowing_add` and rejected on overflow, negative start, or non-positive length — before any `end <= file_size` comparison can be trusted. Keep the stored list sorted and non-overlapping, and validate that invariant on load (pattern 13); intersection then needs no allocation and no trusting of server arithmetic.
```odin
import bits "core:math/bits"

Range :: struct {
	start: i64,
	len:   i64,
}

range_end :: proc "contextless" (r: Range) -> (end: i64, ok: bool) {
	if r.start < 0 || r.len <= 0 {
		return 0, false
	}
	computed, overflow := bits.overflowing_add(r.start, r.len)
	if overflow {
		return 0, false
	}
	return computed, true
}

range_valid_in_file :: proc "contextless" (r: Range, file_size: i64) -> bool {
	if file_size < 0 {
		return false
	}
	end, ok := range_end(r)
	return ok && end <= file_size
}

range_intersect :: proc "contextless" (a, b: Range) -> (hit: Range, ok: bool) {
	a_end, a_ok := range_end(a)
	b_end, b_ok := range_end(b)
	if !a_ok || !b_ok {
		return {}, false
	}
	start := max(a.start, b.start)
	end := min(a_end, b_end)
	if end <= start {
		return {}, false
	}
	return Range{start = start, len = end - start}, true
}
```

### 5. Fixed Reusable Receive Buffer Written at an Offset
**Use when:** A connection receives chunks for one range and writes each chunk into the target file at `range_start + chunk_offset`.

Allocate the buffer once per connection session (`make_recv_buffer`, from that connection's owning allocator — the session arena of pattern 2, or an explicit allocator paired with a `delete` in the connection destroy proc) and reuse it for every packet. Before writing, prove the chunk fits inside the range: `range_start` and `chunk_offset` are non-negative, the offset does not pass the range length, the chunk length fits in what remains, and the sum does not overflow. `os.write_at` reports short writes as errors; propagate them — a short write here is lost bytes at a wrong offset if it is ignored.
```odin
import "core:math/bits"
import "base:runtime"
import "core:os"

RECV_BUFFER_SIZE :: 64 * 1024

Recv_Error :: enum {
	None,
	Bad_Range,
}

Error :: union #shared_nil {
	Recv_Error,
	os.Error,
	runtime.Allocator_Error,
}

make_recv_buffer :: proc(allocator := context.allocator) -> (buf: []byte, err: Error) {
	buf = make([]byte, RECV_BUFFER_SIZE, allocator) or_return
	return buf, nil
}

write_received_chunk :: proc(file: ^os.File, chunk: []byte, range_start, range_len, chunk_offset: i64) -> (written: i64, err: Error) {
	if range_start < 0 || range_len <= 0 || chunk_offset < 0 || chunk_offset > range_len {
		return 0, Recv_Error.Bad_Range
	}
	if i64(len(chunk)) > range_len - chunk_offset {
		return 0, Recv_Error.Bad_Range
	}
	file_offset, overflow := bits.overflowing_add(range_start, chunk_offset)
	if overflow {
		return 0, Recv_Error.Bad_Range
	}
	n, werr := os.write_at(file, chunk, file_offset)
	if werr != nil {
		return i64(n), werr
	}
	return i64(n), nil
}
```

### 6. Per-Connection State in a Generational Handle Map (`core:container/handle_map`)
**Use when:** Socket and IOCP completions refer to connections whose storage grows and recycles slots, and a stale completion must not touch the connection that reused the slot.

**Precondition (corrected after the memory audit):** use generational handles when a reference must survive across threads/OS completions or slots recycle under churn. When one thread builds and consumes a collection within one call, re-resolving by index at each use is simpler and enough (pattern 21). When ids are persisted to disk (resume files), a custom `{id, epoch}` handle survives restarts in a way a memory-only handle map cannot — that is the engine's persistent chunk handle.

The stored struct carries its own handle field, which `core:container/handle_map` requires. Lookups by a stale handle fail the generation check and return `false`. `advance_connection` trusts its caller: `received` is bounded by the pattern-5 checks against the remaining range length before it is added. Keep any ordering the UI needs in a separate list of handles; slot order is not display order.
```odin
import hm "core:container/handle_map"
import "base:runtime"

Connection_Handle :: distinct hm.Handle32

Connection_State :: enum u8 {
	Connecting,
	Receiving,
	Done,
	Failed,
}

Connection :: struct {
	handle:      Connection_Handle,
	owner:       u32,
	range_start: i64,
	next_offset: i64,
	state:       Connection_State,
}

Connections :: hm.Dynamic_Handle_Map(Connection, Connection_Handle)

@(require_results)
connections_add :: proc(connections: ^Connections, owner: u32, range_start: i64) -> (handle: Connection_Handle, err: runtime.Allocator_Error) {
	handle, err = hm.add(connections, Connection{owner = owner, range_start = range_start, next_offset = range_start, state = .Connecting})
	return handle, err
}

count_for_owner :: proc(connections: ^Connections, owner: u32) -> int {
	n := 0
	it := hm.iterator_make(connections)
	for conn, handle in hm.iterate(&it) {
		_ = handle
		if conn.owner == owner {
			n += 1
		}
	}
	return n
}

advance_connection :: proc(connections: ^Connections, handle: Connection_Handle, received: i64) -> bool {
	conn, ok := hm.get(connections, handle)
	if !ok || received < 0 {
		return false
	}
	conn.next_offset += received
	return true
}
```

### 7. Zero-Heap Bounded Containers (`core:container/small_array` & `core:container/queue`)
**Use when:** A connection holds a bounded list of range descriptors, or a UI-hook thread posts bounded messages to the service loop.

`small_array.push_back` returns `false` when full — range splitting must handle that as an error, not drop the range. The queue here is slice-backed with fixed storage: `queue.push_back` reports both failure to enqueue and an allocator error, and a full message queue is back-pressure to report, never unbounded growth. No heap allocation is involved in either container.

**Exceptions (corrected after the memory audit):** a fixed `small_array` is wrong for a list that must *grow by splitting* (resumable chunk lists) — use a capped dynamic array there. And when at most one job can be outstanding by design, a single-job flag + condvar gives bounded back-pressure with no queue to bound at all (the paced writer). Use `queue` only where its full/drop/back-pressure policy is stated.
```odin
import sa "core:container/small_array"
import "core:container/queue"

Range_Desc :: struct {
	start: i64,
	len:   i64,
}

Range_List :: sa.Small_Array(8, Range_Desc)

add_range :: proc(list: ^Range_List, range: Range_Desc) -> bool {
	return sa.push_back(list, range)
}

Service_Action :: enum u8 {
	Open,
	Pause_All,
	Resume_All,
	Settings,
	Exit,
}

Service_Msg :: struct {
	action:   Service_Action,
	owner:  u32,
}

Service_Msgs :: queue.Queue(Service_Msg)

enqueue_service_msg :: proc(msgs: ^Service_Msgs, msg: Service_Msg) -> bool {
	ok, err := queue.push_back(msgs, msg)
	return err == nil && ok
}

init_service_msgs :: proc(msgs: ^Service_Msgs, backing: []Service_Msg) -> bool {
	return queue.init_from_slice(msgs, backing)
}
```

---

## Event Loops & Platform Selection

### 8. Zero-Idle-CPU `epoll` Multiplexing (`core:sys/linux`) — Linux backend
**Use when:** The Linux service blocks on a client socket, the UI socket and a wakeup fd with 0% CPU.

Add every fd once, then block in `epoll_wait` with timeout `-1`. `EINTR` retries; any other error returns. Dispatch on the fd that woke, hand the core one batch, and `free_all(context.temp_allocator)` before waiting again. There is no polling and no timer: a helper thread wakes the loop through the wakeup fd.

**Precondition (audit T2-01, inlined here because copying this sample alone caused it):** the per-batch `free_all` frees *batch scratch only*. A half-read frame retained on a connection across retries must live on the persistent allocator (pattern 20), never in temp — otherwise the next batch overwrites it. Stop flags likewise must not be checked before a blocking socket read (pattern 17).
```odin
import "core:sys/linux"

wait_for_events :: proc(client_fd, ui_fd, wake_fd: linux.Fd) -> linux.Errno {
	epfd, err := linux.epoll_create1({.FDCLOEXEC})
	if err != .NONE {
		return err
	}
	defer _ = linux.close(epfd)

	ev := linux.EPoll_Event{events = {.IN}, data = {fd = client_fd}}
	if ctl_err := linux.epoll_ctl(epfd, .ADD, client_fd, &ev); ctl_err != .NONE {
		return ctl_err
	}
	ev = linux.EPoll_Event{events = {.IN}, data = {fd = ui_fd}}
	if ctl_err := linux.epoll_ctl(epfd, .ADD, ui_fd, &ev); ctl_err != .NONE {
		return ctl_err
	}
	ev = linux.EPoll_Event{events = {.IN}, data = {fd = wake_fd}}
	if ctl_err := linux.epoll_ctl(epfd, .ADD, wake_fd, &ev); ctl_err != .NONE {
		return ctl_err
	}

	ready: [8]linux.EPoll_Event
	for {
		n, wait_err := linux.epoll_wait(epfd, raw_data(ready[:]), i32(len(ready)), -1)
		if wait_err == .EINTR {
			continue
		}
		if wait_err != .NONE {
			return wait_err
		}
		for i in 0 ..< n {
			_ = ready[i].data.fd
		}
		free_all(context.temp_allocator)
	}
}
```

### 9. Windows IOCP Wait Shape (`core:sys/windows`) — Windows backend
**Use when:** A Windows service blocks on an IO completion port for socket and file completions instead of polling sockets.

This is backend-side shape only: the core never sees `OVERLAPPED_ENTRY`. One wait fills a fixed batch of entries; the first field of each operation context is the `OVERLAPPED`, so a completion entry casts back to its `Op_Context`, which carries the connection handle the core state machine is keyed by. Counts are `win.c_ulong` in this toolchain — verified in `core/sys/windows/kernel32.odin`, and checked here with `-target:windows_amd64` (on a Linux host the `#+build windows` file is excluded, so a plain check proves nothing). A helper thread wakes this wait with `PostQueuedCompletionStatus` when it posts a message.
```odin
#+build windows
package backend_windows

import win "core:sys/windows"

Connection_Handle :: distinct u32

Op_Context :: struct {
	overlapped: win.OVERLAPPED,
	connection: Connection_Handle,
	kind:       u32,
}

wait_iocp_batch :: proc(iocp: win.HANDLE, entries: []win.OVERLAPPED_ENTRY) -> (removed: u32, ok: bool) {
	if len(entries) == 0 {
		return 0, false
	}
	n: win.c_ulong
	if !win.GetQueuedCompletionStatusEx(iocp, &entries[0], win.c_ulong(len(entries)), &n, win.INFINITE, true) {
		return 0, false
	}
	return u32(n), true
}

op_from_entry :: proc(entry: win.OVERLAPPED_ENTRY) -> ^Op_Context {
	if entry.lpOverlapped == nil {
		return nil
	}
	return (^Op_Context)(rawptr(entry.lpOverlapped))
}
```

### 10. Compile-Time Backend Selection
**Use when:** Wiring the entry point to exactly one OS backend with zero run-time cost.

Only one of the suffixed files is compiled per build (`#+build` tags stated explicitly, package names per backend package — a backend package named `linux` would collide with `core:sys/linux`, so name them `linux_backend` / `windows_backend`). The samples below are three files of one scratch package; the Linux and Windows backend files each call their own backend package. Checked on `linux_amd64` and with `-target:windows_amd64`.
```odin
package main

import "core:os"

main :: proc() {
	os.exit(run_app(os.args[1:]))
}
```
```odin
#+build linux
package main

import platform "platform/linux"

run_app :: proc(args: []string) -> int {
	return platform.run(args)
}
```
```odin
#+build windows
package main

import platform "platform/windows"

run_app :: proc(args: []string) -> int {
	return platform.run(args)
}
```

---

## FFI Boundaries

### 11. Strict C Callback Boundary (`proc "c"` & `proc "contextless"`)
**Use when:** OS or C code calls back into Odin — a window procedure, a TLS callback — without corrupting Odin's `context` or keeping a borrowed `cstring`.

A callback that needs no Odin context is `proc "contextless"`. One that allocates or logs is `proc "c"` and restores the stored context explicitly as its first step. Convert `cstring` to `string` immediately at the boundary, and validate the data pointer before dereferencing it, like any other untrusted input.
```odin
import "base:runtime"

Backend_State :: struct {
	ctx: runtime.Context,
}

on_ping :: proc "contextless" (data: rawptr, serial: u32) {
	_ = data
	_ = serial
}

on_menu_name :: proc "c" (data: rawptr, name_cstr: cstring) {
	state := (^Backend_State)(data)
	context = state.ctx
	name := string(name_cstr)
	_ = name
}
```

### 12. Lazy System Library Binding (`core:dynlib`)
**Use when:** The Linux window backend needs a system library such as `libwayland-client.so.0` only when a window first opens.

Field names are the C symbol names minus the `wl_` prefix; `__handle` holds the library. Loading happens on first use, never at start-up, and failure is a returned `false` the caller reports — the service and engine keep working without it. Verify symbol names against the system header before relying on them; the compiler cannot.

**Corrected after the memory audit (T3):** never accept a partial symbol table. Require the *exact* expected count and check every proc pointer for nil before first use — a missing symbol is a nil-proc call waiting to happen. On failure, unload and zero the struct so reuse starts clean.
```odin
import "core:dynlib"

Wayland_API :: struct {
	__handle:           dynlib.Library,
	display_connect:    proc "c" (name: cstring) -> rawptr,
	display_disconnect: proc "c" (display: rawptr),
}

@(require_results)
load_wayland_api :: proc(api: ^Wayland_API) -> bool {
	count, _ := dynlib.initialize_symbols(api, "libwayland-client.so.0", "wl_")
	if count != 2 || api.display_connect == nil || api.display_disconnect == nil {
		_ = dynlib.unload_library(api.__handle)
		api^ = {}
		return false
	}
	return true
}
```

---

## Errors, Persistence, Streams, IPC & Concurrency

### 13. Unified Union Error & Rollback `defer` (`or_return` / `#shared_nil`)
**Use when:** Loading a state file spans file I/O, allocation and validation, and partial state must be rolled back on failure.

One named `Error` union covers domain, OS and allocator failures. The `defer` deletes the buffer unless the named `err` is still `nil` at return — successful loads hand the buffer to the caller, failed ones free it. The header length is decoded byte by byte and capped before anything sizes itself from it.

**Corrected after the memory audit (T1-07):** for a *file* load, enforce the size bound via `os.file_size` **before** reading. Reading the whole file first sizes the allocation from the corrupt file itself; a header cap checked afterwards is too late. Open, size-check against a whole-file cap, then read from the open file.
```odin
import "base:runtime"
import "core:os"

State_Error :: enum {
	None,
	Bad_Magic,
	Truncated,
	Too_Large,
}

Error :: union #shared_nil {
	State_Error,
	os.Error,
	runtime.Allocator_Error,
}

STATE_MAGIC :: "ODINst01"
MAX_STATE_HEADER :: 1024 * 1024
MAX_STATE_BYTES :: 64 * 1024 * 1024

@(require_results)
load_state_bytes :: proc(path: string, allocator := context.allocator) -> (buf: []byte, err: Error) {
	f, ferr := os.open(path, {.Read})
	if ferr != nil { return nil, ferr }
	defer os.close(f)
	if size, serr := os.file_size(f); serr != nil || size > MAX_STATE_BYTES {
		return nil, State_Error.Too_Large
	}
	raw := os.read_entire_file_from_file(f, allocator) or_return
	defer if err != nil {
		delete(raw, allocator)
	}
	if len(raw) < len(STATE_MAGIC) + 4 {
		return nil, State_Error.Truncated
	}
	if string(raw[:len(STATE_MAGIC)]) != STATE_MAGIC {
		return nil, State_Error.Bad_Magic
	}
	declared := u32(raw[len(STATE_MAGIC)]) | u32(raw[len(STATE_MAGIC) + 1]) << 8 | u32(raw[len(STATE_MAGIC) + 2]) << 16 | u32(raw[len(STATE_MAGIC) + 3]) << 24
	if int(declared) > MAX_STATE_HEADER {
		return nil, State_Error.Too_Large
	}
	return raw, nil
}
```

### 14. Crash-Safe Atomic Save (`core:os` 2026 API)
**Use when:** Writing a state file, an index or settings, so a crash never leaves a half-written file.

Write to a temp file in the same directory, `os.sync` it, close it, then rename over the final path (rename within one directory is atomic on Windows and Linux). On any error the `defer` removes the temp file; after a successful rename it must not — the `closed` flag and the named `err` between them guarantee exactly one of those happens.
```odin
import "core:os"

@(require_results)
save_atomic :: proc(dir, final_path: string, payload: []byte) -> (err: os.Error) {
	tmp := os.create_temp_file(dir, ".odin-tmp-*") or_return
	tmp_path := os.name(tmp)
	closed := false
	defer {
		if !closed {
			_ = os.close(tmp)
		}
		if err != nil {
			_ = os.remove(tmp_path)
		}
	}

	_, err = os.write(tmp, payload)
	if err != nil {
		return err
	}
	os.sync(tmp) or_return
	os.close(tmp) or_return
	closed = true
	return os.rename(tmp_path, final_path)
}
```

### 15. Bounded Stream Copy (`core:io`)
**Use when:** Copying a response body or an IPC payload into a file or buffer with a hard limit.

`max_bytes` is the caller's bound — the remaining length of the range being received, never a server-declared total trusted on its own. The copy uses one fixed stack buffer, writes each chunk in full, and treats a zero-length read with no error as `No_Progress` instead of spinning. Every error propagates with the byte count reached so far.
```odin
import "core:io"

copy_bounded :: proc(dst: io.Writer, src: io.Reader, max_bytes: i64) -> (total: i64, err: io.Error) {
	if max_bytes < 0 {
		return 0, .Negative_Count
	}
	buf: [16 * 1024]byte
	for total < max_bytes {
		want := min(i64(len(buf)), max_bytes - total)
		n, rerr := io.read(src, buf[:want])
		if n < 0 {
			return total, .Negative_Read
		}
		if n > 0 {
			_, werr := io.write_full(dst, buf[:n])
			if werr != nil {
				return total, werr
			}
			total += i64(n)
		}
		if rerr == .EOF {
			return total, nil
		}
		if rerr != nil {
			return total, rerr
		}
		if n == 0 {
			return total, .No_Progress
		}
	}
	return total, nil
}
```

### 16. Bounded IPC Message Framing — Two-Process IPC
**Use when:** Two cooperating processes (for example a resident service and an on-demand UI process, or a stdio relay) exchange length-prefixed frames over a socket or pipe.

The header is 4 bytes, assembled and decoded byte by byte — explicit little-endian, never a transmute of untrusted bytes — and rejected above `MAX_FRAME_BYTES` before any allocation is sized from it. `frame_read` allocates exactly the declared payload with the caller's allocator and rolls it back on error; `frame_write` refuses an oversized payload before writing anything.

**Corrected after the memory audit (T4-01/T1-07):** allocate-then-read is safe only on a live stream whose bytes are coming anyway. For a *file* or a parent-bounded body, also prove the declared size against the bytes actually present (remaining input / parent box) *before* `make` — a hostile file sizes the allocation otherwise. See pattern 21. Framing carries bytes only: message types (`Hello`, snapshots, commands, greeting handoffs) are core unions parsed after framing, in a temp or session arena. Framing must not change the wire format for valid messages.
```odin
import "base:runtime"
import "core:io"

MAX_FRAME_BYTES :: 1024 * 1024

Frame_Error :: enum {
	None,
	Too_Large,
}

Error :: union #shared_nil {
	Frame_Error,
	io.Error,
	runtime.Allocator_Error,
}

encode_len :: proc "contextless" (n: u32, out: ^[4]byte) {
	out[0] = byte(n)
	out[1] = byte(n >> 8)
	out[2] = byte(n >> 16)
	out[3] = byte(n >> 24)
}

decode_len :: proc "contextless" (header: [4]byte) -> (n: u32, ok: bool) {
	n = u32(header[0]) | u32(header[1]) << 8 | u32(header[2]) << 16 | u32(header[3]) << 24
	return n, n <= MAX_FRAME_BYTES
}

@(require_results)
frame_write :: proc(w: io.Writer, payload: []byte) -> (err: Error) {
	if len(payload) > MAX_FRAME_BYTES {
		return Frame_Error.Too_Large
	}
	header: [4]byte
	encode_len(u32(len(payload)), &header)
	_, werr := io.write_full(w, header[:])
	if werr != nil {
		return werr
	}
	_, werr = io.write_full(w, payload)
	if werr != nil {
		return werr
	}
	return nil
}

@(require_results)
frame_read :: proc(r: io.Reader, allocator := context.allocator) -> (payload: []byte, err: Error) {
	header: [4]byte
	if _, rerr := io.read_full(r, header[:]); rerr != nil {
		return nil, rerr
	}
	n, ok := decode_len(header)
	if !ok {
		return nil, Frame_Error.Too_Large
	}
	payload = make([]byte, int(n), allocator) or_return
	defer if err != nil {
		delete(payload, allocator)
	}
	if _, rerr := io.read_full(r, payload); rerr != nil {
		return nil, rerr
	}
	return payload, nil
}
```

### 17. Guarded Concurrency & Atomics (`core:sync`)
**Use when:** A counter or stop flag is shared between the service loop and a worker or signal path, under `-vet-atomic-access`.

Plain counters sit under a mutex guard and are only touched inside it; the lock is never held across socket or file I/O. The stop flag is written with Release and read with Acquire, so the store publishes the stop and the load observes it — that pairing is the ordering contract, stated here because the code must repeat it. The byte counter is Relaxed: it publishes no other data, so no ordering beyond the atomic value itself is needed.

**Drain before stop (audit relay fix 49da0c1):** a stop flag must not be checked *before* a blocking socket read. `shutdown()` wakes the reader only after already-queued data, so the read decides how stop applies: socket legs drain queued frames first, then see EOF/stop; stdio legs check the flag inside their own poll loop. Checking stop in the shared pump loop dropped queued replies and hung the peer.

**Queue ownership (audit T2, pattern 26):** when producers hand owned payloads to a worker thread through a coalescing queue, the push contract — ownership transfers in *every* path, the coalesced loser is destroyed — is load-bearing. See pattern 26.
```odin
import "core:sync"

Service_State :: struct {
	mu:                 sync.Mutex,
	running:            bool,
	tasks_running:     int,
	bytes_done:         i64,
}

increment_tasks :: proc(s: ^Service_State) {
	if sync.mutex_guard(&s.mu) {
		s.tasks_running += 1
	}
}

request_stop :: proc "contextless" (s: ^Service_State) {
	sync.atomic_store_explicit(&s.running, false, .Release)
}

is_running :: proc "contextless" (s: ^Service_State) -> bool {
	return sync.atomic_load_explicit(&s.running, .Acquire)
}

add_bytes_done :: proc "contextless" (s: ^Service_State, n: i64) {
	sync.atomic_add_explicit(&s.bytes_done, n, .Relaxed)
}
```
---

## Memory Audit Patterns (2026-12, patterns 18–25)

Added from the memory audit (T1–T4). Every snippet
below was checked with `odin check -no-entry-point` and the `AGENTS.md`
vet flags against `/usr/local/Odin/core`.

### 18. Publish-Then-Destroy Parser Ownership
**Use when:** A parser/decoder builds owned children incrementally and can fail halfway (bencode/DHT trees, mux track tables, settings rows).

Store each allocation into the result struct the instant it exists, so the one destroy proc owns everything at every return. On transfer, zero the source fields so the same destroy is safe on both sides. Pair every `strings.Builder` with `builder_destroy` immediately — cloning its string is not an ownership transfer.
```odin
import "base:runtime"
import "core:strings"

Thing :: struct {
	items: [dynamic]string,
}

thing_destroy :: proc(t: ^Thing, alloc: runtime.Allocator) {
	for s in t.items {
		if len(s) > 0 { delete(s, alloc) }
	}
	delete(t.items)
	t^ = {}
}

@(require_results)
parse_thing :: proc(names: []string, alloc: runtime.Allocator = context.allocator) -> (res: Thing, err: runtime.Allocator_Error) {
	b := strings.builder_make(alloc) or_return
	defer strings.builder_destroy(&b)
	_ = strings.to_string(b)
	res.items, err = make([dynamic]string, 0, alloc)
	if err != nil { return {}, err }
	defer if err != nil { thing_destroy(&res, alloc) }
	for n in names {
		c, cerr := strings.clone(n, alloc)
		if cerr != nil { err = cerr; return {}, err }
		append(&res.items, c)
	}
	return res, nil
}
```
**Two decoder tiers (audit T2):** heap-tier decoders use this pattern. Arena-tier decoders (per-frame IPC decode) allocate in the caller's temp arena and free nothing individually — correct only while every caller resets that arena per frame, and a leak the moment a heap caller appears (T2-18). Name the tier on the proc (`// Arena-tier: allocations belong to the caller's per-message arena`) and never mix tiers in one proc; validation-after-decode returns must destroy under the heap tier.

**Trap it avoids:** freeing the container but forgetting the children already stored in a *local* accumulator (T1-01, T1-02), copy-alias-then-overwrite double-frees (T3-10), builder-buffer leaks (T4-06), forgotten remainders (T4-05). Guide §1.

### 19. Clone-Before-Free Replacement
**Use when:** Long-lived state (a string, snapshot, row set, keymap) is replaced by a new version that can fail to allocate.

Build/clone the replacement completely; only on success free the old value and install the new. On failure the old state stays fully valid. Map headers copied out of a parent (`obj["limits"]`) must be written back after editing — growth rehashes only the copy.
```odin
import "base:runtime"
import "core:strings"

State :: struct {
	raw:   string,
	alloc: runtime.Allocator,
}

replace_raw :: proc(state: ^State, raw: string) -> bool {
	cloned, err := strings.clone(raw, state.alloc)
	if err != nil { return false } // old value still valid
	if len(state.raw) > 0 { delete(state.raw, state.alloc) }
	state.raw = cloned
	return true
}
```
**Trap it avoids:** delete-then-clone leaving a dangling pointer on allocation failure (T3-11, T2-10), use of already-deleted temporaries (T2-03), edited map copies orphaned from their parent (T3-12). Exception with a maintenance trap: settings load keeps snapshot-and-free-replaced for now (T2-02; every new heap `Settings` field must be added to `settings_free_replaced`). That exception is only safe because Settings' heap fields are enumerable in one destroy proc; for a parser with nested owned trees, parse-into-zero plus absent-key fill is the better buy. Guide §4.

### 20. A Retained Frame Owns Its Buffer — Temp Never Retains
**Use when:** A reader keeps a half-read frame/body on a connection across `.Would_Block` retries or event batches, or any value must live past a `free_all`.

The retained body is allocated once with the persistent (heap/session) allocator and stored on the connection next to that allocator. A resumed call must use the *same* allocator it started with; reject a mismatch instead of silently reinterpreting it. Temp (`context.temp_allocator`) is for values consumed inside the current batch only.
```odin
import "base:runtime"

Frame_Error :: enum {
	None,
	Allocator_Mismatch,
}

Conn :: struct {
	body:       []byte,
	body_alloc: runtime.Allocator,
}

resume_frame :: proc(c: ^Conn, alloc: runtime.Allocator) -> Frame_Error {
	if c.body != nil && c.body_alloc.procedure != alloc.procedure {
		return .Allocator_Mismatch // first call owns the buffer
	}
	c.body_alloc = alloc
	return .None
}
```
**Trap it avoids:** the critical T2-01 use-after-free — retained frame bodies in the temp arena, freed by the per-batch `free_all`, then overwritten by the next batch's scratch. Also the silent-resume-allocator reinterpretation (T3 site 4). Guide §3.

### 21. Bound Counts by Bytes Actually Present
**Use when:** Any count, length, span or depth arrives from a file, socket or peer — especially a count of entries that may consume zero bytes each.

Before allocating or appending, prove `count ≤ bytes_present ÷ bytes_each_entry_consumes`, with the divisor provably ≥ 1. If an entry can consume 0 (flagless samples), bound by total input bytes left or an absolute cap — never by nothing. Count *every* unit the input can multiply (continuation lines, trailers), cap *every* variant of a union and *every* size-like parameter (widths, generated spans), and cap `os.file_size` before reading a file whole (pattern 13).
```odin
Frame_Error2 :: enum {
	None,
	Bad_Count,
}

bound_count :: proc(count, remaining, data_pos, input_end: int, entry_bytes, default_size: u64) -> (int, Frame_Error2) {
	n := count
	if entry_bytes > 0 {
		if u64(n) > u64(remaining) / entry_bytes { return 0, .Bad_Count }
	} else {
		allowed := u64(input_end - data_pos) / max(default_size, 1)
		if u64(n) > allowed { n = int(allowed) }
	}
	return n, .None
}
```
**Trap it avoids:** ~20 input bytes forcing gigabytes (T4-01), header caps bypassed by fold/trailer lines (T1-04, T1-05), a span cap covering only one range kind (T4-02), width-as-allocation-size (T4-03), unbounded variant nesting (T3-02) and unbounded rejection loops (T4-04). Guide §10.

### 22. Cache Cap and Flush Contract
**Use when:** Adding any cache, pool or accumulator that retains memory across calls.

Give it a named `MAX_*` constant and a stated at-cap policy (drop, evict oldest, refuse wrap while referenced) in the same file. Product-check dimensions in `i64` before allocating. A whole-cache flush must never invalidate a slice that escapes the call; if callers must consume immediately (before the next miss/flush), say so on the proc.
```odin
ICON_PIXELS_MAX :: 268435455
ICON_CACHE_MAX :: 64

cache_insert :: proc(count: ^int, w, h: i32) -> bool {
	if i64(w) * i64(h) > ICON_PIXELS_MAX { return false }
	if count^ >= ICON_CACHE_MAX { return false } // full: drop, never grow
	count^ += 1
	return true
}
```
**Trap it avoids:** uncapped growth (T2-04 tab watches; T2-16 pending opens, still open), dimension products accepting gigabytes (T3-14), and arena-flush invalidating masks returned earlier (T3 icon cache — safe only under immediate consumption). Guide §5.

### 23. Supersede Handles; Detach Before Destroy
**Use when:** A slot holds an fd, mmap, protocol object or arena-backed record that can be replaced, and when destroying a registered object.

Invalid handle is `-1`/nil/`opened == false`, never fd 0 by accident, and the zero struct closes nothing. Superseding means epoll-DEL/remove + close the old handle *before* installing the new. Destroy detaches the entry from its registry first, then destroys the backing store, then zeroes the struct; destroy is idempotent.
```odin
import "core:sys/linux"

install_fd :: proc(epfd: linux.Fd, old: ^linux.Fd, fd: linux.Fd) {
	if old^ >= 0 { // supersede, never overwrite a live handle
		_ = linux.epoll_ctl(epfd, .DEL, old^, nil)
		_ = linux.close(old^)
	}
	old^ = fd
}
```
**Trap it avoids:** a zero window closing stdin (T3-06), overwritten clip fds leaking fd + epoll registration (T3-08), and registry entries dangling into a destroyed arena after a failed create (T3-05). Guide §12.

### 24. Borrowed View Contract
**Use when:** Returning a slice/string that borrows from caller input, a static table or a C owner's memory instead of owning a copy.

Name the lender and the expiry on the type *and* the proc ("views die with the parent buffer", "valid until unload destroys the owner"). Clone at the exact point a view must be retained. `transmute([]byte)str` is a read-only loan only, commented with its lender; never write through it, never reinterpret untrusted bytes as integers. Owned returns are exact-size clones, never a shrunk view into a larger allocation.
```odin
import "base:runtime"
import "core:strings"

// Box_View.body slices into the caller's buffer; it dies with that
// buffer. Copy out (clone_view) anything that must outlive it.
Box_View :: struct {
	body: []byte,
}

clone_view :: proc(v: Box_View, alloc: runtime.Allocator) -> string {
	cloned, err := strings.clone(string(v.body), alloc)
	if err != nil { return "" }
	return cloned
}
```
**Trap it avoids:** views escaping into long-lived structs (mux/bencode parser discipline), free-by-shrunk-length accidents and literal-into-owned-slot double-frees (T3-09), and borrowed C strings dangling when a sibling owner is freed early (text `Font.file`). Guide §§2, 9. Temp-returning helpers (audit T2: `json_quote`, `concat_temp_strs`) must say “temp — clone in this expression” in their name or first comment line, and take an allocator parameter like their siblings; a signature that hides temp ownership is a dangling string for the next caller.

### 25. Range-Check Before Every Cast; Free What Errors Carry
**Use when:** Converting a float, wide integer or untrusted length to `int`/`u32`/a slice size, and when a library call returns an error struct.

Reject NaN, out-of-range and fractional values *before* casting — an out-of-range float-to-int cast is undefined behaviour, not a clamp, and integrality checked after the cast is meaningless. Stdlib/library error values can own allocations (e.g. unmarshal field names): free what they carry with the allocator that made them, on every failure path.
```odin
import "core:math"

float_to_int :: proc(f: f64) -> (int, bool) {
	if math.is_nan(f) || f < f64(min(int)) || f >= 9223372036854775808.0 {
		return 0, false
	}
	v := int(f)
	if f64(v) != f { return 0, false } // fractional: reject, never truncate
	return v, true
}
```
**Trap it avoids:** `1e300` reaching a `u64` cast (T2-08), fractional truncation (T2-09), wrapping category ids (T2-13), and leaked error-carried strings per failed decode (T2-05). Guide §11.
### 26. Ownership-Transferring Queue (Clone at Production, Destroy the Loser)
**Use when:** Producer threads hand owned payloads to worker threads through a queue, especially a coalescing queue keyed by id (job events, progress updates), where a newer event supersedes an older queued one.
Producers clone into the event before pushing; the push takes ownership of the event in *every* path — coalescing destroys the superseded payload under the queue lock and adopts the new one, a drop destroys the event, never both, never neither. Workers destroy after applying. Thread handles are stored before the worker can be observed finished, and every thread is joined before the queue or its payloads are freed.
```odin
import "base:runtime"
import "core:sync"

Job_Event :: struct {
	id:   u64,
	text: string,
}

Jobs :: struct {
	mu:    sync.Mutex,
	queue: [dynamic]Job_Event,
}

event_destroy :: proc(e: Job_Event, alloc: runtime.Allocator) {
	if len(e.text) > 0 { delete(e.text, alloc) }
}

queue_push :: proc(mgr: ^Jobs, event: Job_Event, alloc: runtime.Allocator) {
	sync.mutex_lock(&mgr.mu)
	defer sync.mutex_unlock(&mgr.mu)
	for &old in mgr.queue {
		if old.id == event.id {
			event_destroy(old, alloc) // destroy the loser exactly once
			old = event              // ownership transferred, never both
			return
		}
	}
	append(&mgr.queue, event)
}
```
**Trap it avoids:** leaked superseded payloads and double-frees on coalesce/drop paths (T2 http_job queue, the scope's concurrency exemplar), free-before-join use-after-free in the worker's next push, and thread-handle leaks from assigning the handle after the worker finished. Stack job structs remain right for request/response hops with an unconditional join on every path. Guide §8.

---

## Sans-I/O Parsing

### 27. Sans-I/O Parser: `(consumed, Status)` Over Borrowed Views
**Use when:** A protocol head or frame is parsed from bytes already in memory, and the caller owns buffering, I/O and storage.

The parser returns how many bytes it consumed and a `Status`: `Complete`, `Incomplete`, `Invalid`, `Too_Many_Headers` or `Too_Large`. Every string is a borrowed view into the input, and the caller supplies the header array (its length is the header limit). `last_len` tells a resumed parse where the previous call ended, so `quick_check` only rescans the tail. The procedures are `proc "contextless"`: no allocator, no I/O, no globals. `finish_status` turns `Incomplete` into `Too_Large` once the head limit is reached. The WebSocket codec has the same shape: `feed` takes one chunk and returns `(consumed, event, err)`. The caller advances by `consumed` and calls again until `Need_More` with the whole chunk consumed. `frame_header_decode` is the stateless header step under it.
```odin
Status :: enum {
	Complete,
	Incomplete,
	Invalid,
	Too_Many_Headers,
	Too_Large,
}

parse_request :: proc "contextless" (buf: []byte, out: ^Request_Line, headers: []Header, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed: int, status: Status) #no_bounds_check {
	// ...
	work, cap := limit_head(buf, max_head)
	if ok, qs := quick_check(work, len(buf), cap, last_len); !ok {
		return 0, qs
	}
	// ...
	end, hcount, hstatus := parse_headers_at(work, pos, headers)
	out.header_count = hcount
	return end, finish_status(hstatus, len(buf), cap)
}
```
**Evidence:** `net/http/parse/parse.odin` (`quick_check` :79, `finish_status` :117, `parse_request` :333); `net/ws/codec/codec.odin:3-18` (feed contract) and `:317` (`feed`); `net/ws/codec/frame.odin:119` (`frame_header_decode`). `request/small` 20.68 ns/op; the parser is 5.2% of a full loopback socket read (`docs/benchmarks.md`, "What it shows about the cost of the protocol/I-O split").

### 28. Zero-Copy Fast Path, Copy Only on a Split
**Use when:** Most inputs arrive whole in the receive buffer, and only a split head must be kept between reads.

With no partial head stored, parse straight from the receive buffer and hand out views, so nothing is copied. Only an `Incomplete` result appends the bytes to `head_buf`. Later reads parse the joined buffer with `old_len` as the resume hint. The stored head is bounded by `max_head_bytes`; at the bound the server answers 431 and closes.
```odin
	if len(x.head_buf) == 0 {
		n, status := parse.parse_request(buf, line, storage, 0, max_head)
		switch status {
		case .Complete:
			hdrs^ = storage[:line.header_count]
			return n, .Ready
		case .Incomplete:
			if !dyn_append_bytes(&x.head_buf, buf, c.server.allocator) {
				// ...
			}
			arm_header_timer(c)
			return len(buf), .Need_More
		// ...
		}
	}
	old_len := len(x.head_buf)
	remain := max_head - old_len
	if remain <= 0 {
		send_error_close(c, 431)
		return 0, .Stop
	}
	// ...
	n, status := parse.parse_request(x.head_buf[:], line, storage, old_len, max_head)
```
**Evidence:** `net/http/server/input.odin:45-100`.

### 29. One Owned Block per Parsed Response
**Use when:** A parsed head must outlive the connection buffer but should cost one allocation, not one per header.

Sum the byte need first, then make one `mem.alloc_bytes` block aligned for `Header`. The header array sits at the start of the block and the strings in the tail, and the block is stored in `owned_storage`. `free_response` frees that single block. A caller-built response with `owned_storage` nil is not freed.
```odin
// --- net/http/head.odin
	total := len(line.reason)
	for i in 0 ..< count {
		total += len(headers[i].name) + len(headers[i].value)
	}
	header_bytes := count * size_of(Header)
	block, aerr := mem.alloc_bytes(header_bytes + total, align_of(Header), allocator)
	// ...
	resp.owned_storage = block
	// block is aligned to align_of(Header) and holds at least header_bytes;
	// the header array lives at the start and strings in the tail.
	header_ptr := cast([^]Header)raw_data(block)
	out_headers := header_ptr[:count]
	// ...
	resp.headers = out_headers
	return resp, nil

// --- net/http/types.odin
free_response :: proc(resp: Response, allocator := context.allocator) {
	if len(resp.owned_storage) > 0 {
		runtime.delete(resp.owned_storage, allocator)
	}
}
```
**Evidence:** `net/http/types.odin:155-175` (`owned_storage`, `free_response`); `net/http/head.odin:218` (the one `mem.alloc_bytes`). Allocations per head: 1.

### 30. Exact-Length Pass, Then Write Into a Stack Buffer
**Use when:** A message head is built into a fixed buffer, and a truncated send must be impossible.

First compute the exact length with overflow-checked adds (`head_length_add`). Build into a 1 KiB stack buffer when it fits, otherwise into a block from the connection allocator. A fixed-capacity `strings.Builder` silently drops bytes past its size, so if the written length differs from the computed one, refuse to send.
```odin
head_length_add :: proc "contextless" (total: ^int, amount: int) -> bool {
	if amount < 0 || total^ > max(int) - amount {
		return false
	}
	total^ += amount
	return true
}

// ...
	head_len, len_ok := request_head_length(req, parsed, want_decode, caller_accept_encoding)
	// ...
	stack_head: [1024]byte
	if head_len <= len(stack_head) {
		b := strings.builder_from_bytes(stack_head[:head_len])
		write_request_head(&b, req, parsed, want_decode, caller_accept_encoding)
		head = strings.to_string(b)
	} else {
		// ... heap block from conn.allocator, same builder
	}
	// The fixed-capacity builder drops bytes past head_len, so a length
	// mismatch would send a truncated head: refuse instead.
	if len(head) != head_len {
		return Http_Error.Bad_State
	}
```
**Evidence:** `net/http/request.odin:52` (`head_length_add`), `:85` (`request_head_length`), `:242-270`. Commit 58bfa30: 100,000 requests peak at 3.7-3.9 MB RSS instead of growing 21-34 MB.

### 31. Pre-Size From Content-Length, Else Grow Geometrically and Shrink Once
**Use when:** A whole body is read into one owned slice, and its length may or may not be known.

A known `Content-Length` is allocated once and read in place (`body_read_all_exact`). An unknown length starts at 8 KiB and doubles up to the cap. The old block is freed right after the filled prefix is copied, so two full bodies are never alive together. `body_read_all_finish` shrinks once to the exact size.
```odin
grow_body_buffer :: proc(buf: []u8, filled: int, limit: int, allocator: runtime.Allocator) -> ([]u8, Error) {
	old_cap := len(buf)
	new_cap := 8192
	// ...
	if old_cap > 0 {
		if old_cap > limit / 2 {
			new_cap = limit
		} else {
			new_cap = old_cap * 2
		}
	}
	// ...
	next, aerr := make([]u8, new_cap, allocator)
	// ...
	if filled > 0 {
		copy(next, buf[:filled])
	}
	if buf != nil {
		runtime.delete(buf, allocator)
	}
	return next, nil
}
```
**Evidence:** commit b8abeb0: 1 GiB `get` 53 -> 1,435 MB/s, peak RSS 2.0 -> 1.0 GiB. `net/http/body.odin:487` (`body_read_all_exact`), `:527` (`body_read_all_finish`), `:550` (`body_read_all_growing`); `net/http/redirect.odin:160` (`grow_body_buffer`).

### 32. SIMD Scan With a Masked Overlapping Tail
**Use when:** A hot byte scan finds the first byte outside a class (token, header value) in a parser.

Load 16 bytes at a time with unaligned loads and turn the comparison into a bit mask with `simd_extract_msbs`. For the last partial block, load the final 16 bytes of the buffer (`base = n - 16`) and mask off the lanes already scanned, instead of a scalar tail. A `@(rodata)` 256-entry table is the fallback for rare bytes and for targets without hardware SIMD. Each `#no_bounds_check` loop carries a comment that proves `i + 16 <= n` and the tail base. `mask_apply` (WebSocket unmask) uses the same idea as a 32, 16, 8, 4 byte ladder with a scalar tail.
```odin
@(private, rodata)
token_table := [256]u8{
	// ...
}

// Bounds: main loops require i+16 <= n; the tail load uses base = n-16
// which is in bounds for n >= 16, and lanes before start are masked off.
// Caller buffer is immutable during the scan; loads are unaligned.
scan_token :: #force_inline proc "contextless" (buf: []byte, start: int) -> int #no_bounds_check {
	// ...
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(i)))
			bits := ~transmute(u16)intrinsics.simd_extract_msbs(scan_token16_valid(v))
			// ...
			i += 16
		}
		if i < n && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base_ptr + uintptr(base)))
			xbits := u32(~transmute(u16)intrinsics.simd_extract_msbs(scan_token16_valid(v)))
			xbits &= (u32(0xFFFF) << uint(i - base))
			// ...
		}
```
**Evidence:** `net/http/parse/scan.odin:6-140`; `net/ws/codec/frame.odin:38` (`mask_apply`): parse+unmask 28.5 GB/s at 4 KiB (`docs/benchmarks.md`). Commit dee9413 (vs picohttpparser `-O3 -msse4.2`: `request/small` 24.4 vs 38.9 ns); fuzz tests are clean under `-sanitize:address`.

---

## Event Loop Internals

### 33. Fixed Slot Table With `u64` Generational Handles and Inline Extension Storage
**Use when:** A hot table of sockets has a fixed capacity, and each socket needs a few bytes of caller state without a second allocation.

One non-zeroed block holds all slots at a fixed stride: a small `Slot` header, then `ext_size` bytes of inline per-socket storage, 16-byte aligned. A `Socket` is a `u64` of `generation << 32 | index`. `lookup` rejects an index out of range, a stale generation, or a closed slot. Freed slots form an intrusive free list through `Slot.next`; `adopt` rejects a full table with `.Capacity` before incrementing `l.used`, and captures a reused slot's generation before overwriting it, then bumps it. This is the fixed-capacity alternative to `core:container/handle_map` (pattern 6). `loop_init` allocates only the slot table (`capacity * stride`); the shared receive and cork buffers are separate lazy allocations on first receive and first small corked write, independently, and `loop_destroy` frees whichever were allocated. `storage_bytes` counts the `Loop` value, slot table, live queues and activated buffers only.
```odin
// --- net/loop/socket.odin
lookup :: proc(l: ^Loop, s: Socket, closed := false) -> ^Slot {
	i := u32(u64(s) & 0xffff_ffff)
	if l == nil || owner != l || i == 0 || i > u32(l.used) {
		return nil
	}
	p := slot(l, i)
	if p.gen != u32(s >> 32) || p.kind == .Free || (!closed && p.kind == .Closed) {
		return nil
	}
	return p
}

adopt :: proc(l: ^Loop, ctx: ^Context, fd: FD, kind: Kind) -> (Socket, Error) {
	if l.free_head == 0 && l.used == l.capacity {
		backend_close(fd)
		return 0, .Capacity
	}
	// ... i is l.free_head, or a new index from l.used
	i := l.free_head
	gen := u32(0)
	if i == 0 {
		l.used += 1
		i = u32(l.used)
	} else {
		p := slot(l, i)
		l.free_head = p.next
		gen = p.gen
	}
	p := slot(l, i)
	p^ = {ctx = ctx, fd = fd, kind = kind, gen = gen + 1, local = kind == .Paired}
	s := Socket(u64(p.gen) << 32 | u64(i))
	// ...
}
```
**Evidence:** `lib/net/loop/socket.odin` (`adopt`, `storage_bytes`); `lib/net/loop/loop.odin` (`alloc_receive_buffer`, `alloc_cork_buffer`, `loop_init`, `loop_destroy`); `lib/net/loop/loop_test.odin` (`test_lazy_buffers_and_accounting`, `test_lazy_buffer_allocation_failure_recovers`); `tools/bench_loop/main.odin` (`storage_check`); [docs/benchmarks.md](../../docs/benchmarks.md). Linux amd64, 10,000 idle TCP pairs, 20,001 slots, ext=0: RSS delta unchanged at 64.10 B/endpoint; total reserved including `Loop` is 64.84 B/endpoint (1,296,832 B) before shared buffers activate, down from 91.88 B/endpoint. First receive adds 524,352 B, first small cork adds 16,384 B (1,837,568 B both live). Reserved accounting is not resident RSS; see [docs/benchmarks.md](../../docs/benchmarks.md).

### 34. Close Before the Callback, Reclaim After Dispatch
**Use when:** A callback may close sockets, including its own, while the loop still holds events that name them.

`retire` closes the descriptor and marks the slot `Closed` at once, so every later `lookup` fails and no new I/O happens. The slot goes on `closed_head` instead of being freed, so `on_close` still sees valid slot storage and extension. `reclaim` frees queues and returns slots to the free list, and `close` calls it only outside dispatch. A slot whose generation reaches `max(u32)` is never reused.
```odin
retire :: proc(l: ^Loop, s: Socket, p: ^Slot, notify: bool) {
	backend_close(p.fd)
	p.kind = .Closed
	p.next = l.closed_head
	l.closed_head = u32(u64(s) & 0xffff_ffff)
	// ...
	if notify && p.ctx.on_close != nil {
		p.ctx.on_close(l, s)
	}
}

reclaim :: proc(l: ^Loop) {
	for l.closed_head != 0 {
		i := l.closed_head
		p := slot(l, i)
		l.closed_head = p.next
		// ... free p.queue
		p^ = {gen = p.gen, next = l.free_head}
		if p.gen != max(u32) {
			l.free_head = i
		}
	}
}
```
**Evidence:** `net/loop/socket.odin` (`retire` :154, `close` :173, `reclaim` :183).

### 35. Lazy, Bounded, Geometric Backpressure Queue, Freed at Sweep
**Use when:** Most writes complete directly, so a per-connection write queue must cost nothing until a write is only partly sent.

The queue is `nil` until the first partial write. `queue_reserve` then allocates 1 KiB and doubles up to `max_backpressure`, the hard cap behind `.Backpressure`. If allocation fails, the old queue is left untouched. A drained queue stays allocated for the next burst, and the timeout `sweep` frees it if the socket is still empty. `send_tail` first compacts the queued bytes to the front when that is enough, before it reserves.
```odin
// --- net/loop/write.odin
queue_reserve :: #force_no_inline proc(l: ^Loop, p: ^Slot, need: int) -> bool {
	limit := p.ctx.max_backpressure
	// ...
	size := 1024
	if len(p.queue) > 0 {
		if len(p.queue) <= max(int) / 2 {
			size = 2 * len(p.queue)
		} else {
			size = limit
		}
	}
	// ...
	data, err := mem.alloc_bytes_non_zeroed(size, 16, l.allocator)
	// ...
}

// --- net/loop/events.odin (sweep)
		if p.kind != .Closed && p.kind != .Free && p.start == p.end && p.queue != nil {
			delete(p.queue, l.allocator)
			p.queue = nil
		}
```
**Evidence:** `net/loop/write.odin` (`queue_reserve` :19, `send_tail` :197); `net/loop/events.odin` (`sweep` :28). Commit df83367: idle HTTP keep-alive connection 5,312 B -> 119 B.

### 36. Auto-Cork and Gather Send
**Use when:** One callback writes several small pieces (head, body, trailer), and each write would be its own syscall.

`receive` lazily allocates the shared 512 KiB receive buffer on first receive and corks the socket around `on_data`. Only eligible small writes are copied into the 16 KiB cork buffer — those that fit remaining cork space below `CORK_CAPACITY` within `max_backpressure`; larger writes bypass it or gather-send with the cork prefix and no join copy. A failed receive/cork allocation returns `.Allocation` before recv or accepting bytes, leaving the socket live for retry. On Linux the gather send passes `MSG_NOSIGNAL`, so it does not touch the thread signal mask.
```odin
// --- net/loop/events.odin (receive)
		auto := l.corked == 0
		if auto {
			l.corked = s
			l.cork_auto = true
		}
		p.ctx.on_data(l, s, buf[:n])
		if auto && l.corked == s {
			l.corked = 0
			l.cork_auto = false
			if l.cork_len > 0 {
				_ = flush(l, s, p, false)
			}
		}

// --- net/loop/backend_linux.odin
vector_send :: proc(fd: FD, data, prefix: []u8) -> (int, linux.Errno) {
	v := [2]linux.IO_Vec{
		{base = raw_data(prefix), len = uint(len(prefix))},
		{base = raw_data(data), len = uint(len(data))},
	}
	// ...
	return linux.sendmsg(fd, &msg, {.NOSIGNAL})
}
```
**Evidence:** `lib/net/loop/events.odin` (`receive`); `lib/net/loop/write.odin` (`write_corked`, `flush`, `uncork`); `lib/net/loop/backend_linux.odin` (`vector_send`); `lib/net/loop/loop_test.odin` (`test_lazy_buffer_allocation_failure_recovers`). Commit dc90f35: syscalls per request 4.03 -> 2.02; 138k -> 213k req/s at c=64.

### 37. Coarse Timers: `u8` Ticks and One Sweep
**Use when:** Many idle connections need timeouts, but a timer object per connection costs memory and wakeups.

Each slot stores two `u8` countdowns: `short` in 4-second ticks (up to 1,020 s) and `long` in minutes (up to 255). `timeout` rounds up, and zero disables it. One `sweep` per tick walks the slot table, decrements both counters, and fires `on_timeout` or `on_long_timeout`. There is no wheel structure: the table itself is the wheel. The HTTP server arms timers through `arm_timer` and remembers the armed kind in `Conn_State.timer_kind`. The same sweep frees drained backpressure queues (pattern 35).
```odin
// --- net/loop/events.odin
timeout :: proc(l: ^Loop, s: Socket, seconds: int) -> Error {
	p := slot_fast(l, s)
	if p == nil || seconds < 0 || seconds > 1020 {
		return .Invalid
	}
	p.short = u8((seconds + 3) / 4)
	return .None
}

sweep :: proc(l: ^Loop, ticks: u64) {
	// ...
	for i in 1 ..= limit {
		p := slot(l, u32(i))
		// ...
		short := p.short > 0 && ticks >= u64(p.short)
		long := p.long > 0 && minutes >= u64(p.long)
		p.short -= u8(min(ticks, u64(p.short)))
		p.long -= u8(min(minutes, u64(p.long)))
		// ... call on_timeout / on_long_timeout
	}
}
```
**Evidence:** `net/loop/events.odin` (`timeout` :7, `long_timeout` :18, `sweep` :28); `net/http/server/connection.odin:206` (`arm_timer`). Two bytes per slot instead of a timer object.

### 38. Bounded Cross-Thread Defer Ring, Wake Before Enqueue
**Use when:** Other threads must run a callback on the loop thread, without unbounded memory and without a lost wakeup.

`loop_defer` writes into a fixed ring under a short lock and returns `.Capacity` when the ring is full. The wake (a non-blocking `eventfd` write) comes before the enqueue, so a failed wake leaves no job that nobody will notice. The consumer takes the same lock after it drains the `eventfd`. `run_jobs` snapshots the count, then pops one job per lock hold and runs it unlocked.
```odin
loop_defer :: proc(l: ^Loop, run: Hook, data: rawptr = nil) -> Error {
	// ...
	sync.mutex_lock(&l.lock)
	defer sync.mutex_unlock(&l.lock)
	if l.pending == len(l.jobs) {
		return .Capacity
	}
	// The consumer takes the same lock after draining eventfd. A failed
	// nonblocking wake thus leaves no unannounced work in the queue.
	if err := loop_wakeup(l); err != .None {
		return err
	}
	l.jobs[(l.head + l.pending) % len(l.jobs)] = {run, data}
	l.pending += 1
	// ...
}
```
**Evidence:** `net/loop/loop.odin:120` (`loop_defer`), `:147` (`run_jobs`); `net/loop/backend_linux.odin:67` (`backend_wakeup`, a non-blocking write).

---

## Server Memory

### 39. Small Persistent Connection State Plus Pooled Per-Request State
**Use when:** Thousands of connections are mostly idle, and request-sized state is needed only while a request is in flight.

`Conn_State` is the small struct that lives in the loop slot for the whole connection. `Conn_Extra` holds the parser, response and buffers. A connection acquires one from a server free list when data arrives and returns it when it is idle (`maybe_release_extra`). The pool grows only when the free list is empty, and `extra_reset_idle` frees the buffers before the object is pooled.
```odin
Conn_State :: struct {
	server:            ^Server,
	sock:              loop.Socket,
	list_index:        int,
	extra:             ^Conn_Extra,
	// ... flags and timer_kind
}

acquire_extra :: proc (c: ^Conn_State) -> (x: ^Conn_Extra, ok: bool) {
	if c.extra != nil {
		return c.extra, true
	}
	// ...
	if srv.extra_free != nil {
		x = srv.extra_free
		srv.extra_free = x.next_free
		x.next_free = nil
	} else {
		x = new(Conn_Extra, srv.allocator)
		// ...
	}
	c.extra = x
	return x, true
}
```
**Evidence:** `net/http/server/connection.odin` (`Conn_Extra` :22, `Conn_State` :43, `acquire_extra` :75, `release_extra` :103). Idle keep-alive costs 200.70 B per connection for server plus client endpoints (`docs/benchmarks.md:92`). Commit dc90f35: `Conn_State` 56 B, slot stride 960 -> 128 B.

### 40. Options Normalized in One Place
**Use when:** A server takes many limits, and each needs a default, a way to disable it and a range check.

One `normalize_options` returns a copy with every field resolved, so no other code re-checks the raw value. Zero means the default (constants in `types.odin`). Negative means disabled for the timeouts. An out-of-range value fails `server_init` with `.Invalid` instead of being clamped silently.
```odin
normalize_options :: proc (raw: Server_Options) -> (out: Server_Options, ok: bool) {
	out = raw
	if out.capacity <= 0 {
		out.capacity = DEFAULT_CAPACITY
	}
	if out.max_backpressure < 0 {
		return out, false
	}
	if out.max_backpressure == 0 {
		out.max_backpressure = DEFAULT_MAX_BACKPRESSURE
	}
	// ...
	if out.idle_timeout_seconds == 0 {
		out.idle_timeout_seconds = DEFAULT_IDLE_TIMEOUT_SECONDS
	} else if out.idle_timeout_seconds < 0 {
		out.idle_timeout_seconds = 0
	}
	// ...
	if out.idle_timeout_seconds > 1020 || out.header_timeout_seconds > 1020 {
		return out, false
	}
	return out, true
}
```
**Evidence:** `net/http/server/server.odin:7` (`normalize_options`), used at `:57`; `net/http/server/types.odin:8-15` (defaults), `:61-62` (zero and negative rules).

### 41. Encode Once, Fan Out, Drain at the Post Hook
**Use when:** One message goes to many subscribers, and each delivery would otherwise re-encode and re-send it.

`publish_from` validates and encodes the frame once into one shared buffer, then queues a reference per subscriber and marks that subscriber dirty. The server's post hook calls `drain_pending`. It detaches the batch lists first, so a publish from a close callback starts a fresh batch. Then it corks each dirty subscriber, writes all of its frames, uncorks once, and frees the shared frames.
```odin
publish_from :: proc(srv: ^Server, topic: string, kind: Message_Kind, data: []u8) -> int {
	// ...
	hlen := wc.header_len_of(len(data), false)
	total := hlen + len(data)
	frame, aerr := make([]u8, total, srv.allocator)
	// ... encode the header, copy data into frame[hlen:]
		if !pub_queue_append(sub, Pending_Publish{kind = kind, data = frame}, srv.allocator) {
			continue
		}
	// ...
}

drain_pending :: proc(srv: ^Server) {
	dirty := srv.pub_dirty
	srv.pub_dirty = nil
	// ...
			corked := loop.cork(srv.loop_ptr, c.sock) == .None
			// ... send_pub_frame for each queued job
			if corked && !c.cleaned {
				_ = loop.uncork(srv.loop_ptr, c.sock)
			}
	// ...
}
```
**Evidence:** `net/ws/server/pubsub.odin` (`publish_from` :215, `drain_pending` :330), called from `net/ws/server/hub.odin:78`. Commit 3a52165: 1,000 subscribers 6.9M vs 0.52M deliveries/s against uWebSockets; ws idle 1,687 -> 242 B per connection.

---

## Parser Memory Shapes

### 42. Geometric Bump Arena (TOML) and Flat Node Array (YAML)
**Use when:** A parser builds a whole tree, drops it at once, and must stay bounded on hostile input.

TOML allocates its DOM and strings from a bump arena of 64 KiB blocks. A block that is too small is replaced by one that is at least twice as large, and `arena_destroy` frees the whole block list. YAML keeps one flat `[dynamic]Node` addressed by `Node_Id :: distinct u32` (zero is `NO_NODE`), so links are indexes, not pointers. Aliases are not expanded while parsing. Afterwards `measure_expanded_node` sums each alias target's expanded size with saturating adds and a memo, and fails when the total passes `max_alias_nodes` (default 1,000,000) or an alias cycle is found.
```odin
// --- encoding/toml/arena.odin (arena_alloc_bytes)
	cap := ARENA_BLOCK_SIZE
	if need > cap {
		cap = need
	}
	if b != nil && len(b.data) * 2 > cap {
		cap = len(b.data) * 2
	}
	nb, ok := arena_new_block(a, cap)

// --- encoding/yaml/types.odin
Node_Id :: distinct u32
NO_NODE :: Node_Id(0)

Tree :: struct {
	nodes:          [dynamic]Node,
	// ...
}

// --- encoding/yaml/alias_budget.odin
			total = budget_add(total, csz)
			if limit > 0 && total > limit {
				return 0, false
			}
```
**Evidence:** `encoding/toml/arena.odin:64` (`arena_alloc_bytes`); `encoding/yaml/types.odin:8` (`Node_Id`), `:189` (`Tree.nodes`); `encoding/yaml/alias_budget.odin` (`measure_expanded_node` :19). `toml.parse` 230.79 MB/s and `yaml.parse` 268.62 MB/s, against `core:encoding/json` unmarshal at 79.61 MB/s on the same document (`docs/benchmarks.md`, `bench_encoding`).

---

## Bounded Storage and Damage

### 43. Caller-Owned Bounded Storage With a Conservative Fallback
**Use when:** A collection must never grow, and running out of room must not lose data.

The caller passes the rect storage to `damage_init`, so adds never allocate. Rects are clipped with `i64` edge math, so `x + w` cannot overflow for any `i32` input. When a merged rect does not fit in the storage, `Damage` falls back to one rect covering the whole surface (`full = true`). That repaints more but never misses a dirty pixel. The zero value is valid, but `damage_add` reports `Not_Initialized` until `damage_init` runs.
```odin
rect_clip :: proc(r: Rect, width, height: i32) -> (Rect, bool) {
	if width <= 0 || height <= 0 || r.w <= 0 || r.h <= 0 {
		return {}, false
	}
	x0 := max(i64(0), i64(r.x))
	y0 := max(i64(0), i64(r.y))
	x1 := min(i64(width), i64(r.x) + i64(r.w))
	y1 := min(i64(height), i64(r.y) + i64(r.h))
	if x1 <= x0 || y1 <= y0 {
		return {}, false
	}
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}, true
}

// ... in damage_add
	if d.count < len(d.rects) {
		d.rects[d.count] = cur
		d.count += 1
		return .None
	}
	d.rects[0] = {0, 0, d.width, d.height}
	d.count = 1
	d.full = true
```
**Evidence:** `gfx/canvas/damage.odin` (`rect_clip` :51, `damage_init` :104, the capacity fallback at the end of `damage_add`).

### 44. Visit Only What You Cover, and Prove Equivalence Against the Old Path
**Use when:** A raster loop scans a whole bounding box, but only a thin band of pixels has non-zero coverage.

Compute, per row, the few spans that can have coverage (corner boxes and edge bands), and run the same per-pixel math only there. State in a comment why every pixel outside has zero coverage. Keep a verbatim copy of the old full scan as a `ref_*` procedure in the test, and compare pixel by pixel over many sizes, radii, widths, clips and blend modes.
```odin
	fast := canvas_compositing_is_default(c)
	vx0 := bounds.x - r.x
	vx1 := vx0 + bounds.w
	for y in bounds.y ..< bounds.y + bounds.h {
		spans, count := stroke_row_spans(r, corners, width, y - r.y, vx0, vx1)
		for si in 0 ..< count {
			for lx in spans.items[si][0] ..< spans.items[si][1] {
				x := r.x + lx
				sd := corners_sd(f32(x) + 0.5, f32(y) + 0.5, r, corners)
				coverage := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
				cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
				shape_blend_cov(c, x, y, color, cov, fast)
			}
		}
	}
```
**Evidence:** commit 0d0334d: rounded-rect border 400x200 3.69 -> 0.13 ms (width 1) and 3.6 -> 0.22 ms (width 2). `gfx/canvas/corners.odin` (`stroke_row_spans` :339, `stroke_rounded_rect_corners` :385); `gfx/canvas/stroke_band_test.odin` (`ref_stroke_rounded_rect_corners` :17; `test_stroke_band_exhaustive` :231).

## Resource Efficiency Patterns

### 45. Bound Work to the Accepted Budget Before Scanning
- **Rule:** Slice input to remaining accepted bytes plus the delimiter before scanning; keep a scalar fallback.
- **Tradeoff/failure mode:** Scanning a huge chunk before enforcing a small limit wastes work, and an unmasked overlapping SIMD tail can cross `start` or miss a bare CR.
- **References:** `lib/net/sse/parser.odin` (`parser_feed_plain`, `scan_line_end`; tests `test_parser_huge_chunk_small_line_limit`, `test_parser_chunk_sizes_and_long_line_boundaries`, `test_parser_steady_state_reuses_buffers` in `lib/net/sse/parser_chunk_test.odin`); `lib/net/http/parse/parse.odin` (`limit_head`, `is_complete`) and `lib/net/http/parse/scan.odin` (`scan_newline_stop`; tests `test_quick_check_long_head_all_prefixes`, `test_quick_check_rejects_bare_cr_across_simd_lanes` in `lib/net/http/parse/quick_check_test.odin`).

### 46. Propagate Allocator Failure, Then Transfer Ownership Explicitly
- **Rule:** Check the allocator error on every `make`, `append`, `resize` and `shrink`; clean partial state and return `.Out_Of_Memory`. Detach a dynamic buffer only at `cap == len` or after a successful shrink, otherwise copy to an exact allocation for matching `delete(slice, allocator)`.
- **Tradeoff/failure mode:** Ignoring the append count or error truncates captures silently; exposing spare capacity to a slice free mismatches allocator size; lazy initialization failure must leave no storage behind.
- **References:** `lib/net/ssh/capture.odin` (`capture_append`, `capture_take_buffer`, `conn_capture_run`; tests `test_capture_take_buffer_ownership_and_shrink`, `test_capture_allocation_failure_cleanup` in `lib/net/ssh/driver_blocking_test.odin`); `lib/encoding/njson/unmarshal_map.odin` (`unmarshal_sequence_dynamic` reuses the temporary via `runtime.non_zero_mem_resize`; tests `test_json_unmarshal_sequence_alloc_exact_and_shrink`, `test_json_unmarshal_sequence_shrink_failure_cleanup` in `lib/encoding/njson/unmarshal_seq_alloc_test.odin`).

### 47. Keep Fast Paths Conservative and Differential
- **Rule:** Fast-path only a provable subset; route escapes, non-ASCII, controls, CR/LF pairs and malformed input to the reference path, and keep that path callable for exact state comparison across lengths, offsets and origins.
- **Tradeoff/failure mode:** ASCII shortcuts can split grapheme clusters (for example CRLF) or truncate UTF-8; checking one sample misses boundary regressions.
- **References:** `lib/term/screen.odin` (`screen_print_ascii_prefix`, `screen_print_graphemes`; tests `test_screen_print_crlf_and_ascii_prefix_match_grapheme_path`, `test_screen_ascii_fast_path_and_wide_repair` in `lib/term/term_test.odin`); `lib/encoding/njson/fast_strings.odin` (`scan_clean_ascii`, `fast_copy_small`, `mar_is_plain_short`; tests `test_marshal_string_vector_boundaries` in `lib/encoding/njson/marshal_test.odin`, `test_json_unmarshal_string_scan_boundaries` in `lib/encoding/njson/unmarshal_test.odin`).

### 48. Reuse Codec Buffers With Alias and Failure Guards
- **Rule:** Reuse state buffers only with explicit alias handling and rollback: inflate from a slice context, overflow-check the sync-flush tail, stage output when input/output overlap, clear output on error, and restore a redirected sink pointer with `defer`.
- **Tradeoff/failure mode:** Aliased input/output corrupts compressed data; a mid-call allocation failure can leave partial output or a dangling sink pointer; stream-context backing costs memory.
- **References:** `lib/net/ws/codec/deflate.odin` (`prepare_inflate_input`, `output_aliases_input`, `compress_payload`); `lib/net/ws/codec/deflate_test.odin` (`test_deflate_whole_frame_direct_matches_split`, `test_deflate_direct_whole_frame_reuses_buffers`, `test_deflate_compress_payload_input_output_alias`, `test_deflate_allocation_failures_propagate`).

### 49. Guard Idle, Lazy and Steady-State Resource Behavior
- **Rule:** Add explicit resource guards: tracking-allocator counters unchanged across repeated idle waits, storage accounting before and after first activation, and flat steady-state allocation counts after warmup.
- **Tradeoff/failure mode:** Timing alone misses extra idle allocations, and an idle win can hide activation cost. Reserved storage is not resident RSS; see [docs/benchmarks.md](../../docs/benchmarks.md).
- **References:** `lib/ui/app/app_test.odin` (`test_runner_multi_window_idle_and_extra_deadline`); `lib/net/loop/loop_test.odin` (`test_lazy_buffers_and_accounting`, `test_lazy_buffer_allocation_failure_recovers`; `storage_check` in `tools/bench_loop/main.odin`).

### 50. Verify Both the Target-Specific Path and the Fallback

- Select instructions from the compiler's target features. An architecture name alone does not guarantee support for every SIMD instruction.
- Build and run release tests with ThinLTO on the default target and a conservative CPU target. Cross-checks alone can miss errors during instruction selection.
- Compare both implementations against the same reference across valid and invalid inputs. Measure each input format separately: one faster format can hide a slower one.
- **Example:** `lib/id/nuuid/decode_hex_amd64.odin` and `format.odin` select the shuffle or arithmetic decoder. See `test_simd_scalar_equivalence` and [the UUID measurements](../../docs/benchmarks.md).

### 51. Test Protocol Output and Allocation Behavior Together

- Before combining header scans, capture the rules for repeated fields, precedence, whitespace and protocol versions. Keep the generic response writer for uncommon combinations.
- Verify the exact status line, headers, length digits and terminator. Then warm up one connection and sample the server allocator on its owner thread across repeated requests.
- Keep deferred callback data alive until the loop joins, including timeout paths. A client timeout does not cancel queued work.
- **Example:** `lib/net/http/server/headers_test.odin` and `response_head_test.odin` cover framing, allocation counts and exact output.
