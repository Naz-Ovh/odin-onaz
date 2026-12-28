#+build windows
#+build amd64

package task_stack

// TIB offsets on Windows amd64: StackBase at 0x08, StackLimit at 0x10, DeallocationStack at 0x1478.
// swap_asm pushes the callee-saved registers of the running task, stores its stack top in save and continues at to.
// The compiler saves xmm6 to xmm15 around this template, as on amd64 SysV.
// The frame also carries the three TIB stack fields of the running task, so the task continued at to gets its own fields back.
@(private)
swap_asm :: asm(save: ^rawptr, to: rawptr) [
	save = %rcx,
	to = %rdx,
	#clobber %rax,
	#clobber %xmm6,
	#clobber %xmm7,
	#clobber %xmm8,
	#clobber %xmm9,
	#clobber %xmm10,
	#clobber %xmm11,
	#clobber %xmm12,
	#clobber %xmm13,
	#clobber %xmm14,
	#clobber %xmm15,
	#clobber %flags,
	#clobber memory,
	#preserve %rbx,
	#preserve %rbp,
	#preserve %rsi,
	#preserve %rdi,
	#preserve %r12,
	#preserve %r13,
	#preserve %r14,
	#preserve %r15,
	#preserve %rsp,
	#align_stack,
	#volatile,
] {
	test %rcx, %rcx
	jz .done
	sub %rsp, 8
	lea %rax, [.done]
	mov [%rsp], %rax
	push %rbx
	push %rbp
	push %rsi
	push %rdi
	push %r12
	push %r13
	push %r14
	push %r15
	sub %rsp, 24
	mov %rax, [%gs:0x08]
	mov [%rsp + 16], %rax
	mov %rax, [%gs:0x10]
	mov [%rsp + 8], %rax
	mov %rax, [%gs:0x1478]
	mov [%rsp], %rax
	mov [save], %rsp
	mov %rax, to
	xchg %rsp, %rax
	mov %rax, [%rsp]
	mov [%gs:0x1478], %rax
	mov %rax, [%rsp + 8]
	mov [%gs:0x10], %rax
	mov %rax, [%rsp + 16]
	mov [%gs:0x08], %rax
	add %rsp, 24
	pop %r15
	pop %r14
	pop %r13
	pop %r12
	pop %rdi
	pop %rsi
	pop %rbp
	pop %rbx
	ret
.done:
}

// switch_to leaves the running stack, stores where it stopped in save, and continues at to.
switch_to :: #force_no_inline proc "contextless" (save: ^rawptr, to: rawptr) {
	swap_asm(save, to)
}

// first_frame prepares an unused stack so that switch_to enters entry with a correctly aligned stack.
// The frame is the one swap_asm builds: TIB fields, then rbx to r15, then the return slot.
// The return slot leaves shadow space above it, as a real call would.
@(private)
first_frame :: proc "contextless" (top: uintptr, entry: proc "c" (), base: [^]u8, page: int) -> rawptr {
	sp := top - 136
	bytes := ([^]u8)(sp)[:136]
	for &b in bytes {
		b = 0
	}
	(^rawptr)(sp)^ = rawptr(base)
	(^rawptr)(sp + 8)^ = rawptr(uintptr(base) + uintptr(page))
	(^rawptr)(sp + 16)^ = rawptr(top)
	(^rawptr)(top - 48)^ = rawptr(entry)
	return rawptr(sp)
}
