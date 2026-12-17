package server

import "core:crypto/sha2"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

@(private)
sf_http_byte :: proc (index: i64) -> u8 {
	return u8((u64(index) * 73 + 19) % 251)
}

@(private)
sf_http_make_file :: proc (t: ^testing.T, size: i64) -> (path: string, ok: bool) {
	f, ferr := os.create_temp_file("", "onaz-http-send-*.txt")
	if !testing.expectf(t, ferr == nil && f != nil, "create temp file: %v", ferr) {
		return "", false
	}
	if f == nil {
		return "", false
	}
	path = strings.clone(os.name(f))
	chunk: [64 * 1024]u8 = ---
	base: i64 = 0
	good := true
	for base < size {
		take := min(i64(len(chunk)), size - base)
		for i in 0 ..< int(take) {
			chunk[i] = sf_http_byte(base + i64(i))
		}
		written := 0
		for written < int(take) {
			n, werr := os.write(f, chunk[written:int(take)])
			if werr != nil || n <= 0 {
				good = false
				break
			}
			written += n
		}
		if !good {
			break
		}
		base += take
	}
	_ = os.close(f)
	if !testing.expect(t, good, "write temp file failed") {
		delete(path)
		return "", false
	}
	return path, true
}

@(private)
sf_http_pattern_digest :: proc (size: i64) -> [32]u8 {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	chunk: [64 * 1024]u8 = ---
	base: i64 = 0
	for base < size {
		take := min(i64(len(chunk)), size - base)
		for i in 0 ..< int(take) {
			chunk[i] = sf_http_byte(base + i64(i))
		}
		sha2.update(&ctx, chunk[:int(take)])
		base += take
	}
	digest: [32]u8
	sha2.final(&ctx, digest[:])
	return digest
}

@(private)
File_Handler_State :: struct {
	path: string,
}

@(private)
sf_http_request :: proc (srv: ^Server, req: ^Request) {
	st := cast(^File_Handler_State)req.user_data
	if req.path == "/ping" {
		_ = response_send(req.resp, 200, transmute([]u8)string("pong"))
		return
	}
	_ = response_send_file(req.resp, st.path, req.headers)
}

@(private)
sf_http_send_header :: proc (c: ^Test_Client, name, value: string) -> bool {
	return client_send_str(c, "GET /file HTTP/1.1\r\nHost: x\r\n") &&
		client_send_str(c, name) && client_send_str(c, ": ") &&
		client_send_str(c, value) && client_send_str(c, "\r\n\r\n")
}

@(private)
sf_http_send_two_headers :: proc (c: ^Test_Client, n1, v1, n2, v2: string) -> bool {
	return client_send_str(c, "GET /file HTTP/1.1\r\nHost: x\r\n") &&
		client_send_str(c, n1) && client_send_str(c, ": ") && client_send_str(c, v1) &&
		client_send_str(c, "\r\n") &&
		client_send_str(c, n2) && client_send_str(c, ": ") && client_send_str(c, v2) &&
		client_send_str(c, "\r\n\r\n")
}

@(private)
sf_http_expect_ping :: proc (t: ^testing.T, c: ^Test_Client) {
	testing.expect(t, client_send_str(c, "GET /ping HTTP/1.1\r\nHost: x\r\n\r\n"))
	body: [16]u8
	status, n, ok := client_read_response(c, body[:])
	testing.expectf(t, ok && status == 200 && n == 4 && string(body[:n]) == "pong",
		"keepalive ping: ok=%v status=%d n=%d body=%q", ok, status, n, string(body[:n]))
}

