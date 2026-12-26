package dial

import "base:runtime"
import "core:mem"
import "core:net"
import "core:testing"
import "core:time"

// out_of_memory_proc is an allocator that refuses every request.
out_of_memory_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc: runtime.Source_Code_Location,
) -> ([]byte, mem.Allocator_Error) {
	return nil, .Out_Of_Memory
}

// Lookup_Case is a host name and the outcome its lookup must have.
Lookup_Case :: struct {
	host: string,
	err:  Dial_Error,
}

LOOKUP_CASES := [?]Lookup_Case{
	{"localhost", .None},
	{"127.0.0.1", .None},
	{"::1", .None},
	{"nonexistent.invalid", .Resolve_Failed},
}

@(test)
test_resolve_leaves_no_memory_behind :: proc(t: ^testing.T) {
	temp, heap: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp, context.allocator)
	defer mem.tracking_allocator_destroy(&temp)
	mem.tracking_allocator_init(&heap, context.allocator)
	defer mem.tracking_allocator_destroy(&heap)
	context.temp_allocator = mem.tracking_allocator(&temp)
	context.allocator = mem.tracking_allocator(&heap)

	for c in LOOKUP_CASES {
		endpoints, err := resolve_endpoints(c.host, 80)
		testing.expect_value(t, err, c.err)
		testing.expect_value(t, len(heap.allocation_map), 1 if c.err == .None else 0)
		delete(endpoints)
		testing.expect_value(t, len(heap.allocation_map), 0)
		testing.expect_value(t, temp.total_allocation_count, 0)
	}
}

@(test)
test_dial_host_leaves_no_memory_behind :: proc(t: ^testing.T) {
	listen, port := listening_loopback(t)
	defer net.close(listen)
	temp, heap: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp, context.allocator)
	defer mem.tracking_allocator_destroy(&temp)
	mem.tracking_allocator_init(&heap, context.allocator)
	defer mem.tracking_allocator_destroy(&heap)
	context.temp_allocator = mem.tracking_allocator(&temp)
	context.allocator = mem.tracking_allocator(&heap)

	for c in LOOKUP_CASES {
		// Nothing listens on ::1; only the memory matters there.
		sock, err := dial_host(c.host, port, Dial_Options{overall_timeout = 5 * time.Second})
		if err == .None {
			net.close(sock)
		}
		testing.expect_value(t, len(heap.allocation_map), 0)
		testing.expect_value(t, temp.total_allocation_count, 0)
	}
}

@(test)
test_resolve_reports_out_of_memory :: proc(t: ^testing.T) {
	failing := [?]mem.Allocator{{procedure = out_of_memory_proc}, mem.nil_allocator()}
	for allocator in failing {
		for c in LOOKUP_CASES {
			endpoints, err := resolve_endpoints(c.host, 80, allocator)
			testing.expect_value(t, len(endpoints), 0)
			testing.expect_value(t, err, Dial_Error.Io if c.err == .None else c.err)
			_, derr := dial_host(c.host, 80, Dial_Options{}, allocator)
			testing.expect_value(t, derr, err)
		}
	}
}
