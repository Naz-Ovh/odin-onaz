package http

import "base:runtime"
import "core:io"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "onaz:net/dial"

UPLOAD_OK_RESPONSE :: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"

Upload_Server :: struct {
	listen:            net.TCP_Socket,
	allocator:         runtime.Allocator,
	response:          string,
	failed:            bool,
	short_read:        bool,
	received:          u64,
	checksum:          u64,
	header_text:       string,
	chunked_wire:      bool,
	saw_content_length: bool,
}

Upload_Server_Summary :: struct {
	header_text:       string,
	received:          u64,
	checksum:          u64,
	short_read:        bool,
	chunked_wire:      bool,
	saw_content_length: bool,
}

Upload_Conn :: struct {
	client: net.TCP_Socket,
	buf:    [8192]u8,
	pos:    int,
	end:    int,
}

upload_conn_read_byte :: proc(c: ^Upload_Conn) -> (b: byte, ok: bool) {
	if c.pos >= c.end {
		n, err := net.recv_tcp(c.client, c.buf[:])
		if err != nil || n <= 0 {
			return 0, false
		}
		c.pos = 0
		c.end = n
	}
	b = c.buf[c.pos]
	c.pos += 1
	return b, true
}

upload_read_and_sum :: proc(c: ^Upload_Conn, count: u64) -> (read: u64, sum: u64, ok: bool) {
	remaining := count
	for remaining > 0 {
		if c.pos >= c.end {
			n, err := net.recv_tcp(c.client, c.buf[:])
			if err != nil || n <= 0 {
				return read, sum, false
			}
			c.pos = 0
			c.end = n
		}
		take := int(min(u64(c.end - c.pos), remaining))
		for i in 0 ..< take {
			sum += u64(c.buf[c.pos + i])
		}
		c.pos += take
		read += u64(take)
		remaining -= u64(take)
	}
	return read, sum, true
}

upload_read_line :: proc(c: ^Upload_Conn, out: []u8) -> (line: string, ok: bool) {
	n := 0
	for {
		b, bok := upload_conn_read_byte(c)
		if !bok {
			return "", false
		}
		if b == '\n' {
			break
		}
		if n >= len(out) {
			return "", false
		}
		out[n] = b
		n += 1
	}
	if n > 0 && out[n - 1] == '\r' {
		n -= 1
	}
	return string(out[:n]), true
}

upload_header_value :: proc(head, name: string) -> (value: string, found: bool) {
	start := 0
	for start <= len(head) {
		rel := strings.index(head[start:], "\r\n")
		end := len(head)
		if rel >= 0 {
			end = start + rel
		}
		line := head[start:end]
		if colon := strings.index_byte(line, ':'); colon > 0 && eq_ignore_case(line[:colon], name) {
			return trim_ows(line[colon + 1:]), true
		}
		if rel < 0 {
			break
		}
		start = end + 2
	}
	return "", false
}

upload_consume_trailers :: proc(c: ^Upload_Conn) -> bool {
	line_buf: [128]u8
	for {
		line, ok := upload_read_line(c, line_buf[:])
		if !ok {
			return false
		}
		if len(line) == 0 {
			return true
		}
	}
}

upload_read_chunked_body :: proc(c: ^Upload_Conn, srv: ^Upload_Server) -> bool {
	total: u64
	sum: u64
	line_buf: [128]u8
	for {
		line, lok := upload_read_line(c, line_buf[:])
		if !lok {
			srv.short_read = true
			srv.received = total
			srv.checksum = sum
			return false
		}
		size_str := line
		if semi := strings.index_byte(size_str, ';'); semi >= 0 {
			size_str = size_str[:semi]
		}
		size, sok := parse_u64_hex(trim_ows(size_str))
		if !sok {
			srv.failed = true
			return false
		}
		if size == 0 {
			if !upload_consume_trailers(c) {
				srv.short_read = true
				srv.received = total
				srv.checksum = sum
				return false
			}
			break
		}
		read, chunk_sum, rok := upload_read_and_sum(c, size)
		total += read
		sum += chunk_sum
		if !rok {
			srv.short_read = true
			srv.received = total
			srv.checksum = sum
			return false
		}
		b1, ok1 := upload_conn_read_byte(c)
		b2, ok2 := upload_conn_read_byte(c)
		if !ok1 || !ok2 || b1 != '\r' || b2 != '\n' {
			srv.failed = true
			return false
		}
	}
	srv.received = total
	srv.checksum = sum
	return true
}