@(test)
test_send_file_streaming_keepalive_head_etag :: proc (t: ^testing.T) {
	size := i64(8 * 1024 * 1024)
	path, ok := sf_http_make_file(t, size)
	if !ok {
		return
	}
	defer {
		_ = os.remove(path)
		delete(path)
	}
	state := File_Handler_State{path = path}
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{handler = Handler{
		user_data  = &state,
		on_request = sf_http_request,
	}})
	{
		return
	}
	defer stop_server(&ts)
	c, dialed := client_dial(t, ts.port)
	if !dialed {
		return
	}
	defer client_close(&c)

	testing.expect(t, client_send_str(&c, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n"))
	time.sleep(25 * time.Millisecond)
	head_buf: [2048]u8
	info, hlen, hok := client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 200 && info.content_length == int(size))
	ct, has_ct := head_header(head_buf[:hlen], "Content-Type")
	testing.expect(t, has_ct && ct == "text/plain; charset=utf-8")
	ar, has_ar := head_header(head_buf[:hlen], "Accept-Ranges")
	testing.expect(t, has_ar && ar == "bytes")
	raw_etag, has_etag := head_header(head_buf[:hlen], "ETag")
	etag_buf: [128]u8
	etag_n := copy(etag_buf[:], raw_etag)
	etag := string(etag_buf[:etag_n])
	testing.expect(t, has_etag && len(etag) > 4 && etag[:3] == `W/"`)

	body, merr := make([]u8, int(size), context.allocator)
	if !testing.expect(t, merr == nil, "body allocation") {
		return
	}
	defer delete(body)
	testing.expect(t, client_read_exact(&c, body))
	expected := sf_http_pattern_digest(size)
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, body)
	got: [32]u8
	sha2.final(&ctx, got[:])
	testing.expect(t, got == expected, "body SHA-256 mismatch")
	bytes_ok := true
	for b, i in body {
		if b != sf_http_byte(i64(i)) {
			bytes_ok = false
			break
		}
	}
	testing.expect(t, bytes_ok, "body byte mismatch")

	testing.expect(t, client_send_str(&c, "HEAD /file HTTP/1.1\r\nHost: x\r\n\r\n"))
	info, _, hok = client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 200 && info.content_length == int(size))
	sf_http_expect_ping(t, &c)

	testing.expect(t, client_send_str(&c, "GET /file HTTP/1.1\r\nHost: x\r\nIf-None-Match: "))
	testing.expect(t, client_send_str(&c, etag))
	testing.expect(t, client_send_str(&c, "\r\n\r\n"))
	info, _, hok = client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 304 && info.content_length <= 0)
	sf_http_expect_ping(t, &c)
}

@(test)
test_send_file_ranges_and_conditional :: proc (t: ^testing.T) {
	size := i64(65536)
	path, ok := sf_http_make_file(t, size)
	if !ok {
		return
	}
	defer {
		_ = os.remove(path)
		delete(path)
	}
	state := File_Handler_State{path = path}
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{handler = Handler{
		user_data  = &state,
		on_request = sf_http_request,
	}})
	{
		return
	}
	defer stop_server(&ts)
	c, dialed := client_dial(t, ts.port)
	if !dialed {
		return
	}
	defer client_close(&c)

	full := make([]u8, int(size))
	defer delete(full)
	head_buf: [2048]u8
	testing.expect(t, client_send_str(&c, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n"))
	status, n, rok := client_read_response(&c, full)
	testing.expect(t, rok && status == 200 && n == int(size))

	testing.expect(t, sf_http_send_header(&c, "Range", "bytes=10-19"))
	info: Head_Info
	hlen: int
	hok: bool
	info, hlen, hok = client_read_head_info(&c, head_buf[:])
	cr, _ := head_header(head_buf[:hlen], "Content-Range")
	testing.expect(t, hok && info.status == 206 && info.content_length == 10 &&
		cr == "bytes 10-19/65536")
	part: [64]u8
	testing.expect(t, client_read_exact(&c, part[:10]))
	match := true
	for i in 0 ..< 10 {
		if part[i] != sf_http_byte(i64(10 + i)) {
			match = false
		}
	}
	testing.expect(t, match)

	testing.expect(t, sf_http_send_header(&c, "Range", "bytes=100-"))
	info, hlen, hok = client_read_head_info(&c, head_buf[:])
	cr, _ = head_header(head_buf[:hlen], "Content-Range")
	testing.expect(t, hok && info.status == 206 && info.content_length == 65536 - 100 &&
		cr == "bytes 100-65535/65536")
	testing.expect(t, client_read_exact(&c, full[:info.content_length]))
	testing.expect(t, full[0] == sf_http_byte(100) && full[info.content_length - 1] == sf_http_byte(65535))

	testing.expect(t, sf_http_send_header(&c, "Range", "bytes=-16"))
	info, hlen, hok = client_read_head_info(&c, head_buf[:])
	cr, _ = head_header(head_buf[:hlen], "Content-Range")
	testing.expect(t, hok && info.status == 206 && info.content_length == 16 &&
		cr == "bytes 65520-65535/65536")
	testing.expect(t, client_read_exact(&c, part[:16]))

	testing.expect(t, sf_http_send_header(&c, "Range", "bytes=65530-999999"))
	info, hlen, hok = client_read_head_info(&c, head_buf[:])
	cr, _ = head_header(head_buf[:hlen], "Content-Range")
	testing.expect(t, hok && info.status == 206 && info.content_length == 6 &&
		cr == "bytes 65530-65535/65536")
	testing.expect(t, client_read_exact(&c, part[:6]))

	testing.expect(t, sf_http_send_header(&c, "Range", "bytes=65536-"))
	info, hlen, hok = client_read_head_info(&c, head_buf[:])
	cr, _ = head_header(head_buf[:hlen], "Content-Range")
	testing.expect(t, hok && info.status == 416 && info.content_length == 0 &&
		cr == "bytes */65536")
	sf_http_expect_ping(t, &c)

	testing.expect(t, sf_http_send_header(&c, "Range", "bytes=9-2"))
	info, _, hok = client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 416)
}

