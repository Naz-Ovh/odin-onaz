package async

// thread_0 starts a blocking task with no arguments and a result.
@(require_results)
thread_0 :: proc(f: proc() -> $R) -> Task(R) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box0(R)), align_of(Box0(R)), alloc)
	if raw == nil {
		return Task(R){inline = true, inline_result = f()}
	}
	box := cast(^Box0(R))raw
	box.f = f
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box0(R))rec
		b.result = b.f()
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		result := box.result
		free_inline_box(&box.hdr)
		return Task(R){inline = true, inline_result = result}
	}
	return Task(R){rec = &box.hdr, result_ptr = &box.result}
}

// thread_0v starts a blocking task with no arguments and no result.
@(require_results)
thread_0v :: proc(f: proc()) -> Task(None) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box0V), align_of(Box0V), alloc)
	if raw == nil {
		f()
		return Task(None){inline = true}
	}
	box := cast(^Box0V)raw
	box.f = f
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box0V)rec
		b.f()
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		free_inline_box(&box.hdr)
		return Task(None){inline = true}
	}
	return Task(None){rec = &box.hdr}
}

// thread_1 starts a blocking task with one argument and a result.
@(require_results)
thread_1 :: proc(f: proc($A) -> $R, a0: A) -> Task(R) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box1(R, A)), align_of(Box1(R, A)), alloc)
	if raw == nil {
		return Task(R){inline = true, inline_result = f(a0)}
	}
	box := cast(^Box1(R, A))raw
	box.f = f
	box.a0 = a0
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box1(R, A))rec
		b.result = b.f(b.a0)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		result := box.result
		free_inline_box(&box.hdr)
		return Task(R){inline = true, inline_result = result}
	}
	return Task(R){rec = &box.hdr, result_ptr = &box.result}
}

// thread_1v starts a blocking task with one argument and no result.
@(require_results)
thread_1v :: proc(f: proc($A), a0: A) -> Task(None) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box1V(A)), align_of(Box1V(A)), alloc)
	if raw == nil {
		f(a0)
		return Task(None){inline = true}
	}
	box := cast(^Box1V(A))raw
	box.f = f
	box.a0 = a0
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box1V(A))rec
		b.f(b.a0)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		free_inline_box(&box.hdr)
		return Task(None){inline = true}
	}
	return Task(None){rec = &box.hdr}
}

// thread_2 starts a blocking task with two arguments and a result.
@(require_results)
thread_2 :: proc(f: proc($A, $B) -> $R, a0: A, a1: B) -> Task(R) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box2(R, A, B)), align_of(Box2(R, A, B)), alloc)
	if raw == nil {
		return Task(R){inline = true, inline_result = f(a0, a1)}
	}
	box := cast(^Box2(R, A, B))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box2(R, A, B))rec
		b.result = b.f(b.a0, b.a1)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		result := box.result
		free_inline_box(&box.hdr)
		return Task(R){inline = true, inline_result = result}
	}
	return Task(R){rec = &box.hdr, result_ptr = &box.result}
}

// thread_2v starts a blocking task with two arguments and no result.
@(require_results)
thread_2v :: proc(f: proc($A, $B), a0: A, a1: B) -> Task(None) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box2V(A, B)), align_of(Box2V(A, B)), alloc)
	if raw == nil {
		f(a0, a1)
		return Task(None){inline = true}
	}
	box := cast(^Box2V(A, B))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box2V(A, B))rec
		b.f(b.a0, b.a1)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		free_inline_box(&box.hdr)
		return Task(None){inline = true}
	}
	return Task(None){rec = &box.hdr}
}

// thread_3 starts a blocking task with three arguments and a result.
@(require_results)
thread_3 :: proc(f: proc($A, $B, $C) -> $R, a0: A, a1: B, a2: C) -> Task(R) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box3(R, A, B, C)), align_of(Box3(R, A, B, C)), alloc)
	if raw == nil {
		return Task(R){inline = true, inline_result = f(a0, a1, a2)}
	}
	box := cast(^Box3(R, A, B, C))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box3(R, A, B, C))rec
		b.result = b.f(b.a0, b.a1, b.a2)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		result := box.result
		free_inline_box(&box.hdr)
		return Task(R){inline = true, inline_result = result}
	}
	return Task(R){rec = &box.hdr, result_ptr = &box.result}
}

// thread_3v starts a blocking task with three arguments and no result.
@(require_results)
thread_3v :: proc(f: proc($A, $B, $C), a0: A, a1: B, a2: C) -> Task(None) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box3V(A, B, C)), align_of(Box3V(A, B, C)), alloc)
	if raw == nil {
		f(a0, a1, a2)
		return Task(None){inline = true}
	}
	box := cast(^Box3V(A, B, C))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box3V(A, B, C))rec
		b.f(b.a0, b.a1, b.a2)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		free_inline_box(&box.hdr)
		return Task(None){inline = true}
	}
	return Task(None){rec = &box.hdr}
}

