package http

import "base:runtime"
import deflate "core:compress/deflate"
import "core:io"
import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

PATTERN_MOD :: u64(251)
PATTERN_CYCLE_SUM :: u64(31375) // 0 + 1 + ... + 250
LARGE_TEST_BYTES :: u64(64) * 1024 * 1024
READ_TEST_BYTES :: u64(200_000)
EXACT_TEST_BYTES :: u64(180_000)
CHUNKED_TEST_BYTES :: u64(100_000)

pattern_sum :: proc(n: u64) -> u64 {
	full := n / PATTERN_MOD
	rem := n % PATTERN_MOD
	return full * PATTERN_CYCLE_SUM + rem * (rem - 1) / 2
}

pattern_server_hex_line :: proc(size: u64, out: ^[32]u8) -> string {
	digits := "0123456789abcdef"
	rev: [16]u8
	n := 0
	v := size
	if v == 0 {
		rev[0] = '0'
		n = 1
	} else {
		for v > 0 {
			rev[n] = digits[v % 16]
			n += 1
			v /= 16
		}
	}
	at := 0
	for i := n - 1; i >= 0; i -= 1 {
		out[at] = rev[i]
		at += 1
	}
	out[at] = '\r'
	out[at + 1] = '\n'
	return string(out[:at + 2])
}

Pattern_Server :: struct {
	listen:    net.TCP_Socket,
	allocator: runtime.Allocator,
	total:     u64,
	chunked:   bool,
	failed:    bool,
}

pattern_server_thread :: proc(data: rawptr) {
	server := (^Pattern_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	req_buf: [4096]u8
	have := 0
	for {
		if have >= len(req_buf) {
			server.failed = true
			return
		}
		count, rerr := net.recv_tcp(client, req_buf[have:])
		if rerr != nil || count <= 0 {
			server.failed = true
			return
		}
		have += count
		if strings.index(string(req_buf[:have]), "\r\n\r\n") >= 0 {
			break
		}
	}
	head := strings.builder_make(server.allocator)
	defer strings.builder_destroy(&head)
	strings.write_string(&head, "HTTP/1.1 200 OK\r\nConnection: close\r\n")
	if server.chunked {
		strings.write_string(&head, "Transfer-Encoding: chunked\r\n\r\n")
	} else {
		strings.write_string(&head, "Content-Length: ")
		write_u64_to_builder(&head, server.total)
		strings.write_string(&head, "\r\n\r\n")
	}
	if !write_server_response(client, strings.to_string(head)) {
		server.failed = true
		return
	}
	buf: [65536]u8
	sent: u64 = 0
	for sent < server.total {
		take := int(min(u64(len(buf)), server.total - sent))
		for i in 0 ..< take {
			buf[i] = u8((sent + u64(i)) % PATTERN_MOD)
		}
		if server.chunked {
			line: [32]u8
			if !write_server_response(client, pattern_server_hex_line(u64(take), &line)) ||
			   !write_server_response(client, string(buf[:take])) ||
			   !write_server_response(client, "\r\n") {
				server.failed = true
				return
			}
		} else if !write_server_response(client, string(buf[:take])) {
			server.failed = true
			return
		}
		sent += u64(take)
	}
	if server.chunked {
		if !write_server_response(client, "0\r\n\r\n") {
			server.failed = true
		}
	}
}

start_pattern_server :: proc(t: ^testing.T, total: u64, chunked: bool) -> (server: ^Pattern_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Pattern_Server, allocator)
	server.allocator = allocator
	server.total = total
	server.chunked = chunked
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "pattern listen failed") {
		testing.fail_now(t, "pattern listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "pattern bound_endpoint failed") {
		testing.fail_now(t, "pattern bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), pattern_server_thread)
	base_url = url_for_port(ep.port, allocator)
	return server, base_url, th
}

stop_pattern_server :: proc(t: ^testing.T, server: ^Pattern_Server, th: ^thread.Thread) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "pattern server failed")
	free(server, server.allocator)
}

Counting_Writer :: struct {
	total:    u64,
	checksum: u64,
}

counting_writer_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	_ = offset
	_ = whence
	if mode != .Write {
		return 0, io.Error.Unsupported
	}
	writer := (^Counting_Writer)(stream_data)
	for b in p {
		writer.checksum += u64(b)
	}
	writer.total += u64(len(p))
	return i64(len(p)), nil
}

counting_writer :: proc(writer: ^Counting_Writer) -> io.Writer {
	return io.Writer{procedure = counting_writer_proc, data = writer}
}

