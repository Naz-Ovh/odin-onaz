package jsonrpc

import "base:runtime"
import "core:strings"

// Initial capacity fits ordinary JSON-RPC requests without a grow allocation.
REQUEST_BUILDER_INITIAL_CAPACITY :: 160

// First request_begin reservation fits eth_getBalance and eth_chainId on an
// empty plain builder without exceeding today's doubling capacity.
REQUEST_BEGIN_INITIAL_CAPACITY :: 115

// Request_Builder owns a strings.Builder and tracks any allocator failure so
// request writers can stay silent while callers still reject truncated requests.
Request_Builder :: struct {
	builder:  strings.Builder,
	backing:  runtime.Allocator,
	failed:   bool,
}

@(private)
request_builder_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	rb := (^Request_Builder)(allocator_data)
	is_alloc := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if is_alloc && rb.failed {
		return nil, .Out_Of_Memory
	}
	data, err := rb.backing.procedure(rb.backing.data, mode, size, alignment, old_memory, old_size, location)
	if is_alloc && err != nil {
		// Resize falls back to Alloc+Free inside runtime; only that retry uses
		// Mode_Not_Implemented as a signal, never the final allocation error.
		resize := mode == .Resize || mode == .Resize_Non_Zeroed
		if !resize || err != .Mode_Not_Implemented {
			rb.failed = true
		}
	}
	return data, err
}

// request_builder_init initializes an empty builder with optional initial capacity.
request_builder_init :: proc(
	rb: ^Request_Builder,
	allocator := context.allocator,
	initial_capacity := REQUEST_BUILDER_INITIAL_CAPACITY,
) {
	if rb == nil { return }
	rb^ = {}
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	rb.backing = alloc
	cap_args := initial_capacity
	if cap_args <= 0 { cap_args = REQUEST_BUILDER_INITIAL_CAPACITY }
	rb_alloc := runtime.Allocator{procedure = request_builder_alloc_proc, data = rb}
	b, err := strings.builder_make_len_cap(0, cap_args, rb_alloc)
	if err != nil {
		rb.failed = true
		rb.builder = {}
		rb.builder.buf.allocator = rb_alloc
		return
	}
	rb.builder = b
}

// request_builder_builder exposes the owned builder to request writer procs.
request_builder_builder :: proc(rb: ^Request_Builder) -> ^strings.Builder {
	return &rb.builder
}

// request_builder_failed reports whether an allocation has failed.
request_builder_failed :: proc(rb: ^Request_Builder) -> bool {
	return rb == nil || rb.failed
}

// request_builder_finish returns the owned request text or Allocation_Failed.
// On success ownership of the buffer moves to the caller and destroy is a no-op.
request_builder_finish :: proc(rb: ^Request_Builder) -> (string, Error) {
	if rb == nil || rb.failed {
		return "", Decode_Error.Allocation_Failed
	}
	if cap(rb.builder.buf) > len(rb.builder.buf) {
		_, serr := shrink(&rb.builder.buf)
		if serr != nil {
			rb.failed = true
			return "", Decode_Error.Allocation_Failed
		}
	}
	text := strings.to_string(rb.builder)
	rb.builder = {}
	return text, nil
}

// request_builder_destroy releases an un-finished builder buffer and zeroes rb.
request_builder_destroy :: proc(rb: ^Request_Builder) {
	if rb == nil { return }
	if rb.builder.buf.allocator.procedure != nil {
		strings.builder_destroy(&rb.builder)
	}
	rb^ = {}
}
