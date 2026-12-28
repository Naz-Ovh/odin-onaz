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
	size:  int, // Whole range in bytes, guard page included. A multiple of the page size.
	saved: []u8, // The used bytes while the stack is shrunk.
}

// Pool keeps finished stacks for reuse. All procedures on it may be called from any thread.
Pool :: struct {
	free:       [dynamic]Stack, // Warm stacks not in a thread cache. Guarded by lock.
	lock:       sync.Mutex,
	stack_size: int, // Bytes per stack, guard page included.
	page_size:  int,
	allocator:  runtime.Allocator,
	warm_total: int, // Atomic: stacks in free plus all thread caches. Never above MAX_WARM_STACKS.
	dead:       bool, // Guarded by lock. Set by pool_destroy.
}

DEFAULT_STACK_SIZE :: 256 * 1024
MAX_WARM_STACKS :: 1024 // Warm stacks kept for reuse, in total over all threads.
LOCAL_WARM_STACKS :: 8 // Warm stacks in one thread cache.
KEEP_ON_RELEASE :: 32 * 1024 // Top bytes kept resident when a deep stack is released.

@(private, thread_local)
tls_owner: ^Pool
@(private, thread_local)
tls_cache: [LOCAL_WARM_STACKS]Stack
@(private, thread_local)
tls_count: int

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
	if total < stack_size {
		return .Out_Of_Memory
	}
	p^ = {stack_size = total, page_size = page, allocator = allocator}
	p.free.allocator = allocator
	return nil
}

