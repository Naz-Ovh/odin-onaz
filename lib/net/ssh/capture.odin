// Blocking capture buffers: lazy allocation, append failure propagation and owned transfer.
package ssh

import "core:mem"

// capture_take_buffer transfers the dynamic buffer's storage to the caller,
// shrinking capacity to length so delete(out, allocator) frees it exactly.
@(private, require_results)
capture_take_buffer :: proc(buf: ^[dynamic]u8, allocator: mem.Allocator) -> (out: []u8, ok: bool) {
	n := len(buf^)
	if n == 0 {
		delete(buf^)
		buf^ = {}
		return nil, true
	}
	if cap(buf^) == n {
		out = buf^[:]
		buf^ = {}
		return out, true
	}
	if did_shrink, serr := shrink(buf, n); serr == nil && did_shrink {
		out = buf^[:]
		buf^ = {}
		return out, true
	}
	// Allocator cannot resize in place: fall back to an exact-size copy.
	fresh, merr := make([]u8, n, allocator)
	if merr != nil || len(fresh) != n {
		if len(fresh) > 0 {
			delete(fresh, allocator)
		}
		delete(buf^)
		buf^ = {}
		return nil, false
	}
	copy(fresh, buf^[:])
	delete(buf^)
	buf^ = {}
	return fresh, true
}

// capture_append lazily initializes a capture buffer and appends one chunk,
// reporting allocation failure instead of silently truncating.
@(private, require_results)
capture_append :: proc(
	buf: ^[dynamic]u8,
	data: []u8,
	initial_cap: int,
	allocator: mem.Allocator,
) -> Error {
	if len(data) == 0 {
		return .None
	}
	if len(buf^) == 0 && cap(buf^) == 0 {
		started, merr := make([dynamic]u8, 0, initial_cap, allocator)
		if merr != nil {
			return .Out_Of_Memory
		}
		buf^ = started
	}
	appended, aerr := append(buf, ..data)
	if aerr != nil || appended != len(data) {
		return .Out_Of_Memory
	}
	return .None
}

@(private, require_results)
conn_capture_run :: proc(
	conn: ^Conn,
	handle: Channel_Handle,
	allocator: mem.Allocator,
) -> (res: Run_Result, err: Error) {
	stdout, stdout_err := make([dynamic]u8, 0, 4096, allocator)
	if stdout_err != nil {
		return Run_Result{}, .Out_Of_Memory
	}
	stderr: [dynamic]u8
	buf: [4096]u8 = {}
	eof := false
	for {
		rr, rerr := conn_read_channel(conn, handle, buf[:])
		if rerr != .None {
			delete(stdout)
			delete(stderr)
			return Run_Result{}, rerr
		}
		if rr.len > 0 {
			target := &stdout
			initial_cap := 4096
			if rr.stderr {
				target = &stderr
				initial_cap = 1024
			}
			if aerr := capture_append(target, buf[:rr.len], initial_cap, allocator); aerr != .None {
				delete(stdout)
				delete(stderr)
				return Run_Result{}, aerr
			}
		}
		if rr.has_exit_status {
			res.exit_status = rr.exit_status
			res.has_exit_status = true
		}
		if rr.eof {
			eof = true
		}
		if rr.closed {
			break
		}
		if eof && res.has_exit_status {
			break
		}
	}
	out_stdout, ok_stdout := capture_take_buffer(&stdout, allocator)
	if !ok_stdout {
		delete(stderr)
		return Run_Result{}, .Out_Of_Memory
	}
	out_stderr, ok_stderr := capture_take_buffer(&stderr, allocator)
	if !ok_stderr {
		if len(out_stdout) > 0 {
			delete(out_stdout, allocator)
		}
		return Run_Result{}, .Out_Of_Memory
	}
	res.stdout = out_stdout
	res.stderr = out_stderr
	return res, .None
}