sum_result_body_chunks :: proc(res: ^Result) -> (total: u64, checksum: u64) {
	for chunk in body_next(res) {
		total += u64(len(chunk))
		for b in chunk {
			checksum += u64(b)
		}
	}
	return total, checksum
}

sum_bytes_plain :: proc(data: []u8) -> u64 {
	total: u64
	for b in data {
		total += u64(b)
	}
	return total
}

@(test)
test_body_next_streams_large_body :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pattern_server(t, LARGE_TEST_BYTES, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/large")
	defer runtime.delete(url, allocator)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	res, rerr := request(.GET, url, nil, {}, tracked)
	if !testing.expect(t, rerr == nil, "large request failed") {
		result_destroy(&res)
		stop_pattern_server(t, server, th)
		return
	}
	before_allocations := track.total_allocation_count
	total, checksum := sum_result_body_chunks(&res)
	testing.expect(t, res.body.err == nil, "body err must be nil")
	testing.expect_value(t, total, LARGE_TEST_BYTES)
	testing.expect_value(t, checksum, pattern_sum(LARGE_TEST_BYTES))
	// One lazy BODY_BUFFER_SIZE allocation for the whole 64 MiB stream, never
	// per chunk.
	testing.expect_value(t, track.total_allocation_count - before_allocations, i64(1))
	result_destroy(&res)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	stop_pattern_server(t, server, th)
}

@(test)
test_body_read_loop_and_copy_and_reader :: proc(t: ^testing.T) {
	allocator := context.allocator
	// body_read loop.
	server1, base1, th1 := start_pattern_server(t, READ_TEST_BYTES, false)
	url1 := make_url(t, base1, "/read")
	res1, rerr1 := request(.GET, url1, nil, {}, allocator)
	testing.expect(t, rerr1 == nil, "body_read request failed")
	if rerr1 == nil {
		buf: [4096]u8
		total: u64
		checksum: u64
		last_err: Error = nil
		for {
			count, read_err := body_read(&res1, buf[:])
			total += u64(count)
			for i in 0 ..< count {
				checksum += u64(buf[i])
			}
			if read_err == nil {
				continue
			}
			last_err = read_err
			if error_is_eof(read_err) {
				break
			}
			testing.expect(t, false, "body_read failed")
			break
		}
		testing.expect(t, res1.body.err == nil, "body_read err must be nil")
		testing.expect_value(t, last_err, Error(Http_Error.Eof))
		testing.expect_value(t, total, READ_TEST_BYTES)
		testing.expect_value(t, checksum, pattern_sum(READ_TEST_BYTES))
	}
	result_destroy(&res1)
	runtime.delete(url1, allocator)
	runtime.delete(base1, allocator)
	stop_pattern_server(t, server1, th1)

	// body_copy to a byte-counting writer.
	server2, base2, th2 := start_pattern_server(t, READ_TEST_BYTES + 55, false)
	url2 := make_url(t, base2, "/copy")
	res2, rerr2 := request(.GET, url2, nil, {}, allocator)
	testing.expect(t, rerr2 == nil, "body_copy request failed")
	if rerr2 == nil {
		writer: Counting_Writer
		written, copy_err := body_copy(&res2, counting_writer(&writer))
		testing.expect(t, copy_err == nil, "body_copy failed")
		testing.expect_value(t, written, i64(READ_TEST_BYTES + 55))
		testing.expect_value(t, writer.total, READ_TEST_BYTES + 55)
		testing.expect_value(t, writer.checksum, pattern_sum(READ_TEST_BYTES + 55))
		testing.expect(t, res2.body.err == nil, "body_copy err must be nil")
	}
	result_destroy(&res2)
	runtime.delete(url2, allocator)
	runtime.delete(base2, allocator)
	stop_pattern_server(t, server2, th2)

	// body_reader consumed by io.copy.
	server3, base3, th3 := start_pattern_server(t, READ_TEST_BYTES + 17, false)
	url3 := make_url(t, base3, "/reader")
	res3, rerr3 := request(.GET, url3, nil, {}, allocator)
	testing.expect(t, rerr3 == nil, "body_reader request failed")
	if rerr3 == nil {
		reader := body_reader(&res3)
		writer: Counting_Writer
		written, copy_err := io.copy(counting_writer(&writer), reader)
		testing.expect(t, copy_err == nil, "io.copy from body_reader failed")
		testing.expect_value(t, written, i64(READ_TEST_BYTES + 17))
		testing.expect_value(t, writer.total, READ_TEST_BYTES + 17)
		testing.expect_value(t, writer.checksum, pattern_sum(READ_TEST_BYTES + 17))
		testing.expect(t, res3.body.err == nil, "body_reader err must be nil")
		eof_buf: [1]u8
		eof_n, eof_err := io.read(reader, eof_buf[:])
		testing.expect_value(t, eof_n, 0)
		testing.expect_value(t, eof_err, io.Error.EOF)
	}
	result_destroy(&res3)
	runtime.delete(url3, allocator)
	runtime.delete(base3, allocator)
	stop_pattern_server(t, server3, th3)
}

