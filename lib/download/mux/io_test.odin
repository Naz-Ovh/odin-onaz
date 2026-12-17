package mux

import "core:os"
import "core:strings"
import "core:testing"

test_expect_bytes :: proc(t: ^testing.T, got: []byte, want: []byte, message: string) {
	if len(got) != len(want) {
		testing.expect(t, false, message)
		return
	}
	for i in 0 ..< len(got) {
		if got[i] != want[i] {
			testing.expect(t, false, message)
			return
		}
	}
	testing.expect(t, true, message)
}

test_contains_bytes :: proc(haystack: []byte, needle: []byte) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(haystack) < len(needle) {
		return false
	}
	for i in 0 ..= len(haystack) - len(needle) {
		matched := true
		for j in 0 ..< len(needle) {
			if haystack[i + j] != needle[j] {
				matched = false
				break
			}
		}
		if matched {
			return true
		}
	}
	return false
}

test_temp_dir :: proc(t: ^testing.T, prefix: string) -> (dir: string, ok: bool) {
	pattern, perr := strings.concatenate({prefix, "*"}, context.allocator)
	testing.expect(t, perr == nil, "temp pattern failed")
	if perr != nil {
		return "", false
	}
	defer if len(pattern) > 0 {
		delete(pattern, context.allocator)
	}
	path, derr := os.make_directory_temp("", pattern, context.allocator)
	testing.expect(t, derr == nil, "temp dir failed")
	if derr != nil {
		return "", false
	}
	return path, true
}

test_join_path :: proc(t: ^testing.T, dir: string, name: string) -> string {
	joined, err := strings.concatenate({dir, "/", name}, context.allocator)
	testing.expect(t, err == nil, "path join failed")
	return joined
}

test_write_file :: proc(t: ^testing.T, path: string, data: []byte) -> bool {
	file, cerr := os.create(path)
	testing.expect(t, cerr == nil, "create temp file failed")
	if cerr != nil {
		return false
	}
	written, werr := os.write(file, data)
	testing.expect(t, werr == nil && written == len(data), "write temp file failed")
	close_err := os.close(file)
	testing.expect(t, close_err == nil, "close temp file failed")
	return werr == nil && written == len(data) && close_err == nil
}

test_read_all :: proc(t: ^testing.T, reader: ^Concat_Reader) -> [dynamic]byte {
	got, aerr := make([dynamic]byte, 0, 64, context.allocator)
	testing.expect(t, aerr == nil, "read buffer failed")
	if aerr != nil {
		return {}
	}
	chunk: [4]byte
	for {
		n, rerr := concat_reader_read(reader, chunk[:])
		testing.expect(t, rerr == nil, "read failed")
		if rerr != nil || n == 0 {
			break
		}
		if serr := safe_append_slice(&got, chunk[:n]); serr != nil {
			testing.expect(t, false, "append read bytes failed")
			break
		}
	}
	return got
}

@(test)
test_concat_reader_reads_and_seeks_across_parts :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-io-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	part_lengths := [5]int{5, 0, 7, 1, 13}
	paths, perr := make([dynamic]string, 0, 5, context.allocator)
	testing.expect(t, perr == nil, "paths alloc failed")
	if perr != nil {
		return
	}
	defer delete(paths)
	defer {
		for path in paths {
			if len(path) > 0 {
				delete(path, context.allocator)
			}
		}
	}
	all, aerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, aerr == nil, "data alloc failed")
	if aerr != nil {
		return
	}
	defer delete(all)
	for part_len, i in part_lengths {
		data, derr := make([]byte, part_len, context.allocator)
		testing.expect(t, derr == nil, "part alloc failed")
		if derr != nil {
			return
		}
		for j in 0 ..< part_len {
			data[j] = byte(i * 31 + j)
		}
		name_buffer: [8]byte
		name_buffer[0] = 'p'
		name_buffer[1] = byte('0' + i)
		name := string(name_buffer[:2])
		path := test_join_path(t, dir, name)
		if len(path) == 0 {
			delete(data, context.allocator)
			return
		}
		testing.expect(t, test_write_file(t, path, data), "write part failed")
		delete(data, context.allocator)
		// Rebuild this part's bytes into all from the same formula.
		for j in 0 ..< part_len {
			if serr := safe_append(&all, byte(i * 31 + j)); serr != nil {
				testing.expect(t, false, "append failed")
			}
		}
		if aerr2 := safe_append(&paths, path); aerr2 != nil {
			testing.expect(t, false, "append path failed")
			delete(path, context.allocator)
			return
		}
	}
	input, ierr := input_concat(paths[:], context.allocator)
	testing.expect(t, ierr == nil, "input_concat failed")
	if ierr != nil {
		return
	}
	defer input_free(input, context.allocator)
	total, lerr := input_len(input)
	testing.expect(t, lerr == nil, "input_len failed")
	testing.expect_value(t, total, u64(len(all)))
	reader, rerr := concat_reader_open(input, context.allocator)
	testing.expect(t, rerr == nil, "reader open failed")
	if rerr != nil {
		return
	}
	defer concat_reader_close(&reader)
	got := test_read_all(t, &reader)
	defer delete(got)
	test_expect_bytes(t, got[:], all[:], "concat read mismatch")
	starts := [8]u64{0, 4, 5, 6, 12, 13, 20, 25}
	for start_value in starts {
		testing.expect(t, concat_reader_seek(&reader, start_value) == nil, "seek failed")
		rest := test_read_all(t, &reader)
		test_expect_bytes(t, rest[:], all[int(start_value):], "seek read mismatch")
		delete(rest)
	}
	testing.expect(t, concat_reader_seek(&reader, 0) == nil, "seek failed")
	pos: u64 = 0
	testing.expect(t, concat_reader_seek_to(&reader, &pos, 11) == nil, "seek_to failed")
	testing.expect_value(t, pos, u64(11))
	one: [3]byte
	testing.expect(t, concat_reader_read_exact(&reader, one[:]) == nil, "read exact failed")
	test_expect_bytes(t, one[:], all[11:14], "seek_to bytes mismatch")
}

