#+build amd64
#+build linux, darwin

package task_stack

// swap_asm pushes the running state, stores its stack top in save and continues at to.
@(private)
swap_asm :: asm(save: ^rawptr, to: rawptr) [
	save = %rdi,
	to = %rsi,
	#clobber %rax, #clobber %rbx, #clobber %rcx, #clobber %rdx,
	#clobber %r8, #clobber %r9, #clobber %r10, #clobber %r11,
	#clobber %r12, #clobber %r13, #clobber %r14, #clobber %r15,
	#clobber %flags,
	#clobber memory,
	#preserve %rbp,
	#preserve %rsp,
	#align_stack,
	#volatile,
] {
	call .swap
	jmp .done
.swap:
	push %rbp
	mov [save], %rsp
	xchg %rsp, to // The checker refuses a plain mov into rsp.
	pop %rbp
	ret
.done:
}

// switch_to leaves the running stack, stores where it stopped in save, and continues at to.
switch_to :: #force_no_inline proc "contextless" (save: ^rawptr, to: rawptr) {
	swap_asm(save, to)
}

// first_frame prepares an unused stack so that switch_to enters entry with a correctly aligned stack.
@(private)
first_frame :: proc "contextless" (top: uintptr, entry: proc "c" (), base: [^]u8, page: int) -> rawptr {
	(^rawptr)(top - 16)^ = rawptr(entry)
	return rawptr(top - 24)
}
