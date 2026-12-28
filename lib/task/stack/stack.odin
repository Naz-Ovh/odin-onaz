// Package task_stack gives every task its own stack: memory, reuse, shrinking and the switch.
package task_stack

import "base:runtime"
import "core:sync"

Error :: enum {
	None,
	Out_Of_Memory,
	Unsupported, // No switch or no memory backend for this system.
	Not_Shrunk, // stack_shrink saved nothing: the used part fills the stack.
}

// Stack is one address range. sp is where its task stopped; it is only valid while the task does not run.
Stack :: struct {
	sp:    rawptr,
	base:  [^]u8, // Lowest address, a page that is never accessible.
	saved: []u8, // The used bytes while the stack is shrunk.
	size:  i32, // Whole range in bytes, guard page included. A multiple of the page size.
	slab:  i32, // Index of this stack's slab in Pool.slabs.
}

// Drop_Range is one range for backend_drop_many. done counts dropped bytes from addr; -1 means a failed vectored call may have dropped a prefix.
Drop_Range :: struct {
	addr: uintptr,
	size: int,
	done: int,
}

// Pool keeps finished stacks for reuse. All procedures on it may be called from any thread.
Pool :: struct {
	warm:       [dynamic]Stack, // Warm stacks not in a thread cache. Guarded by lock.
	cold:       [dynamic]Stack, // Cold stacks (pages given back) not in a thread cache. Always has room for every stack, so none is lost when memory is full. Guarded by lock.
	stacks:     int, // Stacks in all slabs. Guarded by lock.
	slabs:      [dynamic]Slab, // Indices never move. The entry of a trimmed slab waits in the free_slab list for the next slab. Guarded by lock.
	free_slab:  i32, // 1 + index of the first empty entry in slabs, 0 when there is none. Guarded by lock.
	lock:       sync.Mutex,
	stack_size: int, // Bytes per stack, guard page included.
	page_size:  int,
	allocator:  runtime.Allocator,
	dead:       bool, // Guarded by lock. Set by pool_destroy.
}

DEFAULT_STACK_SIZE :: 256 * 1024
MAX_WARM_STACKS :: 1024 // Warm stacks in the pool list; thread caches come on top.
LOCAL_WARM_STACKS :: 64 // Warm stacks in one thread cache.
CACHE_REFILL_STACKS :: 32 // Stacks moved between a thread cache and the pool list at once.
DROP_BATCH_STACKS :: 32 // Stacks dropped with one vectored call by one thread.
SLAB_STACKS :: 64 // Stacks mapped in one slab.
KEEP_ON_RELEASE :: 32 * 1024 // Top bytes kept resident when a deep stack is released.

@(private)
force_single_drop: i32 // Atomic: nonzero forces single drops in backend_drop_many (tests).

@(private)
cleaner_once: sync.Once

// pool_init prepares an empty pool; stack_size is the reserved address range of each stack.
@(require_results)
pool_init :: proc(p: ^Pool, stack_size := DEFAULT_STACK_SIZE, allocator := context.allocator) -> Error {
	if !BACKEND_SUPPORTED {
		return .Unsupported
	}
	page := backend_page_size()
	if page <= 0 {
		return .Unsupported
	}
	if stack_size < 0 || stack_size > int(~uint(0) >> 1) - (page - 1) {
		return .Out_Of_Memory
	}
	sync.once_do(&cleaner_once, register_tls_cleaner)
	total := align_up_int(stack_size, page)
	if total < 2 * page {
		total = 2 * page
	}
	if total < stack_size || total > int(max(i32)) {
		return .Out_Of_Memory
	}
	p^ = {stack_size = total, page_size = page, allocator = allocator}
	p.warm.allocator = allocator
	p.cold.allocator = allocator
	p.slabs.allocator = allocator
	return nil
}

// pool_destroy requires all stacks released and every other thread flushed or ended through Odin's thread API; it unmaps every slab.
pool_destroy :: proc(p: ^Pool) {
	if p == nil {
		return
	}
	if tls_owner == p {
		local_flush()
	}
	stack_size := p.stack_size
	sync.lock(&p.lock)
	if p.dead {
		sync.unlock(&p.lock)
		return
	}
	p.dead = true
	slabs := p.slabs
	warm := p.warm
	cold := p.cold
	p.slabs = {}
	p.warm = {}
	p.cold = {}
	sync.unlock(&p.lock)
	for slab in slabs {
		if slab.base != nil && slab.count > 0 {
			backend_unmap(slab.base, int(slab.count) * stack_size)
		}
	}
	delete(slabs)
	delete(warm)
	delete(cold)
	p^ = {}
}