@(test)
test_send_file_if_range :: proc (t: ^testing.T) {
	size := i64(4096)
	path, ok := sf_http_make_file(t, size)
	if !ok {
		return
	}
	defer {
		_ = os.remove(path)
		delete(path)
	}
	state := File_Handler_State{path = path}
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{handler = Handler{
		user_data  = &state,
		on_request = sf_http_request,
	}})
	{
		return
	}
	defer stop_server(&ts)
	c, dialed := client_dial(t, ts.port)
	if !dialed {
		return
	}
	defer client_close(&c)
	full := make([]u8, int(size))
	defer delete(full)
	head_buf: [2048]u8
	testing.expect(t, client_send_str(&c, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n"))
	_, hlen, hok := client_read_head_info(&c, head_buf[:])
	raw_etag, has_etag := head_header(head_buf[:hlen], "ETag")
	testing.expect(t, hok && has_etag && len(raw_etag) > 0)
	etag_buf: [128]u8
	etag_n := copy(etag_buf[:], raw_etag)
	etag := string(etag_buf[:etag_n])
	testing.expect(t, client_read_exact(&c, full))

	testing.expect(t, sf_http_send_two_headers(&c, "Range", "bytes=0-3", "If-Range", etag))
	info: Head_Info
	info, hlen, hok = client_read_head_info(&c, head_buf[:])
	cr, _ := head_header(head_buf[:hlen], "Content-Range")
	testing.expect(t, hok && info.status == 206 && info.content_length == 4 &&
		cr == "bytes 0-3/4096")
	part: [4]u8
	testing.expect(t, client_read_exact(&c, part[:]))

	testing.expect(t, sf_http_send_two_headers(&c, "Range", "bytes=0-3", "If-Range", `W/"stale"`))
	status, n, rok := client_read_response(&c, full)
	testing.expect(t, rok && status == 200 && n == int(size))
	sf_http_expect_ping(t, &c)

	// 304 Not Modified from the fresh ETag on a reused connection.
	testing.expect(t, client_send_str(&c, "GET /file HTTP/1.1\r\nHost: x\r\nIf-None-Match: "))
	testing.expect(t, client_send_str(&c, etag))
	testing.expect(t, client_send_str(&c, "\r\n\r\n"))
	info, _, hok = client_read_head_info(&c, head_buf[:])
	testing.expect(t, hok && info.status == 304 && info.content_length <= 0)
	sf_http_expect_ping(t, &c)
}

@(test)
test_resolve_safe_path_and_mime :: proc (t: ^testing.T) {
	valid := []struct{ root, url, want: string }{
		{"/srv/www", "/a/b.txt", "/srv/www/a/b.txt"},
		{"/srv/www/", "/a/b.txt", "/srv/www/a/b.txt"},
		{"/srv/www", "/hello%20world.txt", "/srv/www/hello world.txt"},
		{"/srv/www", "/a%2fb", "/srv/www/a/b"},
		{"/", "/a.txt", "/a.txt"},
		{"/srv/www", "/./a//b", "/srv/www/a/b"},
	}
	for tc in valid {
		p, ok := resolve_safe_path(tc.root, tc.url)
		testing.expectf(t, ok && p == tc.want, "resolve %q %q -> %q ok=%v", tc.root, tc.url, p, ok)
		if ok {
			delete(p)
		}
	}
	bad := []string{
		"../etc/passwd",
		"/../etc/passwd",
		"/%2e%2e/etc/passwd",
		"/%2E%2E%2Fetc/passwd",
		"/a/..",
		"/a/%2e%2e/%2e%2e/b",
		"/a/%00b",
		"/a\\b",
		"/a%5cb",
		"/%zz",
		"/a/%2",
		"/",
		"",
	}
	for url in bad {
		p, ok := resolve_safe_path("/srv/www", url)
		testing.expectf(t, !ok, "traversal accepted: %q -> %q", url, p)
		if ok {
			delete(p)
		}
	}
	testing.expect_value(t, mime_type_for_path("index.html"), "text/html; charset=utf-8")
	testing.expect_value(t, mime_type_for_path("dir/logo.PNG"), "image/png")
	testing.expect_value(t, mime_type_for_path("data.json"), "application/json")
	testing.expect_value(t, mime_type_for_path("archive.tar.gz"), "application/gzip")
	testing.expect_value(t, mime_type_for_path("blob.unknown"), "application/octet-stream")
	testing.expect_value(t, mime_type_for_path("README"), "application/octet-stream")
}

when ODIN_OS == .Linux {
	@(private)
	sf_http_fd_count :: proc () -> int {
		infos, err := os.read_all_directory_by_path("/proc/self/fd", context.allocator)
		if err != nil {
			return -1
		}
		defer os.file_info_slice_delete(infos, context.allocator)
		return len(infos)
	}
} else {
	@(private)
	sf_http_fd_count :: proc () -> int {
		return -1
	}
}

@(private)
Abort_File_State :: struct {
	path:    string,
	started: int,
	aborted: int,
}

@(private)
sf_abort_request :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Abort_File_State)req.user_data
	_ = response_send_file(req.resp, st.path, req.headers)
	sync.atomic_store(&st.started, 1)
}