@(test)
test_body_read_all_exact_and_chunked :: proc(t: ^testing.T) {
	allocator := context.allocator
	server1, base1, th1 := start_pattern_server(t, EXACT_TEST_BYTES, false)
	url1 := make_url(t, base1, "/exact")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	tracked := mem.tracking_allocator(&track)
	res1, rerr1 := request(.GET, url1, nil, {}, tracked)
	if testing.expect(t, rerr1 == nil, "exact body_read_all request failed") {
		before_allocations := track.total_allocation_count
		data, berr := body_read_all(&res1)
		testing.expect(t, berr == nil, "exact body_read_all failed")
		if berr == nil {
			testing.expect_value(t, u64(len(data)), EXACT_TEST_BYTES)
			testing.expect_value(t, sum_bytes_plain(data), pattern_sum(EXACT_TEST_BYTES))
			testing.expect_value(t, track.total_allocation_count - before_allocations, i64(1))
			runtime.delete(data, tracked)
		}
		result_destroy(&res1)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	runtime.delete(url1, allocator)
	runtime.delete(base1, allocator)
	stop_pattern_server(t, server1, th1)

	server2, base2, th2 := start_pattern_server(t, CHUNKED_TEST_BYTES, true)
	url2 := make_url(t, base2, "/chunked")
	res2, rerr2 := request(.GET, url2, nil, {}, allocator)
	if testing.expect(t, rerr2 == nil, "chunked body_read_all request failed") {
		data, berr := body_read_all(&res2, allocator)
		testing.expect(t, berr == nil, "chunked body_read_all failed")
		if berr == nil {
			testing.expect_value(t, u64(len(data)), CHUNKED_TEST_BYTES)
			testing.expect_value(t, sum_bytes_plain(data), pattern_sum(CHUNKED_TEST_BYTES))
			runtime.delete(data, allocator)
		}
		result_destroy(&res2)
	}
	runtime.delete(url2, allocator)
	runtime.delete(base2, allocator)
	stop_pattern_server(t, server2, th2)
}

@(test)
test_body_truncated_content_length_and_chunked_error :: proc(t: ^testing.T) {
	allocator := context.allocator

	// Truncated Content-Length through the iterator: bytes arrive, then
	// the iterator stops and body.err carries the short-body error.
	server1, base1, th1 := start_test_server(t, []string{"HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\nhello"})
	url1 := make_url(t, base1, "/short")
	res1, rerr1 := request(.GET, url1, nil, {}, allocator)
	testing.expect(t, rerr1 == nil, "short body request failed")
	if rerr1 == nil {
		total, _ := sum_result_body_chunks(&res1)
		testing.expect_value(t, total, u64(5))
		testing.expect_value(t, res1.body.err, Error(Http_Error.Unexpected_Eof))
	}
	result_destroy(&res1)
	runtime.delete(url1, allocator)
	runtime.delete(base1, allocator)
	stop_test_server(t, server1, th1)

	// Truncated chunk data.
	server2, base2, th2 := start_test_server(t, []string{"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\nab"})
	url2 := make_url(t, base2, "/chunkdata")
	res2, rerr2 := request(.GET, url2, nil, {}, allocator)
	testing.expect(t, rerr2 == nil, "truncated chunk request failed")
	if rerr2 == nil {
		data, berr := body_read_all(&res2)
		testing.expect_value(t, berr, Error(Http_Error.Unexpected_Eof))
		testing.expect(t, data == nil, "truncated chunk must not return a body")
		testing.expect_value(t, res2.body.err, Error(Http_Error.Unexpected_Eof))
	}
	result_destroy(&res2)
	runtime.delete(url2, allocator)
	runtime.delete(base2, allocator)
	stop_test_server(t, server2, th2)

	// Missing final trailer terminator after the zero-size chunk.
	server3, base3, th3 := start_test_server(t, []string{"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nabcde\r\n0\r\n"})
	url3 := make_url(t, base3, "/chunktrailer")
	res3, rerr3 := request(.GET, url3, nil, {}, allocator)
	testing.expect(t, rerr3 == nil, "truncated trailer request failed")
	if rerr3 == nil {
		data, berr := body_read_all(&res3)
		testing.expect_value(t, berr, Error(Http_Error.Unexpected_Eof))
		testing.expect(t, data == nil, "truncated trailer must not return a body")
		testing.expect_value(t, res3.body.err, Error(Http_Error.Unexpected_Eof))
	}
	result_destroy(&res3)
	runtime.delete(url3, allocator)
	runtime.delete(base3, allocator)
	stop_test_server(t, server3, th3)
}

@(test)
test_body_gzip_streams_and_decodes :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(120_000, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_gzip(&compressed, plain) == nil, "gzip fixture compress failed")
	response := encoded_response(t, "gzip", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_pool_server(t, []string{response}, 1, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/gzip")
	defer runtime.delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	if !testing.expect(t, rerr == nil, "gzip request failed") {
		result_destroy(&res)
		stop_pool_server(t, server, th)
		return
	}
	total, checksum := sum_result_body_chunks(&res)
	testing.expect(t, res.body.err == nil, "gzip body err must be nil")
	testing.expect_value(t, total, u64(len(plain)))
	testing.expect_value(t, checksum, sum_bytes_plain(plain))
	result_destroy(&res)
	stop_pool_server(t, server, th)
}

@(test)
test_body_pool_reuse_after_full_read :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 1, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/full")
	defer runtime.delete(url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	opts := Options{pool = &pool}
	res, rerr := request(.GET, url, nil, opts, allocator)
	testing.expect(t, rerr == nil, "full-read request failed")
	if rerr == nil {
		data, berr := body_read_all(&res)
		testing.expect(t, berr == nil, "full-read body_read_all failed")
		testing.expect_value(t, string(data), "ok")
		runtime.delete(data, allocator)
		testing.expect_value(t, pool_idle_count(&pool), 1)
		result_destroy(&res)
		testing.expect_value(t, pool_idle_count(&pool), 1)
	}
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_body_pool_reuse_after_destroy_small_leftover :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{OK_RESPONSE, OK_RESPONSE}
	server, base_url, th := start_pool_server(t, responses, 2, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/small")
	defer runtime.delete(url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	opts := Options{pool = &pool}
	res1, rerr1 := request(.GET, url, nil, opts, allocator)
	testing.expect(t, rerr1 == nil, "small-leftover first request failed")
	result_destroy(&res1)
	testing.expect_value(t, pool_idle_count(&pool), 1)
	res2, rerr2 := request(.GET, url, nil, opts, allocator)
	testing.expect(t, rerr2 == nil, "small-leftover second request failed")
	if rerr2 == nil {
		data, berr := body_read_all(&res2)
		testing.expect(t, berr == nil, "small-leftover second body failed")
		testing.expect_value(t, string(data), "ok")
		runtime.delete(data, allocator)
		result_destroy(&res2)
	}
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 2)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_body_pool_closes_on_large_leftover_destroy :: proc(t: ^testing.T) {
	allocator := context.allocator
	large_len := BODY_DRAIN_MAX + 8 * 1024
	large_body := make([]u8, large_len, allocator)
	defer runtime.delete(large_body, allocator)
	for i in 0 ..< large_len {
		large_body[i] = 'x'
	}
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	strings.write_string(&builder, "HTTP/1.1 200 OK\r\nContent-Length: ")
	write_u64_to_builder(&builder, u64(large_len))
	strings.write_string(&builder, "\r\n\r\n")
	strings.write_bytes(&builder, large_body[:])
	large_response := strings.to_string(builder)
	responses := []string{large_response, OK_RESPONSE}
	server, base_url, th := start_pool_server(t, responses, 2, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/large-destroy")
	defer runtime.delete(url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	opts := Options{pool = &pool}
	res1, rerr1 := request(.GET, url, nil, opts, allocator)
	testing.expect(t, rerr1 == nil, "large-leftover first request failed")
	// Let the server finish pushing its large response into the socket
	// buffer before we close the connection without reading it.
	time.sleep(50 * time.Millisecond)
	result_destroy(&res1)
	testing.expect_value(t, pool_idle_count(&pool), 0)
	res2, rerr2 := request(.GET, url, nil, opts, allocator)
	testing.expect(t, rerr2 == nil, "large-leftover second request failed")
	if rerr2 == nil {
		data, berr := body_read_all(&res2)
		testing.expect(t, berr == nil, "large-leftover second body failed")
		testing.expect_value(t, string(data), "ok")
		runtime.delete(data, allocator)
		result_destroy(&res2)
	}
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}
