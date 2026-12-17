package main

import "core:fmt"
import "core:os"
import "core:time"
import nloop "onaz:net/loop"
import "onaz:net/sftp"
import "onaz:net/ssh"

@(private)
bench_flush :: proc(st: ^Bench_State, written: int) -> bool {
	if written < 0 {
		return false
	}
	if ferr := sftp.async_client_flush(&st.ac, written); ferr != .None {
		st.verify_errors += 1
		return false
	}
	return true
}

@(private)
bench_open :: proc(st: ^Bench_State, path: string, flags: sftp.Open_Flags, tag: u64) -> bool {
	before := st.handle_count
	written, _, werr := sftp.write_open(&st.ac.client, st.ac.send_buf, path, flags, sftp.Attrs{}, tag)
	if werr != .None || !bench_flush(st, written) {
		st.verify_errors += 1
		return false
	}
	if !bench_pump(st, Pump_Wait{st = st, kind = .Handles, want = before + 1}, "open") {
		return false
	}
	return st.handle_lens[tag] > 0
}

@(private)
bench_close_handle :: proc(st: ^Bench_State, handle: []byte, tag: u64) -> bool {
	before := st.status_ok
	written, _, werr := sftp.write_close(&st.ac.client, st.ac.send_buf, handle, tag)
	if werr != .None || !bench_flush(st, written) {
		st.verify_errors += 1
		return false
	}
	return bench_pump(st, Pump_Wait{st = st, kind = .Status, want = before + 1}, "close")
}

@(private)
bench_large_upload :: proc(st: ^Bench_State, source: []byte) -> bool {
	st.verify_mode = .None
	if !bench_open(st, "/bench_large.bin", {.Write, .Creat, .Trunc}, 0) {
		return false
	}
	handle := st.handles[0][:st.handle_lens[0]]
	base_status := st.status_ok
	chunks := len(source) / BENCH_BLOCK
	sent := 0
	completed := 0
	for completed < chunks {
		for sent < chunks && sent - completed < BENCH_DEPTH {
			off := sent * BENCH_BLOCK
			written, _, werr := sftp.write_write(&st.ac.client, st.ac.send_buf, handle, u64(off), source[off:off + BENCH_BLOCK], u64(off))
			if werr != .None || !bench_flush(st, written) {
				st.verify_errors += 1
				return false
			}
			sent += 1
		}
		if !bench_pump(st, Pump_Wait{st = st, kind = .Status, want = base_status + completed + 1}, "large write") {
			return false
		}
		completed = st.status_ok - base_status
	}
	if !bench_close_handle(st, handle, 0) {
		return false
	}
	return st.status_ok - base_status == chunks + 1
}

@(private)
bench_large_download :: proc(st: ^Bench_State, source: []byte) -> bool {
	st.verify_mode = .Large_Offset
	st.expected = source
	if !bench_open(st, "/bench_large.bin", {.Read}, 0) {
		return false
	}
	handle := st.handles[0][:st.handle_lens[0]]
	base_data := st.data_count
	base_bytes := st.data_bytes
	chunks := len(source) / BENCH_BLOCK
	sent := 0
	completed := 0
	for completed < chunks {
		for sent < chunks && sent - completed < BENCH_DEPTH {
			off := sent * BENCH_BLOCK
			written, _, werr := sftp.write_read(&st.ac.client, st.ac.send_buf, handle, u64(off), u32(BENCH_BLOCK), u64(off))
			if werr != .None || !bench_flush(st, written) {
				st.verify_errors += 1
				return false
			}
			sent += 1
		}
		if !bench_pump(st, Pump_Wait{st = st, kind = .Data, want = base_data + completed + 1}, "large read") {
			return false
		}
		completed = st.data_count - base_data
	}
	if !bench_close_handle(st, handle, 0) {
		return false
	}
	st.verify_mode = .None
	return st.data_count - base_data == chunks && st.data_bytes - base_bytes == len(source)
}