upload_server_thread :: proc(data: rawptr) {
	srv := (^Upload_Server)(data)
	client, _, aerr := net.accept_tcp(srv.listen)
	if aerr != nil {
		srv.failed = true
		return
	}
	defer net.close(client)
	c := Upload_Conn{client = client}
	head_buf: [4096]u8
	have := 0
	head_end := -1
	for {
		b, ok := upload_conn_read_byte(&c)
		if !ok || have >= len(head_buf) {
			srv.failed = true
			return
		}
		head_buf[have] = b
		have += 1
		if have >= 4 && string(head_buf[have - 4:have]) == "\r\n\r\n" {
			head_end = have - 4
			break
		}
	}
	head := string(head_buf[:head_end])
	cloned, cerr := strings.clone(head, srv.allocator)
	if cerr != nil {
		srv.failed = true
		return
	}
	srv.header_text = cloned
	if cl_value, has_cl := upload_header_value(head, "Content-Length"); has_cl {
		srv.saw_content_length = true
		length, ok := parse_u64_decimal(cl_value)
		if !ok {
			srv.failed = true
			return
		}
		read, sum, rok := upload_read_and_sum(&c, length)
		srv.received = read
		srv.checksum = sum
		if !rok {
			srv.short_read = true
			return
		}
	} else if te, has_te := upload_header_value(head, "Transfer-Encoding"); has_te && value_has_token(te, "chunked") {
		srv.chunked_wire = true
		if !upload_read_chunked_body(&c, srv) {
			return
		}
	} else {
		srv.failed = true
		return
	}
	if !write_server_response(client, srv.response) {
		srv.failed = true
	}
}