// pool_destroy requires all stacks released and every other thread flushed or ended through Odin's thread API.
pool_destroy :: proc(p: ^Pool) {
	if p == nil {
		return
	}
	if tls_owner == p {
		local_flush()
	}
	sync.lock(&p.lock)
	p.dead = true
	free_list := p.free
	p.free = {}
	sync.unlock(&p.lock)
	for &s in free_list {
		backend_unmap(s.base, s.size)
	}
	delete(free_list)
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
	taken, warm := warm_take(p)
	s = taken
	if !warm {
		s.base = backend_map(p.page_size, p.stack_size) or_return
		s.size = p.stack_size
	}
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
		if !backend_commit(uintptr(s.base) + uintptr(p.page_size), s.size - p.page_size) {
			backend_unmap(s.base, s.size)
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

// copy_stack_bytes copies used stack bytes. ASan stays off: the bytes live in mapped stack pages, with red zones between frames, not in ASan allocations.
@(private = "file", no_sanitize_address)
copy_stack_bytes :: proc(dst, src: []u8) {
	copy(dst, src)
}

// stack_shrink keeps only the used bytes of a stopped stack and gives its pages back to the system.
@(require_results)
stack_shrink :: proc(p: ^Pool, s: ^Stack) -> Error {
	if p == nil || s == nil || s.base == nil {
		return .Unsupported
	}
	if s.saved != nil {
		return .Not_Shrunk
	}
	top := stack_top(s)
	sp := uintptr(s.sp)
	usable_start := uintptr(s.base) + uintptr(p.page_size)
	if sp < usable_start || sp > top {
		return .Unsupported
	}
	used := int(top - sp)
	usable := s.size - p.page_size
	if align_up_int(used, p.page_size) >= usable {
		return .Not_Shrunk
	}
	saved, aerr := make([]u8, used, p.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	copy_stack_bytes(saved, ([^]u8)(s.sp)[:used])
	if !backend_drop(usable_start, usable) {
		delete(saved, p.allocator)
		return .Out_Of_Memory
	}
	s.saved = saved
	return nil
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
	usable_start := uintptr(s.base) + uintptr(p.page_size)
	if !backend_commit(usable_start, s.size - p.page_size) {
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

// local_flush moves this thread's cached stacks to the global list of their pool, or unmaps them if the pool is dead.
local_flush :: proc() {
	owner := tls_owner
	n := tls_count
	if owner == nil || n == 0 {
		tls_owner = nil
		tls_count = 0
		return
	}
	tls_owner = nil
	tls_count = 0
	failed: [LOCAL_WARM_STACKS]Stack
	failed_n := 0
	sync.lock(&owner.lock)
	for i in 0 ..< n {
		if owner.dead {
			failed[failed_n] = tls_cache[i]
			failed_n += 1
		} else {
			_, aerr := append(&owner.free, tls_cache[i])
			if aerr != nil {
				failed[failed_n] = tls_cache[i]
				failed_n += 1
			}
		}
		tls_cache[i] = {}
	}
	sync.unlock(&owner.lock)
	unmap_many(owner, failed[:failed_n])
}

// local_refill takes up to LOCAL_WARM_STACKS stacks from the global list into this thread cache.
local_refill :: proc(p: ^Pool) -> bool {
	sync.lock(&p.lock)
	for tls_count < LOCAL_WARM_STACKS && len(p.free) > 0 {
		tls_cache[tls_count] = pop(&p.free)
		tls_count += 1
	}
	sync.unlock(&p.lock)
	return tls_count > 0
}

// warm_take pops one warm stack for p, from this thread cache or by refilling it from the global list.
warm_take :: proc(p: ^Pool) -> (s: Stack, ok: bool) {
	if tls_owner == p && tls_count > 0 {
		tls_count -= 1
		s = tls_cache[tls_count]
		tls_cache[tls_count] = {}
		// Seq-cst: pairs with the reservation in warm_put, so warm_total counts every warm stack once.
		sync.atomic_add(&p.warm_total, -1)
		return s, true
	}
	if tls_owner != nil && tls_owner != p {
		local_flush()
	}
	tls_owner = p
	if !local_refill(p) {
		return {}, false
	}
	tls_count -= 1
	s = tls_cache[tls_count]
	tls_cache[tls_count] = {}
	sync.atomic_add(&p.warm_total, -1)
	return s, true
}

// warm_put keeps s for reuse in this thread cache, a flush to the global list, or unmaps it past the warm maximum.
warm_put :: proc(p: ^Pool, s: Stack) {
	// Seq-cst reservation: the old value decides, so at most MAX_WARM_STACKS stacks are ever stored.
	if sync.atomic_add(&p.warm_total, 1) >= MAX_WARM_STACKS {
		sync.atomic_add(&p.warm_total, -1)
		backend_unmap(s.base, s.size)
		return
	}
	if tls_owner != nil && tls_owner != p {
		local_flush()
	}
	tls_owner = p
	if tls_count >= LOCAL_WARM_STACKS {
		local_flush()
		tls_owner = p
	}
	tls_cache[tls_count] = s
	tls_count += 1
}

// unmap_many gives stacks back and drops their warm reservations.
unmap_many :: proc(p: ^Pool, stacks: []Stack) {
	for &s in stacks {
		backend_unmap(s.base, s.size)
		sync.atomic_add(&p.warm_total, -1)
	}
}

// trim_deep gives the pages below the top KEEP_ON_RELEASE bytes of a deep stack back.
trim_deep :: proc(p: ^Pool, s: ^Stack) {
	top := stack_top(s)
	sp := uintptr(s.sp)
	if sp <= uintptr(s.base) || sp >= top {
		return
	}
	if int(top - sp) <= KEEP_ON_RELEASE + p.page_size {
		return
	}
	drop_start := int(uintptr(s.base)) + p.page_size
	drop_end := align_down_int(int(top) - KEEP_ON_RELEASE, p.page_size)
	if drop_end > drop_start {
		// Best effort: if the call fails, the pages simply stay mapped.
		_ = backend_drop(uintptr(drop_start), drop_end - drop_start)
	}
}

// align_up_int rounds v up to a multiple of a, which must be a power of two.
align_up_int :: proc "contextless" (v: int, a: int) -> int {
	return (v + a - 1) & ~(a - 1)
}

// align_down_int rounds v down to a multiple of a, which must be a power of two.
align_down_int :: proc "contextless" (v: int, a: int) -> int {
	return v & ~(a - 1)
}