@(private)
bench_small_transfer :: proc(st: ^Bench_State, chunk: []byte, download: bool) -> bool {
	if download {
		st.verify_mode = .Small_Chunk
		st.verify_chunk = chunk
	} else {
		st.verify_mode = .None
	}
	path_buf: [64]byte
	batches := (SMALL_COUNT + BENCH_DEPTH - 1) / BENCH_DEPTH
	for b in 0 ..< batches {
		start := b * BENCH_DEPTH
		n := min(BENCH_DEPTH, SMALL_COUNT - start)
		base_handles := st.handle_count
		for j in 0 ..< n {
			path := fmt.bprintf(path_buf[:], "/small_%04d.bin", start + j)
			flags: sftp.Open_Flags
			if download {
				flags = {.Read}
			} else {
				flags = {.Write, .Creat, .Trunc}
			}
			written, _, werr := sftp.write_open(&st.ac.client, st.ac.send_buf, path, flags, sftp.Attrs{}, u64(j))
			if werr != .None || !bench_flush(st, written) {
				st.verify_errors += 1
				return false
			}
		}
		if !bench_pump(st, Pump_Wait{st = st, kind = .Handles, want = base_handles + n}, "small open") {
			return false
		}
		if download {
			base_data := st.data_count
			for j in 0 ..< n {
				handle := st.handles[j][:st.handle_lens[j]]
				written, _, werr := sftp.write_read(&st.ac.client, st.ac.send_buf, handle, 0, SMALL_SIZE, u64(j))
				if werr != .None || !bench_flush(st, written) {
					st.verify_errors += 1
					return false
				}
			}
			if !bench_pump(st, Pump_Wait{st = st, kind = .Data, want = base_data + n}, "small read") {
				return false
			}
		} else {
			base_status := st.status_ok
			for j in 0 ..< n {
				handle := st.handles[j][:st.handle_lens[j]]
				written, _, werr := sftp.write_write(&st.ac.client, st.ac.send_buf, handle, 0, chunk, u64(j))
				if werr != .None || !bench_flush(st, written) {
					st.verify_errors += 1
					return false
				}
			}
			if !bench_pump(st, Pump_Wait{st = st, kind = .Status, want = base_status + n}, "small write") {
				return false
			}
		}
		before_close := st.status_ok
		for j in 0 ..< n {
			handle := st.handles[j][:st.handle_lens[j]]
			written, _, werr := sftp.write_close(&st.ac.client, st.ac.send_buf, handle, u64(j))
			if werr != .None || !bench_flush(st, written) {
				st.verify_errors += 1
				return false
			}
		}
		if !bench_pump(st, Pump_Wait{st = st, kind = .Status, want = before_close + n}, "small close") {
			return false
		}
	}
	st.verify_mode = .None
	return true
}

@(private)
bench_raw_encode :: proc(payload: []byte) -> bool {
	buf, aerr := make([]byte, sftp.MAX_PACKET_SIZE + 16, context.allocator)
	if aerr != nil || len(buf) == 0 {
		return false
	}
	defer delete(buf, context.allocator)
	for _ in 0 ..< 16 {
		n, err := sftp.server_write_data(buf, 1, payload)
		if err != .None || n <= 0 {
			return false
		}
	}
	for _ in 0 ..< RAW_ITERS {
		n, err := sftp.server_write_data(buf, 1, payload)
		if err != .None || n <= 0 {
			return false
		}
	}
	return true
}

@(private)
bench_raw_decode :: proc(payload: []byte) -> bool {
	handle := [8]byte{1, 2, 3, 4, 5, 6, 7, 8}
	req_buf, aerr := make([]byte, sftp.MAX_PACKET_SIZE, context.allocator)
	if aerr != nil || len(req_buf) == 0 {
		return false
	}
	defer delete(req_buf, context.allocator)
	w := sftp.writer_init(req_buf)
	if !sftp.writer_begin_packet(&w, .Write) ||
	   !sftp.writer_write_u32(&w, 1) ||
	   !sftp.writer_write_bytes(&w, handle[:]) ||
	   !sftp.writer_write_u64(&w, 0) ||
	   !sftp.writer_write_bytes(&w, payload) ||
	   !sftp.writer_end_packet(&w) {
		return false
	}
	req := req_buf[:w.pos]
	srv: sftp.Server
	if serr := sftp.server_init(&srv); serr != .None {
		return false
	}
	scratch: [2048]byte
	init_buf: [16]byte
	wi := sftp.writer_init(init_buf[:])
	if !sftp.writer_begin_packet(&wi, .Init) || !sftp.writer_write_u32(&wi, sftp.PROTOCOL_VERSION) || !sftp.writer_end_packet(&wi) {
		return false
	}
	_, _, _, _, ierr := sftp.server_feed(&srv, init_buf[:wi.pos], scratch[:])
	if ierr != .None {
		return false
	}
	for _ in 0 ..< 16 {
		consumed, _, _, has_req, err := sftp.server_feed(&srv, req, scratch[:])
		if err != .None || consumed != len(req) || !has_req {
			return false
		}
	}
	for _ in 0 ..< RAW_ITERS {
		consumed, _, _, has_req, err := sftp.server_feed(&srv, req, scratch[:])
		if err != .None || consumed != len(req) || !has_req {
			return false
		}
	}
	return true
}

@(private)
bench_workload_bytes :: proc(op: Workload) -> int {
	switch op {
	case .Large_Upload, .Large_Download:
		return LARGE_BYTES
	case .Small_Upload, .Small_Download:
		return SMALL_COUNT * SMALL_SIZE
	case .Raw_Encode, .Raw_Decode:
		return RAW_BYTES * RAW_ITERS
	}
	return 0
}