start_upload_server :: proc(t: ^testing.T, response: string) -> (server: ^Upload_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Upload_Server, allocator)
	server.allocator = allocator
	server.response = response
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "upload listen failed") {
		testing.fail_now(t, "upload listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "upload bound_endpoint failed") {
		testing.fail_now(t, "upload bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), upload_server_thread)
	base_url = url_for_port(ep.port, allocator)
	return server, base_url, th
}

stop_upload_server :: proc(t: ^testing.T, server: ^Upload_Server, th: ^thread.Thread) -> Upload_Server_Summary {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "upload server failed")
	summary := Upload_Server_Summary{
		header_text       = server.header_text,
		received          = server.received,
		checksum          = server.checksum,
		short_read        = server.short_read,
		chunked_wire      = server.chunked_wire,
		saw_content_length = server.saw_content_length,
	}
	server.header_text = ""
	free(server, server.allocator)
	return summary
}

Pattern_Upload_Reader :: struct {
	total:    u64,
	produced: u64,
	step:     u64,
}

pattern_upload_reader_proc :: proc(
	stream_data: rawptr,
	mode: io.Stream_Mode,
	p: []byte,
	offset: i64,
	whence: io.Seek_From,
) -> (n: i64, err: io.Error) {
	_ = offset
	_ = whence
	if mode != .Read {
		return 0, io.Error.Unsupported
	}
	r := (^Pattern_Upload_Reader)(stream_data)
	if r.produced >= r.total {
		return 0, .EOF
	}
	if len(p) == 0 {
		return 0, nil
	}
	want := min(u64(len(p)), r.total - r.produced)
	if r.step > 0 && r.step < want {
		want = r.step
	}
	count := int(want)
	for i in 0 ..< count {
		p[i] = u8((r.produced + u64(i)) % PATTERN_MOD)
	}
	r.produced += u64(count)
	return i64(count), nil
}

pattern_upload_reader :: proc(r: ^Pattern_Upload_Reader) -> io.Reader {
	return io.Reader{procedure = pattern_upload_reader_proc, data = r}
}

Progress_State :: struct {
	calls:      int,
	last_sent:  u64,
	total_seen: i64,
}

track_upload_progress :: proc(user_data: rawptr, bytes_sent: u64, total_bytes: i64) {
	st := cast(^Progress_State)user_data
	st.calls += 1
	st.last_sent = bytes_sent
	st.total_seen = total_bytes
}

Cancel_After_State :: struct {
	token: ^dial.Cancel_Token,
	calls: int,
}

cancel_after_progress :: proc(user_data: rawptr, bytes_sent: u64, total_bytes: i64) {
	_ = bytes_sent
	_ = total_bytes
	st := (^Cancel_After_State)(user_data)
	st.calls += 1
	if st.calls == 1 {
		dial.cancel_token_cancel(st.token)
	}
}

@(test)
test_stream_upload_content_length_constant_memory :: proc(t: ^testing.T) {
	allocator := context.allocator
	total := u64(8 * 1024 * 1024)
	server, base_url, th := start_upload_server(t, UPLOAD_OK_RESPONSE)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/upload-cl")
	defer runtime.delete(url, allocator)
	reader_state := Pattern_Upload_Reader{total = total}
	progress: Progress_State

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	res, err := request_stream(
		.PUT,
		url,
		pattern_upload_reader(&reader_state),
		i64(total),
		Stream_Options{
			content_type = "application/octet-stream",
			progress = track_upload_progress,
			progress_data = &progress,
		},
		tracked,
	)
	testing.expect(t, err == nil, "stream content-length upload failed")
	if err == nil {
		testing.expect_value(t, int(res.status), 200)
		result_destroy(&res)
	}
	peak := track.peak_memory_allocated
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect(t, peak < 128 * 1024, "streaming upload peak heap must stay tiny")
	summary := stop_upload_server(t, server, th)
	defer runtime.delete(summary.header_text, allocator)
	testing.expect(t, !summary.short_read, "server saw an early EOF")
	testing.expect(t, summary.saw_content_length, "Content-Length header missing")
	testing.expect_value(t, summary.received, total)
	testing.expect_value(t, summary.checksum, pattern_sum(total))
	testing.expect(t, progress.calls >= 1, "progress was not called")
	testing.expect_value(t, progress.last_sent, total)
	testing.expect_value(t, progress.total_seen, i64(total))
}

@(test)
test_stream_upload_chunked_unknown_length :: proc(t: ^testing.T) {
	allocator := context.allocator
	total := u64(250_000)
	server, base_url, th := start_upload_server(t, UPLOAD_OK_RESPONSE)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/upload-chunked")
	defer runtime.delete(url, allocator)
	reader_state := Pattern_Upload_Reader{total = total, step = 7_000}
	progress: Progress_State
	res, err := request_stream(
		.POST,
		url,
		pattern_upload_reader(&reader_state),
		-1,
		Stream_Options{
			content_type = "application/octet-stream",
			progress = track_upload_progress,
			progress_data = &progress,
		},
		allocator,
	)
	testing.expect(t, err == nil, "stream chunked upload failed")
	if err == nil {
		testing.expect_value(t, int(res.status), 200)
		result_destroy(&res)
	}
	summary := stop_upload_server(t, server, th)
	defer runtime.delete(summary.header_text, allocator)
	testing.expect(t, !summary.short_read, "server saw an early EOF")
	testing.expect(t, summary.chunked_wire, "chunked wire framing missing")
	testing.expect(t, !summary.saw_content_length, "chunked upload must not send Content-Length")
	testing.expect(t, strings.contains(summary.header_text, "Transfer-Encoding: chunked"), "chunked header missing")
	testing.expect_value(t, summary.received, total)
	testing.expect_value(t, summary.checksum, pattern_sum(total))
	testing.expect(t, progress.calls >= 2, "progress was not called per chunk")
	testing.expect_value(t, progress.last_sent, total)
	testing.expect_value(t, progress.total_seen, i64(-1))
}

check_file_upload_method :: proc(t: ^testing.T, method: Method, file_path: string, total: u64, allocator: runtime.Allocator) {
	server, base_url, th := start_upload_server(t, UPLOAD_OK_RESPONSE)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/upload-file")
	defer runtime.delete(url, allocator)
	progress: Progress_State
	opts := Stream_Options{
		content_type = "application/octet-stream",
		progress      = track_upload_progress,
		progress_data = &progress,
	}
	res: Result
	err: Error
	if method == .PUT {
		res, err = put_file(url, file_path, opts, allocator)
	} else {
		res, err = post_file(url, file_path, opts, allocator)
	}
	testing.expect(t, err == nil, "file upload failed")
	if err == nil {
		testing.expect_value(t, int(res.status), 200)
		result_destroy(&res)
	}
	summary := stop_upload_server(t, server, th)
	defer runtime.delete(summary.header_text, allocator)
	testing.expect(t, !summary.short_read, "server saw an early EOF")
	testing.expect(t, summary.saw_content_length, "file upload must send Content-Length")
	testing.expect(t, strings.contains(summary.header_text, method_string(method)), "method missing on wire")
	testing.expect(t, strings.contains(summary.header_text, "Content-Type: application/octet-stream"), "content-type missing on wire")
	testing.expect_value(t, summary.received, total)
	testing.expect_value(t, summary.checksum, pattern_sum(total))
	testing.expect_value(t, progress.last_sent, total)
}

@(test)
test_stream_upload_put_file_and_post_file :: proc(t: ^testing.T) {
	allocator := context.allocator
	tmp_base, terr := os.temp_dir(allocator)
	if !testing.expect(t, terr == nil, "temp dir lookup failed") {
		return
	}
	defer runtime.delete(tmp_base, allocator)
	work, werr := os.make_directory_temp(tmp_base, "onaz-http-upload-*", allocator)
	if !testing.expect(t, werr == nil, "temp dir create failed") {
		return
	}
	defer {
		_ = os.remove_all(work)
		runtime.delete(work, allocator)
	}
	file_path, cerr := strings.concatenate([]string{work, "/payload.bin"}, allocator)
	if !testing.expect(t, cerr == nil, "temp path concat failed") {
		return
	}
	defer runtime.delete(file_path, allocator)
	total := u64(200_000)
	payload := make([]u8, int(total), allocator)
	defer runtime.delete(payload, allocator)
	for i in 0 ..< len(payload) {
		payload[i] = u8(u64(i) % PATTERN_MOD)
	}
	if !testing.expect(t, os.write_entire_file(file_path, payload) == nil, "temp file write failed") {
		return
	}
	check_file_upload_method(t, .PUT, file_path, total, allocator)
	check_file_upload_method(t, .POST, file_path, total, allocator)
}

@(test)
test_stream_upload_early_eof_mismatch :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_upload_server(t, UPLOAD_OK_RESPONSE)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/upload-short")
	defer runtime.delete(url, allocator)
	reader_state := Pattern_Upload_Reader{total = 100}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	res, err := request_stream(.PUT, url, pattern_upload_reader(&reader_state), 1000, {}, tracked)
	testing.expect_value(t, err, Error(Http_Error.Unexpected_Eof))
	testing.expect(t, res.status == 0 && res.body.conn == nil, "error result must be zero")
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	summary := stop_upload_server(t, server, th)
	defer runtime.delete(summary.header_text, allocator)
	testing.expect(t, summary.short_read, "server should observe the truncated upload")
	testing.expect_value(t, summary.received, u64(100))
}

