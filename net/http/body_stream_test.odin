package http

import "base:runtime"
import "core:io"
import "core:mem"
import "core:strings"
import "core:testing"

CL_TEST_BYTES :: u64(180_000)
UNTIL_CLOSE_TEST_BYTES :: int(150_000)
READ_NO_BUF_BYTES :: u64(40_000)

@(test)
test_body_next_content_length_explicit :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pattern_server(t, CL_TEST_BYTES, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/body-next-cl")
	defer runtime.delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	if !testing.expect(t, rerr == nil, "body_next content-length request failed") {
		result_destroy(&res)
		stop_pattern_server(t, server, th)
		return
	}
	total, checksum := sum_result_body_chunks(&res)
	testing.expect(t, res.body.err == nil, "body_next content-length err must be nil")
	testing.expect_value(t, total, CL_TEST_BYTES)
	testing.expect_value(t, checksum, pattern_sum(CL_TEST_BYTES))
	result_destroy(&res)
	stop_pattern_server(t, server, th)
}

@(test)
test_body_next_chunked_mixed_chunk_sizes :: proc(t: ^testing.T) {
	allocator := context.allocator
	sizes := []int{70_000, 12_345, 65_537, 1, 131_000, 64 * 1024}
	max_chunk := 0
	total_body := 0
	for size in sizes {
		if size > max_chunk {
			max_chunk = size
		}
		total_body += size
	}
	chunk_buf := make([]u8, max_chunk, allocator)
	defer runtime.delete(chunk_buf, allocator)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
	sent := 0
	for size in sizes {
		for i in 0 ..< size {
			chunk_buf[i] = u8((u64(sent) + u64(i)) % PATTERN_MOD)
		}
		line: [32]u8
		strings.write_string(&b, pattern_server_hex_line(u64(size), &line))
		strings.write_bytes(&b, chunk_buf[:size])
		strings.write_string(&b, "\r\n")
		sent += size
	}
	strings.write_string(&b, "0\r\n\r\n")
	server, base_url, th := start_test_server(t, []string{strings.to_string(b)})
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/body-next-chunked")
	defer runtime.delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	if !testing.expect(t, rerr == nil, "body_next chunked request failed") {
		result_destroy(&res)
		stop_test_server(t, server, th)
		return
	}
	total, checksum := sum_result_body_chunks(&res)
	testing.expect(t, res.body.err == nil, "body_next chunked err must be nil")
	testing.expect_value(t, total, u64(total_body))
	testing.expect_value(t, checksum, pattern_sum(u64(total_body)))
	result_destroy(&res)
	stop_test_server(t, server, th)
}

@(test)
test_body_next_until_close :: proc(t: ^testing.T) {
	allocator := context.allocator
	body := make([]u8, UNTIL_CLOSE_TEST_BYTES, allocator)
	defer runtime.delete(body, allocator)
	for i in 0 ..< UNTIL_CLOSE_TEST_BYTES {
		body[i] = u8(u64(i) % PATTERN_MOD)
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n")
	strings.write_bytes(&b, body)
	server, base_url, th := start_test_server(t, []string{strings.to_string(b)})
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/body-next-until-close")
	defer runtime.delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	if !testing.expect(t, rerr == nil, "body_next until-close request failed") {
		result_destroy(&res)
		stop_test_server(t, server, th)
		return
	}
	total, checksum := sum_result_body_chunks(&res)
	testing.expect(t, res.body.err == nil, "body_next until-close err must be nil")
	testing.expect_value(t, total, u64(UNTIL_CLOSE_TEST_BYTES))
	testing.expect_value(t, checksum, pattern_sum(u64(UNTIL_CLOSE_TEST_BYTES)))
	result_destroy(&res)
	stop_test_server(t, server, th)
}

@(test)
test_body_read_skips_stream_buffer_and_reaches_eof :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pattern_server(t, READ_NO_BUF_BYTES, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/body-read-no-buffer")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	tracked := mem.tracking_allocator(&track)
	res, rerr := request(.GET, url, nil, {}, tracked)
	if testing.expect(t, rerr == nil, "tracked body_read request failed") {
		before := track.total_allocation_count
		buf: [2048]u8
		total: u64
		last_err: Error = nil
		for {
			count, read_err := body_read(&res, buf[:])
			total += u64(count)
			if read_err == nil {
				continue
			}
			last_err = read_err
			break
		}
		testing.expect_value(t, total, READ_NO_BUF_BYTES)
		testing.expect_value(t, last_err, Error(Http_Error.Eof))
		testing.expect_value(t, track.total_allocation_count - before, i64(0))
		result_destroy(&res)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	runtime.delete(url, allocator)
	stop_pattern_server(t, server, th)
}

@(test)
test_body_destroy_unstreamed_allocates_no_body_buffer :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello"
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/unstreamed-destroy")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	tracked := mem.tracking_allocator(&track)
	res, rerr := request(.GET, url, nil, {}, tracked)
	if testing.expect(t, rerr == nil, "unstreamed tracked request failed") {
		before_destroy := track.total_allocation_count
		result_destroy(&res)
		testing.expect_value(t, track.total_allocation_count, before_destroy)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	runtime.delete(url, allocator)
	stop_test_server(t, server, th)
}

@(test)
test_body_destroy_frees_stream_buffer :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello"
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/partial-destroy")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	tracked := mem.tracking_allocator(&track)
	res, rerr := request(.GET, url, nil, {}, tracked)
	if testing.expect(t, rerr == nil, "partial destroy request failed") {
		before := track.total_allocation_count
		chunk, ok := body_next(&res)
		testing.expect(t, ok, "first body_next must yield a chunk")
		testing.expect(t, len(chunk) > 0 && len(chunk) <= 5, "first chunk length out of range")
		testing.expect_value(t, track.total_allocation_count - before, i64(1))
		result_destroy(&res)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	runtime.delete(url, allocator)
	stop_test_server(t, server, th)
}

failing_writer_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	_ = stream_data
	_ = p
	_ = offset
	_ = whence
	if mode != .Write {
		return 0, io.Error.Unsupported
	}
	return 0, io.Error.Short_Write
}

@(test)
test_body_copy_writer_error_maps_to_package_error :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello"
	server, base_url, th := start_test_server(t, []string{response})
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/copy-fail")
	defer runtime.delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	testing.expect(t, rerr == nil, "copy failure request failed")
	if rerr == nil {
		writer := io.Writer{procedure = failing_writer_proc}
		written, cerr := body_copy(&res, writer)
		testing.expect_value(t, written, i64(0))
		testing.expect_value(t, cerr, Error(Http_Error.Write_Failed))
		testing.expect(t, res.body.err == nil, "writer failure is not a body read error")
		result_destroy(&res)
	}
	stop_test_server(t, server, th)
}

@(test)
test_body_read_all_skips_stream_buffer :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pattern_server(t, 60_000, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/body-read-all-no-buffer")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	tracked := mem.tracking_allocator(&track)
	res, rerr := request(.GET, url, nil, {}, tracked)
	if testing.expect(t, rerr == nil, "tracked body_read_all request failed") {
		before := track.total_allocation_count
		data, berr := body_read_all(&res)
		testing.expect(t, berr == nil, "tracked body_read_all failed")
		if berr == nil {
			testing.expect_value(t, u64(len(data)), u64(60_000))
			testing.expect_value(t, track.total_allocation_count - before, i64(1))
			runtime.delete(data, tracked)
		}
		result_destroy(&res)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	runtime.delete(url, allocator)
	stop_pattern_server(t, server, th)
}