// pool_flush moves this thread's cached stacks to their pool before that pool is destroyed.
pool_flush :: proc() {
	local_flush()
}

// stack_acquire takes a free stack or reserves a new one, ready to enter entry at the first switch.
@(require_results)
stack_acquire :: proc(p: ^Pool, entry: proc "c" ()) -> (s: Stack, err: Error) {
	if p == nil || p.page_size <= 0 {
		return {}, .Unsupported
	}
	taken, is_cold, ok := cache_take(p)
	if !ok {
		taken = slab_acquire_first(p) or_return
		is_cold = true
	}
	if is_cold && !backend_commit(stack_usable_start(p, &taken), int(taken.size) - p.page_size) {
		cold_put(p, taken)
		return {}, .Out_Of_Memory
	}
	s = taken
	s.saved = nil
	s.sp = first_frame(stack_top(&s), entry, s.base, p.page_size)
	return s, nil
}

// stack_release gives a stack back whose task has ended. The caller must run on another stack.
stack_release :: proc(p: ^Pool, s: ^Stack) {
	if p == nil || s == nil || s.base == nil {
		if s != nil {
			s^ = {}
		}
		return
	}
	if s.saved != nil {
		delete(s.saved, p.allocator)
		s.saved = nil
		if !backend_commit(stack_usable_start(p, s), int(s.size) - p.page_size) {
			// The shrink already gave the pages back, so the stack joins the cold stacks.
			cold_put(p, s^)
			s^ = {}
			return
		}
	}
	trim_deep(p, s)
	warm_put(p, s^)
	s^ = {}
}

// stack_top is the end of the range; the stack grows down from here.
stack_top :: proc "contextless" (s: ^Stack) -> uintptr {
	return uintptr(s.base) + uintptr(s.size)
}

// stack_usable_start is the first usable address, just above the guard page.
stack_usable_start :: proc "contextless" (p: ^Pool, s: ^Stack) -> uintptr {
	return uintptr(s.base) + uintptr(p.page_size)
}

// copy_stack_bytes copies used stack bytes. ASan stays off: the bytes live in mapped stack pages, with red zones between frames, not in ASan allocations.
@(private = "file", no_sanitize_address)
copy_stack_bytes :: proc(dst, src: []u8) {
	copy(dst, src)
}

// Shrink_Pending is one copied stack waiting for its pages to be given back.
Shrink_Pending :: struct {
	s:     ^Stack,
	saved: []u8,
	addr:  uintptr,
	size:  int,
}

// shrink_prepare copies the used bytes of a stopped stack without touching s.saved yet.
shrink_prepare :: proc(p: ^Pool, s: ^Stack) -> (saved: []u8, addr: uintptr, size: int, err: Error) {
	if s.saved != nil {
		return nil, 0, 0, .Not_Shrunk
	}
	top := stack_top(s)
	sp := uintptr(s.sp)
	usable_start := stack_usable_start(p, s)
	if sp < usable_start || sp > top {
		return nil, 0, 0, .Unsupported
	}
	used := int(top - sp)
	usable := int(s.size) - p.page_size
	if align_up_int(used, p.page_size) >= usable {
		return nil, 0, 0, .Not_Shrunk
	}
	block, aerr := make([]u8, used, p.allocator)
	if aerr != nil {
		return nil, 0, 0, .Out_Of_Memory
	}
	copy_stack_bytes(block, ([^]u8)(s.sp)[:used])
	return block, usable_start, usable, nil
}

// shrink_restore_dropped writes copied bytes back over pages a failed drop may have taken, then frees the copy.
shrink_restore_dropped :: proc(p: ^Pool, pending: Shrink_Pending) {
	copy_stack_bytes(([^]u8)(pending.s.sp)[:len(pending.saved)], pending.saved)
	delete(pending.saved, p.allocator)
}

// stack_shrink keeps only the used bytes of a stopped stack and gives its pages back to the system.
@(require_results)
stack_shrink :: proc(p: ^Pool, s: ^Stack) -> Error {
	if p == nil || s == nil || s.base == nil {
		return .Unsupported
	}
	saved, addr, size, err := shrink_prepare(p, s)
	if err != nil {
		return err
	}
	if !backend_drop(addr, size) {
		delete(saved, p.allocator)
		return .Out_Of_Memory
	}
	s.saved = saved
	return nil
}

