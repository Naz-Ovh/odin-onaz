package task_stack

import "base:intrinsics"
import "core:sys/linux"
import "core:sys/posix"
import "core:sync"

BACKEND_SUPPORTED :: true

@(private)
guard_install_unsupported: i32
@(private)
process_guard_unsupported: i32
@(private)
process_drop_unsupported: i32

// Iovec is the kernel iovec passed to process_madvise.
Iovec :: struct {
	base: rawptr,
	len:  uint,
}

// backend_page_size is the system page size; the guard page is one page.
backend_page_size :: proc() -> int {
	v := int(posix.sysconf(._PAGESIZE))
	if v <= 0 {
		return 4096
	}
	return v
}

// backend_map_slab reserves count stacks in one mapping and installs every guard page.
@(private, require_results)
backend_map_slab :: proc(page: int, size: int, count: int) -> (base: [^]u8, err: Error) {
	if page <= 0 || size <= 0 || count <= 0 || count > SLAB_STACKS {
		return nil, .Out_Of_Memory
	}
	total := size * count
	if total / count != size {
		return nil, .Out_Of_Memory
	}
	p, e := linux.mmap(0, uint(total), {.READ, .WRITE}, {.PRIVATE, .ANONYMOUS, .NORESERVE}, -1, 0)
	if e != nil {
		return nil, .Out_Of_Memory
	}
	if !install_guards(p, page, size, count) {
		_ = linux.munmap(p, uint(total))
		return nil, .Out_Of_Memory
	}
	return ([^]u8)(p), nil
}

// install_guards installs the guard page of each of count stacks, with one vectored call where available.
install_guards :: proc(p: rawptr, page: int, size: int, count: int) -> bool {
	if count == 1 {
		return install_guard(p, page, false)
	}
	// Seq-Cst load pairs with the store below, so the unsupported result is visible to every mapping thread.
	if sync.atomic_load(&process_guard_unsupported) == 0 && sync.atomic_load(&force_single_drop) == 0 {
		iovecs: [SLAB_STACKS]Iovec
		for i in 0 ..< count {
			iovecs[i] = {base = rawptr(uintptr(p) + uintptr(i * size)), len = uint(page)}
		}
		ret := process_madvise(iovecs[:count], linux.MAdvice(102))
		if ret >= 0 {
			done := ret / page
			for i in done ..< count {
				if !install_guard(rawptr(uintptr(p) + uintptr(i * size)), page, false) {
					return false
				}
			}
			return true
		}
		// Seq-Cst store makes the unsupported result visible to every mapping thread.
		sync.atomic_store(&process_guard_unsupported, 1)
	}
	for i in 0 ..< count {
		if !install_guard(rawptr(uintptr(p) + uintptr(i * size)), page, false) {
			return false
		}
	}
	return true
}

// install_guard protects the first page, using mprotect when guard installation is unavailable.
@(private)
install_guard :: proc(p: rawptr, page: int, force_fallback: bool) -> bool {
	// Seq-cst makes the unsupported result visible to every mapping thread.
	if !force_fallback && sync.atomic_load(&guard_install_unsupported) == 0 {
		err := linux.madvise(p, uint(page), linux.MAdvice(102))
		if err == nil {
			return true
		}
		if err != .EINVAL {
			return false
		}
		sync.atomic_store(&guard_install_unsupported, 1)
	}
	return linux.mprotect(p, uint(page), {}) == nil
}

// process_madvise applies advice to our own process through PIDFD_SELF; a negative result is -errno.
process_madvise :: proc(iovecs: []Iovec, advice: linux.MAdvice) -> int {
	// ~uintptr(9999) is PIDFD_SELF (-10000) sign-extended to a full word.
	ret := intrinsics.syscall(linux.SYS_process_madvise, ~uintptr(9999), uintptr(raw_data(iovecs)), uintptr(len(iovecs)), uintptr(int(advice)), uintptr(0))
	return int(i64(ret))
}

// backend_unmap gives the whole range back.
@(private)
backend_unmap :: proc(base: [^]u8, size: int) {
	_ = linux.munmap(base, uint(size))
}

// backend_drop gives the pages in the range back; touching them later faults in zero pages.
@(private, require_results)
backend_drop :: proc(addr: uintptr, size: int) -> bool {
	return linux.madvise(rawptr(addr), uint(size), .DONTNEED) == nil
}

// backend_discard gives the pages of a warm stack back; the range stays usable.
@(private, require_results)
backend_discard :: proc(addr: uintptr, size: int) -> bool {
	return backend_drop(addr, size)
}

// backend_drop_many drops every range, with one process_madvise call per 64 ranges where available.
@(private)
backend_drop_many :: proc(ranges: []Drop_Range) {
	for offset := 0; offset < len(ranges); offset += SLAB_STACKS {
		end := min(offset + SLAB_STACKS, len(ranges))
		drop_chunk(ranges[offset:end])
	}
}

// drop_chunk drops one chunk of at most SLAB_STACKS ranges and records how far each range got.
drop_chunk :: proc(ranges: []Drop_Range) {
	for &r in ranges {
		r.done = 0
	}
	// Seq-Cst loads pair with the stores below, so unsupported results are visible to every thread.
	if sync.atomic_load(&process_drop_unsupported) != 0 || sync.atomic_load(&force_single_drop) != 0 {
		drop_single_each(ranges, 0, 0)
		return
	}
	iovecs: [SLAB_STACKS]Iovec
	for r, i in ranges {
		iovecs[i] = {base = rawptr(r.addr), len = uint(r.size)}
	}
	ret := process_madvise(iovecs[:len(ranges)], .DONTNEED)
	if ret < 0 {
		// Seq-Cst store makes the unsupported result visible to every dropping thread.
		sync.atomic_store(&process_drop_unsupported, 1)
		drop_single_each(ranges, 0, -1)
		return
	}
	remaining := ret
	start := 0
	for i in 0 ..< len(ranges) {
		if remaining <= 0 {
			start = i
			break
		}
		take := min(remaining, ranges[i].size)
		ranges[i].done = take
		remaining -= take
		if take < ranges[i].size {
			start = i
			break
		}
		if i == len(ranges) - 1 {
			start = len(ranges)
		}
	}
	if start < len(ranges) {
		prefix := ranges[start].done
		drop_single_each(ranges[start:], prefix, 0)
	}
}

// drop_single_each drops ranges with single madvise calls, keeping any known dropped prefix in done.
drop_single_each :: proc(ranges: []Drop_Range, first_prefix: int, fail_done: int) {
	for i in 0 ..< len(ranges) {
		prefix := 0
		if i == 0 {
			prefix = first_prefix
		}
		if backend_drop(ranges[i].addr + uintptr(prefix), ranges[i].size - prefix) {
			ranges[i].done = ranges[i].size
		} else if prefix > 0 {
			ranges[i].done = prefix
		} else {
			ranges[i].done = fail_done
		}
	}
}

// backend_commit has nothing to do on Linux: dropped pages fault back on the first touch.
@(private, require_results)
backend_commit :: proc(addr: uintptr, size: int) -> bool {
	return true
}