// thread_4 starts a blocking task with four arguments and a result.
@(require_results)
thread_4 :: proc(f: proc($A, $B, $C, $D) -> $R, a0: A, a1: B, a2: C, a3: D) -> Task(R) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box4(R, A, B, C, D)), align_of(Box4(R, A, B, C, D)), alloc)
	if raw == nil {
		return Task(R){inline = true, inline_result = f(a0, a1, a2, a3)}
	}
	box := cast(^Box4(R, A, B, C, D))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.a3 = a3
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box4(R, A, B, C, D))rec
		b.result = b.f(b.a0, b.a1, b.a2, b.a3)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		result := box.result
		free_inline_box(&box.hdr)
		return Task(R){inline = true, inline_result = result}
	}
	return Task(R){rec = &box.hdr, result_ptr = &box.result}
}

// thread_4v starts a blocking task with four arguments and no result.
@(require_results)
thread_4v :: proc(f: proc($A, $B, $C, $D), a0: A, a1: B, a2: C, a3: D) -> Task(None) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box4V(A, B, C, D)), align_of(Box4V(A, B, C, D)), alloc)
	if raw == nil {
		f(a0, a1, a2, a3)
		return Task(None){inline = true}
	}
	box := cast(^Box4V(A, B, C, D))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.a3 = a3
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box4V(A, B, C, D))rec
		b.f(b.a0, b.a1, b.a2, b.a3)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		free_inline_box(&box.hdr)
		return Task(None){inline = true}
	}
	return Task(None){rec = &box.hdr}
}

// thread_5 starts a blocking task with five arguments and a result.
@(require_results)
thread_5 :: proc(f: proc($A, $B, $C, $D, $E) -> $R, a0: A, a1: B, a2: C, a3: D, a4: E) -> Task(R) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box5(R, A, B, C, D, E)), align_of(Box5(R, A, B, C, D, E)), alloc)
	if raw == nil {
		return Task(R){inline = true, inline_result = f(a0, a1, a2, a3, a4)}
	}
	box := cast(^Box5(R, A, B, C, D, E))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.a3 = a3
	box.a4 = a4
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box5(R, A, B, C, D, E))rec
		b.result = b.f(b.a0, b.a1, b.a2, b.a3, b.a4)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		result := box.result
		free_inline_box(&box.hdr)
		return Task(R){inline = true, inline_result = result}
	}
	return Task(R){rec = &box.hdr, result_ptr = &box.result}
}

// thread_5v starts a blocking task with five arguments and no result.
@(require_results)
thread_5v :: proc(f: proc($A, $B, $C, $D, $E), a0: A, a1: B, a2: C, a3: D, a4: E) -> Task(None) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box5V(A, B, C, D, E)), align_of(Box5V(A, B, C, D, E)), alloc)
	if raw == nil {
		f(a0, a1, a2, a3, a4)
		return Task(None){inline = true}
	}
	box := cast(^Box5V(A, B, C, D, E))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.a3 = a3
	box.a4 = a4
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box5V(A, B, C, D, E))rec
		b.f(b.a0, b.a1, b.a2, b.a3, b.a4)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		free_inline_box(&box.hdr)
		return Task(None){inline = true}
	}
	return Task(None){rec = &box.hdr}
}

// thread_6 starts a blocking task with six arguments and a result.
@(require_results)
thread_6 :: proc(f: proc($A, $B, $C, $D, $E, $F) -> $R, a0: A, a1: B, a2: C, a3: D, a4: E, a5: F) -> Task(R) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box6(R, A, B, C, D, E, F)), align_of(Box6(R, A, B, C, D, E, F)), alloc)
	if raw == nil {
		return Task(R){inline = true, inline_result = f(a0, a1, a2, a3, a4, a5)}
	}
	box := cast(^Box6(R, A, B, C, D, E, F))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.a3 = a3
	box.a4 = a4
	box.a5 = a5
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box6(R, A, B, C, D, E, F))rec
		b.result = b.f(b.a0, b.a1, b.a2, b.a3, b.a4, b.a5)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		result := box.result
		free_inline_box(&box.hdr)
		return Task(R){inline = true, inline_result = result}
	}
	return Task(R){rec = &box.hdr, result_ptr = &box.result}
}

// thread_6v starts a blocking task with six arguments and no result.
@(require_results)
thread_6v :: proc(f: proc($A, $B, $C, $D, $E, $F), a0: A, a1: B, a2: C, a3: D, a4: E, a5: F) -> Task(None) {
	alloc := context.allocator
	raw := alloc_box(size_of(Box6V(A, B, C, D, E, F)), align_of(Box6V(A, B, C, D, E, F)), alloc)
	if raw == nil {
		f(a0, a1, a2, a3, a4, a5)
		return Task(None){inline = true}
	}
	box := cast(^Box6V(A, B, C, D, E, F))raw
	box.f = f
	box.a0 = a0
	box.a1 = a1
	box.a2 = a2
	box.a3 = a3
	box.a4 = a4
	box.a5 = a5
	box.hdr.run = proc(rec: rawptr) {
		b := cast(^Box6V(A, B, C, D, E, F))rec
		b.f(b.a0, b.a1, b.a2, b.a3, b.a4, b.a5)
	}
	init_header(&box.hdr, context)
	if !submit_thread(&box.hdr) {
		run_inline_box(&box.hdr)
		free_inline_box(&box.hdr)
		return Task(None){inline = true}
	}
	return Task(None){rec = &box.hdr}
}