@(test)
test_stream_upload_cancel_between_chunks :: proc(t: ^testing.T) {
	allocator := context.allocator
	total := i64(UPLOAD_BUFFER_SIZE + 128 * 1024)
	server, base_url, th := start_upload_server(t, UPLOAD_OK_RESPONSE)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/upload-cancel")
	defer runtime.delete(url, allocator)
	reader_state := Pattern_Upload_Reader{total = u64(total)}
	token: dial.Cancel_Token
	cancel_state := Cancel_After_State{token = &token}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	res, err := request_stream(
		.PUT,
		url,
		pattern_upload_reader(&reader_state),
		total,
		Stream_Options{
			options       = Options{cancel = &token},
			progress      = cancel_after_progress,
			progress_data = &cancel_state,
		},
		tracked,
	)
	testing.expect_value(t, err, Error(Http_Error.Cancelled))
	testing.expect(t, res.status == 0 && res.body.conn == nil, "cancelled result must be zero")
	testing.expect_value(t, cancel_state.calls, 1)
	testing.expect(t, dial.cancel_token_is_cancelled(&token), "cancel token must be triggered")
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	summary := stop_upload_server(t, server, th)
	defer runtime.delete(summary.header_text, allocator)
	testing.expect(t, summary.short_read, "cancelled upload must abort before completion")
	testing.expect(t, summary.received > 0 && summary.received < u64(total), "cancelled upload sent wrong byte count")
}