// stack_shrink_many shrinks every shrinkable stopped stack in stacks, dropping their pages in batches of 64.
stack_shrink_many :: proc(p: ^Pool, stacks: []^Stack) {
	if p == nil || len(stacks) == 0 {
		return
	}
	pending: [dynamic]Shrink_Pending
	pending.allocator = p.allocator
	if rerr := reserve(&pending, len(stacks)); rerr != nil {
		for ptr in stacks {
			if ptr != nil {
				_ = stack_shrink(p, ptr)
			}
		}
		return
	}
	pending_failed := false
	for ptr in stacks {
		if ptr == nil || ptr.base == nil {
			continue
		}
		saved, addr, size, err := shrink_prepare(p, ptr)
		if err != nil {
			continue // Already saved, too full, or no memory for the copy: the stack stays as it is.
		}
		_, aerr := append(&pending, Shrink_Pending{s = ptr, saved = saved, addr = addr, size = size})
		if aerr != nil {
			pending_failed = true
			delete(saved, p.allocator)
		}
	}
	if pending_failed {
		for item in pending {
			delete(item.saved, p.allocator)
		}
		delete(pending)
		for ptr in stacks {
			if ptr != nil {
				_ = stack_shrink(p, ptr)
			}
		}
		return
	}
	for base := 0; base < len(pending); base += SLAB_STACKS {
		end := min(base + SLAB_STACKS, len(pending))
		ranges: [SLAB_STACKS]Drop_Range
		for item, i in pending[base:end] {
			ranges[i] = {addr = item.addr, size = item.size}
		}
		backend_drop_many(ranges[:end - base])
		for item, i in pending[base:end] {
			done := ranges[i].done
			if done < item.size {
				if done >= 0 {
					if backend_drop(item.addr + uintptr(done), item.size - done) {
						done = item.size
					}
				} else if backend_drop(item.addr, item.size) {
					done = item.size
				}
			}
			if done >= item.size {
				item.s.saved = item.saved
			} else {
				if done != 0 {
					shrink_restore_dropped(p, item)
				} else {
					delete(item.saved, p.allocator)
				}
			}
		}
	}
	delete(pending)
}

// stack_restore puts the used bytes back to the same addresses. It must run before the next switch to s.
@(require_results)
stack_restore :: proc(p: ^Pool, s: ^Stack) -> Error {
	if p == nil || s == nil || s.base == nil {
		return .Unsupported
	}
	if s.saved == nil {
		return nil
	}
	if !backend_commit(stack_usable_start(p, s), int(s.size) - p.page_size) {
		return .Out_Of_Memory
	}
	copy_stack_bytes(([^]u8)(s.sp)[:len(s.saved)], s.saved)
	delete(s.saved, p.allocator)
	s.saved = nil
	return nil
}

// register_tls_cleaner installs the thread-exit flush once per program.
register_tls_cleaner :: proc() {
	runtime.add_thread_local_cleaner(flush_tls_at_thread_exit)
}

// flush_tls_at_thread_exit moves this thread's warm stacks to its pool when the thread ends.
flush_tls_at_thread_exit :: proc() {
	local_flush()
}

// trim_deep gives the pages below the top KEEP_ON_RELEASE bytes back when the task ended deep. A task that came back from deeper calls is not seen here; pool_trim gives those pages back.
trim_deep :: proc(p: ^Pool, s: ^Stack) {
	top := stack_top(s)
	sp := uintptr(s.sp)
	if sp <= stack_usable_start(p, s) || sp >= top || int(top - sp) <= KEEP_ON_RELEASE + p.page_size {
		return
	}
	r := deep_range(p, s)
	if r.size > 0 {
		// Best effort: if the call fails, the pages simply stay mapped.
		_ = backend_discard(r.addr, r.size)
	}
}

// deep_range is the part of a stack below the top KEEP_ON_RELEASE bytes; its size is 0 when the stack is too small for one.
deep_range :: proc(p: ^Pool, s: ^Stack) -> Drop_Range {
	start := stack_usable_start(p, s)
	end := uintptr(align_down_int(int(stack_top(s)) - KEEP_ON_RELEASE, p.page_size))
	if end <= start {
		return {addr = start}
	}
	return {addr = start, size = int(end - start)}
}

// align_up_int rounds v up to a multiple of a, which must be a power of two.
align_up_int :: proc "contextless" (v: int, a: int) -> int {
	return (v + a - 1) & ~(a - 1)
}

// align_down_int rounds v down to a multiple of a, which must be a power of two.
align_down_int :: proc "contextless" (v: int, a: int) -> int {
	return v & ~(a - 1)
}
