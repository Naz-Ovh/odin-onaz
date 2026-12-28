#+build arm64
#+build linux, darwin

package task_stack

// swap_asm stores the running task's stack top in save and continues at to.
// The compiler saves the callee-saved registers around this template, as on amd64.
// The frame holds where to continue inside this template, the return to the caller, and the frame pointer.
// It is 32 bytes because sp must stay a multiple of 16 on arm64.
@(private)
swap_asm :: asm(save: ^rawptr, to: rawptr) [
	save = %x0,
	to = %x1,
	#clobber %x9,
	#clobber %x19,
	#clobber %x20,
	#clobber %x21,
	#clobber %x22,
	#clobber %x23,
	#clobber %x24,
	#clobber %x25,
	#clobber %x26,
	#clobber %x27,
	#clobber %x28,
	#clobber %v8,
	#clobber %v9,
	#clobber %v10,
	#clobber %v11,
	#clobber %v12,
	#clobber %v13,
	#clobber %v14,
	#clobber %v15,
	#clobber memory,
	#preserve %x29,
	#preserve %x30,
	#preserve %sp,
	#align_stack,
	#volatile,
] {
	cbz %x0, .done
	sub %sp, %sp, 32
	adr %x9, .done
	str %x9, [%sp]
	str %x30, [%sp + 8]
	str %x29, [%sp + 16]
	add %x9, %sp, 0
	str %x9, [save]
	mov %sp, to
	ldr %x9, [%sp]
	ldr %x30, [%sp + 8]
	ldr %x29, [%sp + 16]
	add %sp, %sp, 32
	ret %x9
.done:
}

// switch_to leaves the running stack, stores where it stopped in save, and continues at to.
switch_to :: #force_no_inline proc "contextless" (save: ^rawptr, to: rawptr) {
	swap_asm(save, to)
}

// first_frame prepares an unused stack so that switch_to enters entry with a correctly aligned stack.
@(private)
first_frame :: proc "contextless" (top: uintptr, entry: proc "c" (), base: [^]u8, page: int) -> rawptr {
	frame := top - 32
	(^rawptr)(frame)^ = rawptr(entry)
	(^rawptr)(frame + 8)^ = rawptr(entry)
	(^rawptr)(frame + 16)^ = nil
	return rawptr(frame)
}
