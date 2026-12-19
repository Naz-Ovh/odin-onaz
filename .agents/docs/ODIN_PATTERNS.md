# Odin Complex Scenarios — Reference Patterns

Follow [AGENTS.md](../../AGENTS.md) and the [engineering rules](ODIN_RULES.md).
Choose a pattern by its preconditions. A source reference illustrates a
specific technique; review the surrounding error and lifetime contracts
before adapting it. Historical observations in the [120-package audit](../Reports/onaz-120/README.md)
need verification against today's source and workload.

## Performance baseline

Use the closest row below as a starting point for a new package. These
examples come from the [measured optimization round](../../docs/benchmarks.md).
Each test protects one property. Measure speed independently under [rules §16](ODIN_RULES.md#16-mandatory-vet--test-gate).

| Workload | Design to evaluate | Existing regression test under `lib/` |
| --- | --- | --- |
| Many idle connections | Keep slots small; allocate optional buffers on first use (33, 49) | `net/loop`: `test_lazy_buffers_and_accounting` |
| Fragmented protocol input | Resume with bounded overlap instead of rescanning the prefix (27, 45) | `net/http/parse`: `test_quick_check_long_head_all_prefixes` |
| Repeated events | Reuse bounded storage after warmup (22, 49) | `net/sse`: `test_parser_steady_state_reuses_buffers` |
| Persistent requests | Reuse state between requests; check allocations on the owner thread (39, 51) | `net/http/server`: `test_keepalive_requests_no_allocations` |
| Compressed frames | Avoid duplicate staging when ownership permits it (48) | `net/ws/codec`: `test_deflate_direct_whole_frame_reuses_buffers` |
| Decoded arrays | Transfer exact storage instead of always copying (46) | `encoding/njson`: `test_json_unmarshal_sequence_alloc_exact_and_shrink` |
| Captured streams | Allocate optional output lazily and unwind failed growth (18, 46) | `net/ssh`: `test_capture_allocation_failure_cleanup` |
| Text rendering | Process a safe ASCII run while preserving grapheme boundaries (47) | `term`: `test_screen_print_crlf_and_ascii_prefix_match_grapheme_path` |
| Fixed-format parsing | Compare target-specific decoding against a scalar reference (50) | `id/nuuid`: `test_simd_scalar_equivalence` |

**Choose the workload before the implementation.** For a new path, start
with a simple correct reference. For an existing path, save the release
baseline before editing. Include typical inputs, the transition to fallback
and a large or skewed case. Vary one dimension at a time: doubling input
size, route count or concurrency can expose rescans and retained storage
that a single throughput number hides.

For example, benchmark an incremental parser with the same message delivered
whole, in typical chunks and one byte at a time. Compare total CPU per
complete message, bytes copied and allocations. Double message size at
fixed chunk size. If work approaches four times the original, look for
repeated prefix scans or copying before tuning the byte scanner.

**Before choosing an optimization:**

1. Identify the owner of every input, output and queued value. Write down
   when each view expires and who cleans up after partial failure.
2. Bound bytes, item count and work per operation. Multiply retained state by
   concurrency and include overlapping buffers. Define what happens at the cap.
3. Test exact results, progress, errors and cleanup against a simple reference.
   Measure the affected workload before and after, including first use and
   idle after a burst. See [benchmark protocol](../../docs/benchmarks.md).

**Where should the check run?**

| Fact | Establish it | Reuse it until |
| --- | --- | --- |
| Configuration defaults and limits | At setup (40) | Configuration changes |
| A fixed-width record span fits | Once per input span (21, 30) | Count, width or available storage changes |
| The span of complete SIMD blocks fits | Before the vector loop (32) | The tail needs a different proof |
| A handle resolves to a live slot | At dispatch (6, 34) | A callback, unlock or mutation can retire or move it |
| Bytes accepted by one write | On each I/O completion (5, 15) | Advance once; check the next result independently |

Keep public entry points safe for independent callers. Share the validated
representation through private helpers. Avoid allocating a copy just to
carry the proof. Check optimized code or profile before assuming that
source-level bounds checks survive compilation.

Check standalone Odin examples individually with the flags in rules §16;
prepend a package clause where omitted and target the OS named in the example.
Verify signatures against the installed Odin sources. Compiling an example
does not exercise its failure paths.

---

## Memory & Lifetimes

### 1. Scoped Virtual Arena and RSS Measurement (`core:mem/virtual`)

Give each scratch arena one owner. On an initialized arena, pair `arena_temp_begin` immediately with deferred `arena_temp_end` in the same scope. Nest marks in stack order. Allocate through `arena_allocator`, check each allocation and consume views before ending the mark. Copy retained data into its destination owner before releasing scratch (20, 24).

Only reset a dedicated arena with `arena_free_all` after all marks and users are gone. Never reset the arena containing its own session (2). `arena_trim` can decommit unused pages of the current block; its return counts bytes decommitted. Measure actual cold, peak and post-burst RSS separately. Destroy the arena when its lifetime ends. Only an application may reset its own `context.temp_allocator` per batch or frame; library code uses explicit storage.

### 2. Self-Bootstrapping Arena Subsystem (`core:mem/virtual`)

Use when the session and its contents die together. This constructor creates just the owner. Allocate a bounded buffer on first use through `vmem.arena_allocator(&session.arena)` and publish it only after allocation succeeds. Limit cumulative allocations: replacing a slice can keep its previous storage alive until destruction.

The caller immediately schedules destruction. First stop new users, retire outstanding operations, detach the session and release external resources. With exclusive access, copy the arena descriptor to the stack because destruction frees the session itself. The caller clears its pointer; no alias may be reused or destroyed again.

```odin
import vmem "core:mem/virtual"

Session :: struct {
	arena:   vmem.Arena,
	owner:   u32,
	buffer:  []byte,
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

### 3. Allocation Tracking in Tests (`core:mem` + `core:testing`)

Pass the tracker explicitly. The inner block runs cleanup before the assertions. This test covers one allocation through this tracker. For production paths, also inject failures at each acquisition, run cleanup, join workers and inspect both collections. Exercise debug tracking under `when ODIN_DEBUG` and run tests with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. Measure process residency separately.

```odin
import "core:mem"
import "core:testing"

@(test)
test_buffer_lifetime :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	{
		buf, err := make([]byte, 128, alloc)
		if err != nil {
			testing.expect(t, false, "buffer allocation failed")
			return
		}
		defer delete(buf, alloc)
	}

	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
```

## Ranges, Connections & Buffers

### 4. Range Map with Checked Arithmetic

Validate half-open ranges before using their ends. On load, require sorted entries with each start at least the previous end. Reject overlaps and overflow. Test touching intervals, negative offsets, zero length, exact file end and `max(i64)` plus one.

```odin
import bits "core:math/bits"

Range :: struct {
	start: i64,
	len:   i64,
}

@(require_results)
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

@(require_results)
range_valid_in_file :: proc "contextless" (r: Range, file_size: i64) -> bool {
	if file_size < 0 {
		return false
	}
	end, ok := range_end(r)
	return ok && end <= file_size
}

@(require_results)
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

The driver owns a bounded buffer per active transfer or borrows one from a capped pool. Check allocation, reuse only after completion, and release on every exit. Pass only the initialized prefix: verify `0 <= received <= len(buffer)` before slicing. Keep any pending suffix stable through backpressure or cancellation.

1. Validate the **whole** range against the known destination extent (4). Require `0 <= offset <= range.len` and `i64(received) <= range.len - offset`. These checks bound both `range.start + offset` and the end of the write. Enforce sequential progress or track gaps explicitly.
2. Use an explicit-offset file opened for random writes without append mode. `os.write_at` returns `(int, os.Error)`. Validate the count against the offered slice. Record confirmed progress even with an error, propagate the error, and treat a short count without error as failure. Never mark a range complete on a failed write.
3. Resume only from a known position under the driver’s retry contract. A zero-byte result cannot advance pending work. Test a short write with error, an invalid count and an offset at the last valid byte. Persist completion only after the corresponding data is durable.

### 6. Per-Connection State in a Generational Handle Map (`core:container/handle_map`)

For a growing table, embed the matching handle field in the record, call `dynamic_init` with its owner allocator and pair with `dynamic_destroy`. Bound slots, handle index space and bytes before growth. Check `dynamic_add`’s allocator error before publishing a handle. For a fixed table see 33.

Resolve on the owning loop for each event. Before `dynamic_get` or `dynamic_remove`, reject index zero and indices above the configured slot limit in the original width. Keep that limit below both `max(u32)` and `max(int)` to leave room for the sentinel: the installed implementation converts indices through `u32` to `int`. Reject inactive slots, stale generations and mismatched operation IDs. Never retain a lookup pointer across mutation, callback or unlock. Check state and remaining bytes (5) before advancing a cursor. Keep display order separately.

Check both `found` and the allocator error from `dynamic_remove`. Keep failed retirements unavailable until resolved. Prevent generation reuse while old events can arrive, including wraparound. Handles do not synchronize access or keep operation buffers alive. Test late completion after slot reuse, removal failure and shutdown with operations pending.

### 7. Bounded Containers (`core:container/small_array` and `core:container/queue`)

For fixed descriptors, `small_array.push_back` returning false means full. Before splitting a range, secure room for the extra descriptor; preserve the original on failure. For variable counts, cap dynamic capacity in entries and bytes and check reserve and append results (18).

For a FIFO, initialize a fresh queue with `queue.init_from_slice` and stable, nonempty caller storage. Check initialization. Under single ownership or a shared lock, check `queue.space` before `queue.push_back` (slice-backed storage cannot grow), then check both `ok` and `err`. Return backpressure before taking more data. Drain owned elements before releasing the backing storage. Count referenced payload bytes too (26). For one outstanding task a guarded slot with a condition variable suffices.

## Event Loops & Platform Selection

### 8. Blocking `epoll` Multiplexing (`core:sys/linux`) — Linux backend

- Create the epoll instance and register nonblocking endpoints and a wake descriptor. Check each result and unwind partial registration (23). Tag events with generation-checked identities. Use level triggering for a bounded turn unless an explicit continuation handles edge-triggered work left before `EAGAIN`.
- With no runnable work, call `epoll_wait` into a fixed nonempty batch whose count fits `i32`. Use `-1` without deadlines; otherwise compute a bounded timeout from the nearest monotonic deadline. On `EINTR` recompute it. Handle other errors and validate the count before indexing.
- Consume wake notifications and check synchronized work and stop state. Handle errors and hangups alongside readable data. Bound bytes and callbacks per turn, disable writable interest when drained, and resume blocked writes on readiness. Pass one translated batch to the core. Keep unfinished frames outside scratch (20).
- Wake on cancellation (17), retire registrations and close once. Test an idle stop, a full wake channel, a peer closing with unread data and a busy peer alongside a deadline.

### 9. Windows IOCP Wait and Retirement (`core:sys/windows`)

Give each outstanding operation stable `OVERLAPPED` storage, buffer ownership and a generation-checked connection ID. Register it before submission. Distinguish immediate failure, pending work and synchronous success according to the configured completion notification mode. Retire exactly once.

Use `GetQueuedCompletionStatusEx` with a nonempty fixed batch, capacity fitting `win.c_ulong`, a matching removed count and a non-alertable wait. Use `INFINITE` only without deadlines or runnable work. On failure capture `GetLastError` immediately; distinguish timeout from failure. On success bound the returned count and inspect each operation’s status and byte count independently.

Reserve a distinct completion key for control packets from `PostQueuedCompletionStatus`; check posting failure. Resolve other pointers against live operations before dereferencing. Never cast an arbitrary completion pointer to a containing record. Stale connections still require operation cleanup. Cancellation can race success: drain expected completions before freeing storage or closing the port. Test mixed success/failure batches, control wakes and late cancellation on Windows.

### 10. Compile-Time Backend Selection

Keep one common entry point. Define the same `run_app` signature in `run_linux.odin` and `run_windows.odin` or use matching `#+build` tags. Each file imports just its native backend. The backend owns OS resources and passes batches to the portable core; the core returns work and deadlines. Keep OS imports and selection out of core packages.

Build the executable for each supported target and check its selected backend directly. A host check skips excluded files. Exercise startup failure, idle wait and shutdown on each actual OS.

## FFI Boundaries

### 11. Strict C Callback Boundary

Match the foreign declaration exactly, including calling convention, widths and return status. Use `proc "c"` for a C ABI callback where required; use `proc "contextless"` only where compatible or for internal helpers. Isolate the binding in the backend.

Establish a stable registration before callbacks can run. Validate the cookie against a live registration and pin its lifetime before reading state. A non-nil pointer alone proves neither provenance nor readability. Before logging or allocating, install an explicit context valid on this thread; avoid sharing thread-local scratch. Reject stale handles and unauthorized reentry.

Require a foreign guarantee of readable storage for the callback duration. Check nullability, alignment, count, byte product, target width and policy cap before creating a view. Require guaranteed termination for a `cstring` or scan only within a proven readable bound. Convert at the boundary and clone retained data with error handling. Unregister and wait for in-flight callbacks before releasing state. Test null, oversized, unterminated bounded input and teardown races.

### 12. Lazy System Library Binding (`core:dynlib`)

Load on first use in the Linux backend. For example, bind `wl_display_connect` and `wl_display_disconnect` from `libwayland-client.so.0` with prefix `wl_`. Verify ABI declarations against the header. Serialize initialization and bind into a fresh zero table with `__handle`.

Check `initialize_symbols`’s boolean, expected symbol count, handle and every required pointer before publishing. On failure unload only an acquired handle, check `unload_library` and keep failed cleanup visible. Never expose a partial table. Stop callers and callbacks and release library objects before unloading. Test absent library, missing symbol, retry and shutdown during use.

## Errors, Persistence, Streams, IPC & Concurrency

### 13. Unified Error and Rollback (`or_return` / `#shared_nil`)

Use a named error union for format, limit, allocator and OS failures. With `#shared_nil`, reserve the zero enum value for success. Register rollback against a **local** owner immediately. `return {}, err` can overwrite a named result before its deferred cleanup runs. Transfer only after every required check, including close. Report cleanup failures alongside the primary cause.

1. Open one stable regular-file snapshot. Check `os.file_size` errors separately. Reject negative sizes, sizes above the file budget or `max(int)`, and files shorter than the fixed prefix. Coordinate writers if in-place mutation is possible.
2. Read the fixed prefix exactly. Validate magic and version, decode the declared length bytewise in wire order and compare in a wide unsigned type against both the header cap and remaining file bytes. Check nested spans (4, 21).
3. Read at most the validated remainder into checked storage. Reject early EOF, stalled reads and trailing bytes with a bounded EOF probe. Never follow a size check with an unrestricted whole-file read. Validate contents before publication. Wipe sensitive partial data before freeing it.

Test growth and shrink after sizing, corrupt lengths, overlapping ranges, allocation failure and close failure. A failed load leaves the previous state usable.

### 14. Crash-Safe Atomic Save (`core:os`)

For whole-file replacement, serialize competing writers and use a trusted destination directory. Transactional stores follow their journal protocol.

1. Prepare owned path storage **before creation**. Create a unique file exclusively in the destination directory with appropriate permissions. Prefer an already owned candidate path with bounded collision retries. With `os.create_temp_file`, preallocate enough path storage for a proven maximum and copy `os.name(tmp)` while open. The name borrows the handle; a failed post-create clone can leave no usable cleanup path after close.
2. Immediately track separate `open` and `owns_temp_path` states. Write all bytes (15), check `os.sync`, then attempt `os.close` exactly once, clearing `open` before the attempt. A close failure prevents replacement. On pre-commit failure close if needed, then remove only the owned temporary path. Report cleanup errors too.
3. Use the backend’s verified atomic replacement operation for this filesystem. Never unlink the destination first or fall back to copy. On confirmed replacement clear temporary ownership immediately. If the outcome is ambiguous, report uncertainty and reconcile before retrying.
4. Complete platform durability steps, including syncing the containing directory where required. Distinguish replacement followed by a durability failure from a pre-commit failure. Release owned path storage last.

Inject failures at create, write, sync, close, replace and directory sync. Check old contents before commit, complete new contents after successful commit and cleanup of temporary files. Test restart at each boundary on the target filesystem.

### 15. Bounded Stream Copy (`core:io`)

Choose a contract: an exact segment leaves following bytes unread; an entire bounded stream must prove EOF, including at the cap. Probe one extra byte only for the latter, where consuming it on rejection is allowed. Reject negative limits.

Use one reusable buffer. Request at most `min(buffer_size, remaining)`; validate every read count before slicing. Process valid bytes returned alongside EOF or an error, then handle that status before success. Early EOF fails an exact segment. A zero count without status on a nonempty request is no progress.

Write the initialized prefix in a loop. Require `0 <= written <= offered`, add confirmed bytes even on error, and advance only by that count. Preserve both errors if reading and writing fail. Retry a positive short success on its suffix; fail zero progress. For readiness-based streams retain the suffix and wait on would-block. Return the committed count and failure; never publish partial output as complete. Test short, zero, excess and error-with-data results in both directions.

### 16. Bounded IPC Message Framing

For a four-byte little-endian length prefix, collect exactly four bytes and combine widened `u32` octets shifted by 0, 8, 16 and 24 bits. On send validate the payload against the protocol cap and `max(u32)` before conversion. Mask each outgoing octet with `0xff` before narrowing. Preserve header and body cursors across partial writes; serialize frames.

On receive check the declaration against `max(int)`, per-frame and aggregate budgets before conversion. For a bounded parent also require the bytes to fit the parent. A live peer may send just a header: charge reservations, grow only within budget as bytes arrive and enforce a deadline. Handle permitted empty frames immediately. Keep partial input in the connection (20).

EOF between frames may be clean; EOF inside one is truncation. On allocation, append or validation failure abort the frame, release reservations and follow the protocol’s close or resynchronization rule. Dispatch only a complete validated message. Test every header split, back-to-back frames, cap plus one, stalled bodies and failed final growth.

### 17. Guarded Concurrency and Atomics (`core:sync`)

Use one mutex for related state. Check capacity before incrementing counters. Wait on a condition variable in a predicate loop; update the predicate under the same lock and notify waiters. Move work out before blocking I/O. For atomics use `sync.atomic_*` for every access and comment the ordering: a Release store publishes preceding state to an Acquire load observing it. Relaxed suits independent statistics with a defined overflow policy.

A flag cannot wake a blocked reader. Publish the stop request and signal the actual wait (8, 9); handle wake failure with a defined fallback or rollback while admission is synchronized. Distinguish graceful drain from abort. Stop admission, finish accepted messages within a deadline or report cancellation, and retire pending operations before joining and freeing state. Socket shutdown alone cannot guarantee delivery. Test stop before wait, during blocked output and with queued replies.

## Memory Audit Patterns (18–26)

### 18. Parser Ownership and Rollback

Build into a zeroed local owner with one immediately deferred destroy unless transferred. Track only initialized children. For each child, keep local cleanup armed until insertion succeeds. Check allocation, resize and **both** append results: count must equal the requested count and error must be nil. For partial insertion account for the accepted prefix exactly once; reserve first where possible. On failure destroy inserted children through the container and unaccepted ones locally. Never keep pointers across growth.

Validate the completed object, move it to the receiver and clear the local owner. Destroy children before backing storage. Pair successful `strings.builder_make` with `builder_destroy`; clone any escaping view first. A dedicated caller arena can instead own the whole tree if all views expire at reset and external resources have separate cleanup.

See `lib/platform/linux/dbus/wire_test.odin` (`test_array_truncated_frees_partial`) for cleanup after partial decoding. For the [Ono audit finding](../Reports/ono-audit.md), **add** failure injection at setup and at first, middle and final body growth for fixed and chunked input. Require no partial dispatch on `last`, one abort, slot release and a healthy subsequent request. Distinguish budget rejection from allocator failure.

### 19. Clone-Before-Free Replacement

Cap incoming size and budget old and new storage together. Clone while the old value is still valid, even for a self-replacement or substring. Check `strings.clone`’s allocator error; preserve the old value on failure. Under exclusive access install the complete new owner, then release the displaced owner through its original allocator after all borrowers finish.

A copied map header can alias live storage. Mutate the authoritative header under exclusive access and write changed headers back to their parent before reuse. For transactional edits build an independent replacement including owned children. Test aliasing, empty replacement, rehash and failure midway through a nested clone.

### 20. Retained Frames Own Their Storage

Keep the phase, validated length, initialized count, original allocation and full `runtime.Allocator` on the connection. Prefer resuming through that stored allocator. If resume accepts an allocator, require equality of **both** `procedure` and `data` while active, even before body allocation. On mismatch leave state untouched. The owner and its backing region must stay alive through the final use.

On would-block retain progress. On completion transfer ownership explicitly or consume the borrowed view before reuse. On error, timeout or disconnect retire I/O before releasing storage and clearing state. Test two arenas sharing an allocator procedure, overwrite batch scratch between fragments and cancel with a pending read.

### 21. Bound Counts by Bytes Actually Present

Prove `0 <= cursor <= parent_end <= len(input)` before subtracting. Compare unsigned declarations in a wide type before converting to `int`. For a positive minimum encoded width require `count <= remaining / minimum_width`. Validate actual variable widths as consumed. If width can be zero, require explicit count and work caps; check any separate data span against its own parent. Reject excess without clipping.

Also require the count to fit `max(int)` and the output byte budget divided by the positive storage stride. Check intermediate growth, sums, depth and expanded bytes across all variants, continuations and trailers. Require progress or a decreasing work budget on each iteration. Test tiny input with huge counts, empty entries, reversed cursors and nested limits on 32-bit targets.

### 22. Cache Cap and Flush Contract

Specify entry and byte caps per owner and in aggregate. Include retained capacities, metadata, scratch, in-flight objects and concurrent replacements. For images require positive dimensions and bytes per pixel, then check stride, padding and total rows by division or checked arithmetic before allocating. Bound decoded size independently of compressed size.

Evict only unpinned entries, bypass an optional cache or report backpressure. Define when views expire (24). Release excess capacity on return or at a safe sweep; a cleared list can retain peak capacity. If shrinking fails, release an unused oversized buffer and recreate lazily with checked allocation.

Following the Ono pool review, track head bytes, header slots and body capacity separately. Measure cold, warmed, peak and post-burst idle RSS alongside live bytes and allocations across all loops. Exercise both sides of the retention threshold, repeated bursts, small-request reuse and shutdown. Static review alone gives no RSS measurement.

### 23. Supersede Handles; Detach Before Destroy

Use an explicit `opened` flag. A zeroed owner closes nothing; an acquired Linux fd **0** is valid. Reject invalid or duplicate ownership, including an attempted replacement with the same live descriptor. Serialize registry changes on the owning loop.

Prepare a distinct candidate with its own cleanup. Where possible register it under a fresh identity before switching, leaving the previous owner intact on preparation failure. Invalidate the old identity before callbacks can observe freed state. Check `epoll_ctl` deletion, retire pending use and close the detached descriptor once. Report errors; never retry a Linux close by numeric fd after it may have been reused. If registration cannot overlap, define an explicit detached state for failed replacement.

Remove registry entries even on partial initialization failure. Release backing storage last and clear the owner. Test zero-init teardown, acquired fd 0, failed registration, repeated destroy and stale events after descriptor reuse.

### 24. Borrowed View Contract

Document the lender, mutation rules and earliest expiry on both type and procedure. Input slices expire on overwrite, relocation or release; a callback view can expire at return. A retained menu, for example, needs stable items **and** nested strings until close. Never free a view or mutate a string through a byte alias.

Clone at the first longer-lived boundary, propagate allocation failure separately from valid empty data, and retain the original allocation base, extent and allocator for release. A trimmed subslice alone cannot describe that owner. Test overwriting the source immediately after copying and failing a nested clone. See `lib/encoding/njson/parser_test.odin` (`test_parse_bytes_borrows`) for a borrowing contract.

### 25. Range-Check Before Every Cast; Free What Errors Carry

Compare integer bounds before narrowing or changing signedness. For signed `int`, the exact exclusive upper float bound is the negation of the converted minimum. Converting `max(int)` to `f64` can round up. If exact decimal identity matters, parse the original token as an integer; float conversion can already have lost precision.

```odin
import "core:math"

@(require_results)
float_to_int :: proc(f: f64) -> (value: int, ok: bool) {
	lower := f64(min(int))
	if math.is_nan(f) || f < lower || f >= -lower || math.trunc(f) != f {
		return 0, false
	}
	return int(f), true
}
```

Test NaN, infinities, fractions, the inclusive lower and exclusive upper bounds on each target. Inspect error ownership too: release allocated diagnostics with their documented destructor or transfer them to the caller. Preserve borrowed diagnostic text before destroying its lender.

### 26. Bounded Queue With Explicit Ownership Transfer

Choose one ownership contract per API. For retryable work, transfer ownership only on acceptance; the producer retains a rejected item. The following procedure is for **replaceable snapshots** where `push` consumes the event on every result. Report accepted, coalesced, full, closed or wake failure distinctly. Bound slots and bytes including reservations, worker-held payloads and both versions during replacement. Store the full identity of a thread-safe allocator with the owner.

1. Reserve under the lock, clone borrowed fields outside it and unwind partial clones and reservations on failure. Recheck shutdown and capacity on entry to `push`. Move from the producer and clear its ownership.
2. Under the lock coalesce only replaceable snapshots with matching identity and ordering. Never overwrite commands or terminal events. Move the displaced owner to a local. For insertion prefer a fixed ring; check any fallible growth before publishing. Coordinate wake and publication so a failed wake cannot strand accepted work (17).
3. Unlock before destroying the displaced or rejected owner. Keep bytes charged until actually released. A worker moves a dequeued owner out, clears its slot and destroys it after processing or cancellation. Avoid unbounded scans under the lock; measure contention at capacity.
4. Publish thread handles before workers can finish. Close admission, wake blocked participants, drain or explicitly cancel accepted work, join producers and workers and destroy remaining owners before releasing queue storage. A timeout alone never ends a borrower’s lifetime.

Test full-by-count and full-by-bytes, clone failure, replacement at capacity, failed wake, concurrent shutdown and exactly one destruction per payload. See `lib/task/priority_test.odin` (`test_submit_full_fail_fast_default`) and `lib/task/executor_thread_test.odin` (`test_threaded_cancel_queued`) for related admission and cancellation tests.

---

## Sans-I/O Parsing

### 27. Incremental Parsing Over Borrowed Views

Use a `(consumed, status)` contract when the caller owns the input and
buffering. Distinguish incomplete, invalid, over-limit and complete input.
Define which bytes can be discarded on each result. Never consume past the
frame or discard an incomplete prefix that the next call must see.

- Advance by exactly the reported count. With zero progress, require a
  state change, more input or a terminal result. At EOF reject an unfinished
  frame unless the protocol explicitly treats EOF as its delimiter.
- Reuse a resume offset only for the same unchanged prefix. Rescan enough
  overlap to recognize a split delimiter. Cap the scan before reading (45).
- Compare one-shot delivery with every split point, including an empty
  continuation, a truncated final chunk and two frames in one read.

See `lib/net/http/parse/parse.odin` (`quick_check`, `finish_status`) and
`lib/net/ws/codec/codec.odin` (`feed`). Their status and consumption contracts differ.

### 28. Borrow a Complete Head, Copy Only When It Must Survive

Parse directly from receive storage when all consumers finish before its
next mutation. For split input, preserve only the incomplete head bytes.
Check `stored <= limit` before subtracting. Grow within the remainder,
check the append result, then resume using the old length. At the cap,
accept an exactly complete head; reject an incomplete one.

Keep body bytes and pipelined requests in order. Rebase views after a
move or resize. A deferred handler needs its own copy or a retained owner
even when the head arrived whole. Never dispatch after a failed copy.

See `lib/net/http/server/input.odin`, `test_split_head_byte_by_byte`,
`test_oversized_head` and `test_pipelining_and_keepalive`.

### 29. One Owned Block for a Parsed Response

For many headers that must outlive the input, one aligned allocation can
hold the descriptor array followed by owned string bytes.

1. Validate header count against storage and policy. Check `count * size_of(Header)`,
   each string length addition and the final sum, including any alignment
   padding. Check the total byte budget before allocating.
2. Allocate with the required alignment. Handle empty input without
   dereferencing nil. Keep the full allocation as the sole owner. Prove
   bounds, alignment, lifetime and non-overlap before constructing typed views.
3. Copy bytes and construct views into the new block. Publish only when
   complete. Roll back the original block on failure; free it once with
   its allocator on destruction. Never free a field or an interior slice.

See `lib/net/http/head.odin` for the layout and `lib/net/http/types.odin`
for `owned_storage` and `free_response`. Test empty headers, count limits,
allocation failure and validity after overwriting the original input.

### 30. Checked Length Pass and Bounded Output

Use two passes when lengths are cheap to compute and the input stays
unchanged. Check every size contribution before adding it, including
separators, escaping and the final terminator. Reject an invalid total
before slicing or allocating.

```odin
@(require_results)
head_length_add :: proc "contextless" (total: ^int, amount: int) -> bool {
	if total == nil || total^ < 0 || amount < 0 || total^ > max(int) - amount {
		return false
	}
	total^ += amount
	return true
}
```

For fixed-width records with `int` counts and widths, prove `0 <= count`, `width > 0` and
`count <= len(dst) / width` before multiplying. Restrict the loop to
`dst[:count * width]` and advance by exactly `width` per record. This
establishes capacity for every record without repeating the product or
overflow check. A variable-length field needs its own bound.

Use bounded stack storage for common sizes and an explicit allocation or
stream for larger messages. For fallible writes, check each result or use
a writer that records overflow. Check the final length as well: a truncated write can leave a
full buffer with exactly the predicted length. Refuse to send on either
failure. Test a missing byte, an extra byte and a length overflow.

See `lib/net/http/request.odin` (`request_head_length`) for the sizing pass.

### 31. Choose Streaming or Bounded Whole-Body Storage

Stream to a bounded consumer when possible. For whole-body APIs, choose
the memory policy before using any length supplied by the peer.

- Validate framing, length consistency, `max(int)`, request limits and
  aggregate in-flight budget. Preallocate exactly once only for a
  **validated size of the output representation**. A compressed input length
  cannot bound the decoded result. Reject premature EOF on an exact read.
- For unknown sizes, start within the cap, check `incoming <= limit - used`
  after proving `0 <= used <= limit`, and grow geometrically without overflow.
  At the cap distinguish a clean end from excess data without consuming
  bytes belonging to the next message. Handle a zero budget explicitly.
- Keep the old allocation valid until the replacement succeeds. Growth and
  final copying can hold both buffers at once. Charge both to peak memory.
  Prefer an exact ownership transfer when the allocator contract allows (46).

This helper validates the next capacity before addition or doubling. The
caller still checks actual allocation success and the aggregate budget.

```odin
@(require_results)
body_capacity :: proc "contextless" (used, capacity, incoming, limit: int) -> (size: int, ok: bool) {
	if used < 0 || used > capacity || capacity > limit || incoming < 0 {
		return 0, false
	}
	if incoming > limit - used {
		return 0, false
	}
	need := used + incoming
	if need <= capacity {
		return capacity, true
	}
	if capacity == 0 {
		return max(need, min(8192, limit)), true
	}
	if capacity > limit / 2 {
		return limit, true
	}
	return max(need, 2 * capacity), true
}
```

See `lib/net/http/body.odin` (`body_read_all_exact`, `body_read_all_growing`,
`body_read_all_finish`). The finish path can allocate and copy. Exercise
`test_body_truncated_content_length_and_chunked_error` and
`test_max_body_bytes_enforced`. Test failures during growth and finalization.

### 32. SIMD Scan With a Masked Overlapping Tail

Use only for a measured scan with a byte-for-byte reference. Establish
`0 <= start <= n <= len(buf)` first. For width `W`, use a full load only
when `n - i >= W`. A mask cannot make an out-of-bounds load safe.

For a remaining tail with `n >= W`, load at `base = n - W`. Mask lanes
before `i` and outside the class of interest. Test for a nonempty mask
before converting its first set bit to an index. Use a scalar path for
short inputs and unsupported targets. Prove unaligned access, byte order,
lifetime and aliasing at the load site. Keep bounds checks unless measured.

Compare every start offset and lengths around each vector width, including
invalid bytes immediately before `start` and in the last lane. See
`lib/net/http/parse/scan.odin` (`scan_token`, `scan_newline_stop`) and
patterns 45, 47 and 50.

---

## Event Loop Internals

### 33. Fixed Slot Table With Generational Handles

Use a fixed table when maximum concurrency is known. For growable storage
see pattern 6. Check slot count, extension size, alignment rounding,
stride multiplication and index width before allocation.

- Reserve zero as invalid. Bind the handle to the owning table. Check
  owner, index, live state and generation on lookup. A packed generation
  and index alone cannot distinguish two tables.
- Reject capacity exhaustion before incrementing the used count. Read the
  prior generation only from a recycled slot. Initialize the entire header
  and any exposed extension before registration, including first use of
  non-zeroed memory. Roll back a failed watch and close an adopted handle once.
- Keep optional shared buffers independent. Do not reuse shared scratch
  while a callback, reentrant operation or deferred write still borrows it.

See `lib/net/loop/socket.odin` (`lookup`, `adopt`, `socket_ext`) and
`lib/net/loop/loop.odin` (`loop_init`, `loop_destroy`). For 10,000 idle
Linux TCP pairs with no extensions, reserved storage fell from 91.88 to
64.84 B/endpoint while RSS delta stayed 64.10 B/endpoint. First receive
and cork add 524,352 B and 16,384 B respectively in that build. See
[measurement conditions](../../docs/benchmarks.md).

### 34. Close Before the Callback, Reclaim After Dispatch

For a loop whose close callback may inspect the extension, mark the slot
unavailable for new I/O before notification. Keep callback-visible storage
alive through dispatch. Prevent recursive close from notifying twice.
After any callback, revalidate the handle before further use.

Release buffers and recycle only after outstanding users and OS operations
have retired. A generation check rejects stale handles; it cannot protect
a raw pointer still held by the OS. Retire a slot permanently before its
generation would wrap. Test close inside a callback and a late event after reuse.

See `lib/net/loop/socket.odin` (`retire`, `close`, `reclaim`).

### 35. Lazy, Bounded Backpressure Queue

When most writes finish directly, allocate queue storage on the first
unsent suffix. Distinguish bytes already sent, bytes accepted into the
queue and bytes the caller still owns. Retrying the entire write after
partial success duplicates data.

Compact live bytes first if that suffices. Validate the required sum and
clamp both initial and geometric capacity to the configured cap. A disabled
queue accepts no buffered data. On allocation failure preserve the old
storage until the caller handles the error. If the connection must close,
signal that outcome. Never discard queued bytes and claim success.

Reclaim drained queues at a defined idle point. Recheck emptiness after
callbacks that may refill them. See `lib/net/loop/write.odin`
(`queue_reserve`, `send_tail`), `events.odin` (`sweep`) and
`test_lazy_queue_refill_after_idle`. Measure post-burst bytes per worker.

### 36. Auto-Cork and Gather Send

Batch small writes within one callback only when the protocol permits
delayed transmission. Give each batch an owner, byte limit and flush
point. A large write can bypass an empty cork or be sent after its prefix
in one gather operation. Preserve prefix ordering on a short send.

Pair a successful cork with an uncork while the socket remains live.
After callbacks check whether the socket closed or the batch was already
flushed. Handle allocation, write and flush failures. Bytes accepted into
a cork have not necessarily reached the peer. Test first-use allocation
failure, a partial prefix, a partial body and close during the callback.

See `lib/net/loop/write.odin` (`write_corked`, `flush`, `uncork`) and
`backend_linux.odin` (`vector_send`). The loop's `flush` closes on an
incomplete send; a caller cannot safely replay those bytes on the same socket.

### 37. Coarse Timers and a Shared Sweep

Use countdowns only where tick granularity and phase error are acceptable.
The loop uses four-second and minute ticks in `u8` slots. Validate input
before narrowing; zero disables the timer. Advance by elapsed monotonic
ticks and saturate subtraction at zero. Recheck state after each callback.

Rounding the duration up does not guarantee a minimum wait if the next
shared tick is imminent. For strict deadlines check an absolute monotonic
deadline before firing. Block until the earliest necessary event. Avoid a
periodic wake solely to look for work. Measure sweep cost at high slot counts.

See `lib/net/loop/events.odin` (`timeout`, `long_timeout`, `sweep`).

### 38. Bounded Cross-Thread Defer Ring

In `lib/net/loop/loop.odin`, `loop_defer` checks capacity, wakes the loop
and enqueues under one short lock. This order is safe because the wake
is nonblocking and the consumer takes the **same lock** before observing
the queue. A failed wake leaves nothing enqueued. Do not move the wake
outside this protocol without proving that a consumer cannot miss the job.

`run_jobs` snapshots the count and executes callbacks unlocked. Bound
payload bytes as well as slots. Specify ownership on rejection and on
shutdown with queued work. Do not publish stack data that can expire on
timeout. Test saturation, wake failure and shutdown racing a producer.
See also pattern 51.

---

## Server Memory

### 39. Small Connection State and Bounded Request Reuse

Keep only identity, lifecycle and scheduling state on an idle connection.
Acquire larger request storage on demand. Register a newly allocated object
with its owner before publishing it; roll back registration failure.
Detach from the connection and clear all borrowed views before recycling.

Set an idle byte budget and object count per worker. Release oversize
buffers and surplus slots at a defined point. Account for ownership lists
when removing slots. A free list alone retains the concurrency high-water
mark. Do not return a slot until asynchronous users are finished.

See `lib/net/http/server/connection.odin` (`acquire_extra`, `extra_reset_idle`,
`release_idle_extra`) for checked registration and reset. Compare the
[Ono burst-retention finding](../Reports/ono-audit.md). Measure idle before
and after concurrent large requests. The [HTTP benchmark](../../docs/benchmarks.md)
reported 335.87 B/connection median RSS delta including client endpoints
in the December 19 run; use the same fixture when comparing.

### 40. Normalize Options Once

Resolve defaults and disabled values at setup. Document these **per field**.
Reject invalid combinations before allocating or publishing the server.
Keep normalized options immutable for the lifetime of active work.

For example, `lib/net/http/server/server.odin` (`normalize_options`) uses
zero for the default idle timeout and negative for disabled, while negative
backpressure is invalid. Test zero, negative, smallest valid, maximum,
one beyond maximum and conflicting limits. Do not silently reduce a user's
requested work to fit an internal representation.

### 41. Encode Once, Fan Out, Drain at the Post Hook

Share an immutable frame only across subscribers with identical wire bytes.
Per-connection compression state or masking may require separate encoding.
Validate payload and checked total size before allocation. Give the frame
one owner and retain it until the last queued reference has retired.

Bound subscriber queues and aggregate pending bytes. If scheduling fails,
undo the queue insertion. Define how slow subscribers, close and failed
flushes affect delivery. Distinguish eligible, queued and delivered counts;
a successful enqueue cannot attest peer receipt.

See `lib/net/ws/server/pubsub.odin` (`publish_from`, `drain_pending`) for
shared encoding and detaching a batch before callbacks can publish again.
Test reentrant publication, one slow subscriber, rejection and disconnect
while other subscribers drain.

---

## Parser Memory Shapes

### 42. Geometric Arenas and Flat Node Arrays

For a whole tree with a single expiry, group allocations in bounded blocks.
Check alignment, remaining space and growth arithmetic before allocating.
Count **all live blocks** against the budget, including slack. If estimates
exceed the budget, reject before allocation or offer an incremental consumer.

Use stable node indices across array growth. Reserve a sentinel and check
index width before insertion. Bound element count, depth, expanded output
and processing work independently. Keep aliases as references until cycle
and expansion checks succeed. Memoize repeated subtrees; an overflow must
fail even when the configured limit is the largest representable value.

See `lib/encoding/toml/arena.odin` for block layout and
`lib/encoding/yaml/alias_budget.odin` for expansion accounting. Exercise
`test_yaml_alias_budget_and_error_positions`. Also measure wide inputs
with repeated keys: bounded memory alone does not prevent quadratic work.

---

## Bounded Storage and Damage

### 43. Caller-Owned Bounded Storage With a Conservative Fallback

When exact bookkeeping runs out of room, choose a fallback that preserves
the result. A damage tracker may repaint the entire surface. A protocol
parser cannot silently omit a field or truncate a frame.

Validate dimensions and nonempty storage before indexing the first slot.
Clip using widened coordinates before narrowing. On overflow replace the
list with a full-surface rectangle and remember full coverage. Test zero
capacity, one slot, clipped edges, repeated overflow and reset.

See `lib/gfx/canvas/damage.odin` (`rect_clip`, `damage_init`, `damage_add`).

### 44. Visit Only Covered Pixels and Prove Equivalence

For sparse strokes, compute conservative spans per row and run the same
pixel operation only within them. Prove that excluded pixels have zero
coverage and overlapping spans cannot apply blending twice. Include
antialiasing, clip offsets, stride and compositing mode in that proof.

Keep an independent simple reference in tests. Compare every channel,
including unchanged pixels, with deliberately different red and blue values.
Include tiny surfaces, extreme radii, transparency and non-default blending.
Measure narrow and wide strokes before adopting extra branching.

See `lib/gfx/canvas/corners.odin` (`stroke_row_spans`) and
`lib/gfx/canvas/stroke_band_test.odin` (`test_stroke_band_exhaustive`).

## Resource Efficiency Patterns

### 45. Bound Work Before Scanning

Apply the remaining byte and item budgets before searching a new chunk.
Allow only the delimiter lookahead the protocol requires, using checked
arithmetic. At a split CR/LF preserve just enough state to distinguish
an incomplete delimiter from a malformed one. Limit rescanning on retries.

See `lib/net/sse/parser_chunk_test.odin` (`test_parser_huge_chunk_small_line_limit`)
and `lib/net/http/parse/quick_check_test.odin`
(`test_quick_check_rejects_bare_cr_across_simd_lanes`). Include one-byte
feeds and a huge input with a tiny remaining budget.

### 46. Transfer Buffer Ownership Only After Success

Check growth errors and counts. Keep the original owner through a failed
resize or shrink. Propagate the package's error and clean up partial output.
When returning an owned slice that the caller deletes by length, transfer
only an exact allocation starting at its base. Otherwise resize successfully,
copy to exact storage, or return an owner that records the complete allocation.
An empty slice must not orphan a nonempty allocation.

See `lib/net/ssh/capture.odin` (`capture_take_buffer`) and
`lib/encoding/njson/unmarshal_seq_alloc_test.odin`
(`test_json_unmarshal_sequence_shrink_failure_cleanup`). Inject failures
at growth, final copy and shrink; verify contents, allocation balance and
no bad frees with a size-checking allocator.

### 47. Keep Fast Paths Conservative and Differential

Choose the fast path once per buffer or run when possible. If deciding
eligibility would scan the same input twice, try processing the valid
prefix as you scan. Measure both common inputs and frequent fallbacks.
Keep full differential comparisons in tests.

Optimize a provable subset. Resume the reference algorithm at a safe
boundary when a byte or state falls outside that subset. For text, an
ASCII prefix can end inside a grapheme or CR/LF pair. For JSON, test
escapes, control bytes, malformed input and short buffers.

Compare output, consumed bytes, state and errors at every boundary and
offset. See `lib/term/term_test.odin`
(`test_screen_print_crlf_and_ascii_prefix_match_grapheme_path`) and
`lib/encoding/njson/unmarshal_test.odin` (`test_json_unmarshal_string_scan_boundaries`).

### 48. Reuse Codec Buffers With Alias and Failure Guards

Specify permitted input/output overlap. Check against the entire backing
region that a write or resize can invalidate. Reject unsupported overlap
before mutation or stage the source in independent storage. Validate output
limits and any framing suffix before growing. Bound expanded output during
decoding, even when the input is small.

Restore temporarily redirected sinks on every exit. Discard incomplete
output on failure; reset or retire stateful codecs if their history cannot
be rolled back. Verify the next call after failure or require reinitialization.
See `lib/net/ws/codec/deflate_test.odin`
(`test_deflate_compress_payload_input_output_alias`,
`test_deflate_allocation_failures_propagate`).

### 49. Guard Idle, First-Use and Steady-State Costs

Measure a lifecycle: cold idle → first activation → warmed repetition →
burst → idle after reclamation → destruction. Separate allocation count,
live bytes, peak bytes, reserved storage and process RSS. Check for idle
wakeups independently. Zero allocations do not establish zero CPU usage.

For paths promising no allocations, take counters immediately before and
after the work on the allocator's owner thread. Include scratch, fallback
allocators and per-worker buffers in the measurement scope. Test first-use
failure and retry. See `lib/ui/app/app_test.odin`
(`test_runner_multi_window_idle_and_extra_deadline`), `lib/net/loop/loop_test.odin`
(`test_lazy_buffers_and_accounting`) and `tools/bench_loop/main.odin` (`storage_check`).

### 50. Verify Target-Specific Paths and Fallbacks

Select instructions from guaranteed target features. Architecture alone
does not establish instruction support. Run optimized ThinLTO tests on
the default and a conservative supported CPU target. Cross-check other
targets and identify any that were only compiled.

Compare valid and invalid inputs against a scalar reference. Measure each
format separately under equivalent flags. If the baseline fails to link,
report that separately and compare timings only on matching builds.
See `lib/id/nuuid/decode_hex_amd64.odin`, `test_simd_scalar_equivalence`
and [the UUID measurements](../../docs/benchmarks.md).

### 51. Test Protocol Output and Allocation Behavior Together

Before combining scans, capture rules for repeated fields, precedence,
whitespace and protocol versions. Keep a general writer for uncommon
cases. Verify status, headers, length digits, terminator and body. Snapshot
borrowed expected bytes before the next call can mutate their backing.

Exercise multiple requests on the same connection, partial reads, pipeline
ordering, slow clients and aborts. Count complete valid responses; a body
marker can occur in an unrelated header or span read boundaries. For memory
results isolate the load generator or explicitly include it in the scope.

Warm the connection and sample the server allocator on its owner thread.
Keep deferred callback data alive until completion or shutdown and join,
including timeout paths. See `lib/net/http/server/headers_test.odin` and
`response_head_test.odin` for allocation and exact-output checks.