@(private)
sf_abort_on_aborted :: proc (srv: ^Server, req: ^Request) {
	st := cast(^Abort_File_State)req.user_data
	sync.atomic_store(&st.aborted, 1)
}

@(test)
test_send_file_client_abort_and_no_leaks :: proc (t: ^testing.T) {
	size := i64(32 * 1024 * 1024)
	path, ok := sf_http_make_file(t, size)
	if !ok {
		return
	}
	defer {
		_ = os.remove(path)
		delete(path)
	}
	baseline_fds := sf_http_fd_count()
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	state := Abort_File_State{path = path}
	ts: Test_Server
	if !start_server(t, &ts, Server_Options{handler = Handler{
		user_data  = &state,
		on_request = sf_abort_request,
		on_aborted = sf_abort_on_aborted,
	}}, allocator)
	{
		return
	}
	c, dialed := client_dial(t, ts.port)
	if !dialed {
		stop_server(&ts)
		return
	}
	testing.expect(t, client_send_str(&c, "GET /file HTTP/1.1\r\nHost: x\r\n\r\n"))
	start := time.tick_now()
	for sync.atomic_load(&state.started) == 0 {
		if time.tick_diff(start, time.tick_now()) > 5 * time.Second {
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&state.started), 1)
	client_close(&c)
	start = time.tick_now()
	for sync.atomic_load(&state.aborted) == 0 {
		if time.tick_diff(start, time.tick_now()) > 5 * time.Second {
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&state.aborted), 1)
	stop_server(&ts)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.total_allocation_count, track.total_free_count)
	after_fds := sf_http_fd_count()
	if baseline_fds >= 0 && after_fds >= 0 {
		testing.expect_value(t, after_fds, baseline_fds)
	}
}