@(test)
test_box_helpers_round_trip :: proc(t: ^testing.T) {
	out, aerr := make([dynamic]byte, 0, 32, context.allocator)
	testing.expect(t, aerr == nil, "out alloc failed")
	if aerr != nil {
		return
	}
	defer delete(out)
	mvhd_start, e1 := box_begin_full(&out, make_fourcc('m', 'v', 'h', 'd'), 1, 3)
	testing.expect(t, e1 == nil, "box begin full failed")
	testing.expect(t, put_u32_be(&out, 7) == nil, "put u32 failed")
	testing.expect(t, box_end(&out, mvhd_start) == nil, "box end failed")
	free_start, e2 := box_begin(&out, make_fourcc('f', 'r', 'e', 'e'))
	testing.expect(t, e2 == nil, "box begin failed")
	testing.expect(t, put_u16_be(&out, 9) == nil, "put u16 failed")
	testing.expect(t, box_end(&out, free_start) == nil, "box end failed")
	reader := buf_new(out[:])
	boxes, berr := buf_boxes(&reader, context.allocator)
	testing.expect(t, berr == nil, "boxes failed")
	if berr != nil {
		return
	}
	defer delete(boxes)
	testing.expect_value(t, len(boxes), 2)
	if len(boxes) != 2 {
		return
	}
	testing.expect(t, equal_fourcc(boxes[0].kind, "mvhd"), "mvhd kind mismatch")
	body_reader := buf_new(boxes[0].body)
	version, flags, ferr := buf_full(&body_reader)
	testing.expect(t, ferr == nil, "full failed")
	testing.expect_value(t, version, u8(1))
	testing.expect_value(t, flags, u32(3))
	value, verr := buf_u32(&body_reader)
	testing.expect(t, verr == nil, "u32 failed")
	testing.expect_value(t, value, u32(7))
	test_expect_bytes(t, boxes[1].body, []byte{0, 9}, "free body mismatch")
}

@(test)
test_io_malformed_inputs :: proc(t: ^testing.T) {
	truncated := buf_new([]byte{1, 2})
	_, terr := buf_take(&truncated, 3)
	testing.expect(t, terr == Mux_Error.Truncated, "expected truncated take")
	_, uerr := buf_u32(&truncated)
	testing.expect(t, uerr == Mux_Error.Truncated, "expected truncated u32")
	bad_size := buf_new([]byte{0, 0, 0, 4, 'f', 'r', 'e', 'e'})
	_, berr := buf_boxes(&bad_size, context.allocator)
	testing.expect(t, berr == Mux_Error.Bad_Box_Size, "expected bad box size")
	overrun_data := []byte{0, 0, 0, 100, 'f', 'r', 'e', 'e', 1, 2}
	overrun := buf_new(overrun_data)
	_, oerr := buf_boxes(&overrun, context.allocator)
	testing.expect(t, oerr == Mux_Error.Box_Overruns_Parent, "expected box overrun")
	wide_truncated := buf_new([]byte{0, 0, 0, 1, 'f', 'r', 'e', 'e', 0, 0})
	_, werr := buf_boxes(&wide_truncated, context.allocator)
	testing.expect(t, werr == Mux_Error.Truncated, "expected truncated wide box")
	empty_reader, rerr := concat_reader_open(Input{}, context.allocator)
	testing.expect(t, rerr == nil, "empty reader failed")
	current: u64 = 0
	seek_err := concat_reader_seek_to(&empty_reader, &current, max(u64))
	testing.expect(t, seek_err == Mux_Error.Seek_Outside_Input, "expected seek outside input")
	testing.expect_value(t, current, u64(0))
	concat_reader_close(&empty_reader)
	exact_buf: [4]byte
	empty_reader_free, _ := concat_reader_open(Input{}, context.allocator)
	testing.expect(t, concat_reader_read_exact(&empty_reader_free, exact_buf[:]) == Mux_Error.Truncated, "expected truncated read exact")
	concat_reader_close(&empty_reader_free)
}