@(private)
bench_workload_label :: proc(op: Workload) -> string {
	switch op {
	case .Large_Upload:
		return "Large upload 8 MiB (64 deep)"
	case .Large_Download:
		return "Large download 8 MiB (64 deep)"
	case .Small_Upload:
		return "Small upload 500x4 KiB (64 deep)"
	case .Small_Download:
		return "Small download 500x4 KiB (64 deep)"
	case .Raw_Encode:
		return "Raw encode Data 32 KiB"
	case .Raw_Decode:
		return "Raw decode Write 32 KiB"
	}
	return ""
}

@(private)
bench_run_workload :: proc(st: ^Bench_State, op: Workload, source, chunk: []byte) -> bool {
	switch op {
	case .Large_Upload:
		return bench_large_upload(st, source)
	case .Large_Download:
		return bench_large_download(st, source)
	case .Small_Upload:
		return bench_small_transfer(st, chunk, false)
	case .Small_Download:
		return bench_small_transfer(st, chunk, true)
	case .Raw_Encode:
		return bench_raw_encode(source[:RAW_BYTES])
	case .Raw_Decode:
		return bench_raw_decode(source[:RAW_BYTES])
	}
	return false
}

@(private)
current_peak_rss_kb :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil || len(data) == 0 {
			return 0
		}
		defer delete(data, context.allocator)
		needle := "VmHWM:"
		idx := -1
		if len(data) >= len(needle) {
			for i in 0 ..< len(data) - len(needle) + 1 {
				match := true
				for j in 0 ..< len(needle) {
					if data[i + j] != needle[j] {
						match = false
						break
					}
				}
				if match {
					idx = i
					break
				}
			}
		}
		if idx < 0 {
			return 0
		}
		k := idx + len(needle)
		for k < len(data) && (data[k] == ' ' || data[k] == '\t') {
			k += 1
		}
		v := 0
		for k < len(data) && data[k] >= '0' && data[k] <= '9' {
			v = v * 10 + int(data[k] - '0')
			k += 1
		}
		return v
	} else {
		return 0
	}
}

@(private)
reset_peak_rss :: proc() {
	when ODIN_OS == .Linux {
		_ = os.write_entire_file("/proc/self/clear_refs", []byte{'5', '\n'})
	}
}

@(private)
measure_row :: proc(st: ^Bench_State, op: Workload, source, chunk: []byte) -> bool {
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	ok := bench_run_workload(st, op, source, chunk)
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	cpu_ms := (self_cpu_seconds() - cpu0) * 1000.0
	peak := current_peak_rss_kb()
	if !ok || wall <= 0 {
		fmt.eprintln("benchmark failed:", bench_workload_label(op))
		return false
	}
	bytes := bench_workload_bytes(op)
	mbs := f64(bytes) / wall / 1.0e6
	fmt.printf(
		"%-32s %10d %10.2f %10.2f %10.2f %10d\n",
		bench_workload_label(op),
		bytes,
		wall * 1000.0,
		mbs,
		cpu_ms,
		peak,
	)
	return true
}

main :: proc() {
	root, derr := os.make_directory_temp("", "onaz-bench-sftp-*", context.allocator)
	if derr != nil {
		fmt.eprintln("make_directory_temp failed:", derr)
		return
	}
	defer {
		_ = os.remove_all(root)
		delete(root, context.allocator)
	}
	host, herr := ssh.parse_openssh_private_key(transmute([]u8)string(BENCH_PEM_ED), nil, context.allocator)
	if herr != ssh.Error.None {
		fmt.eprintln("parse key failed:", herr)
		return
	}
	defer ssh.private_key_destroy(&host)
	source, serr := make([]byte, LARGE_BYTES, context.allocator)
	if serr != nil || len(source) != LARGE_BYTES {
		fmt.eprintln("source allocation failed")
		return
	}
	defer delete(source, context.allocator)
	chunk, cerr := make([]byte, SMALL_SIZE, context.allocator)
	if cerr != nil || len(chunk) != SMALL_SIZE {
		fmt.eprintln("chunk allocation failed")
		return
	}
	defer delete(chunk, context.allocator)
	for i in 0 ..< LARGE_BYTES / BENCH_BLOCK {
		bench_fill(source[i * BENCH_BLOCK:(i + 1) * BENCH_BLOCK], u8(i))
	}
	bench_fill(chunk, 7)
	loop: nloop.Loop
	st: Bench_State
	st.loop = &loop
	defer bench_teardown(&st)
	if !bench_setup(&st, &host, root) {
		return
	}
	fmt.println("onaz:net/sftp 64-deep pipelined loopback, SSH net/loop, 32 KiB block, 2 MiB channel window")
	fmt.printf("%-32s %10s %10s %10s %10s %10s\n", "workload", "bytes", "wall ms", "MB/s", "CPU ms", "VmHWM KiB")
	ops := [?]Workload{.Large_Upload, .Large_Download, .Small_Upload, .Small_Download, .Raw_Encode, .Raw_Decode}
	for op in ops {
		if !measure_row(&st, op, source, chunk) {
			return
		}
	}
}
