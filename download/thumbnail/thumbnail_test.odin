package thumbnail

// Loopback-only tests: a one-shot HTTP server on 127.0.0.1 serves a
// JPEG fixture generated in-test (core:image/jpeg encoder), so no
// binary fixtures and no live internet are needed.

import core_image "core:image"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import jpeg "core:image/jpeg"
import gfx_image "onaz:gfx/image"

thumb_test_dir :: proc(t: ^testing.T, suffix: string) -> string {
	td, terr := os.temp_directory(context.temp_allocator)
	testing.expect(t, terr == nil, "temp directory failed")
	dir, derr := strings.concatenate([]string{td, "/fdm-thumb-test-", suffix}, context.temp_allocator)
	testing.expect(t, derr == nil, "path concat failed")
	_ = os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil, "test dir failed")
	return dir
}

thumb_jpeg_fixture :: proc(t: ^testing.T, w, h: int) -> []u8 {
	samples := make([]u8, w * h * 3, context.temp_allocator)
	for y in 0 ..< h {
		for x in 0 ..< w {
			i := (y * w + x) * 3
			samples[i] = u8(x * 255 / max(1, w - 1))
			samples[i + 1] = u8(y * 255 / max(1, h - 1))
			samples[i + 2] = 128
		}
	}
	pixels := make([dynamic]u8, 0, context.temp_allocator)
	append(&pixels, ..samples)
	img := core_image.Image{width = w, height = h, channels = 3, depth = 8, pixels = pixels}
	out := make([dynamic]u8, 0, context.temp_allocator)
	err := jpeg.save_to_buffer(&out, &img, {}, 95, jpeg.Subsampling.S444, .Baseline, {}, context.temp_allocator)
	testing.expect(t, err == nil, "JPEG fixture encodes")
	return out[:]
}

Thumb_Server :: struct {
	listen: net.TCP_Socket,
	head:   string,
	body:   []u8,
	failed: bool,
}

thumb_server_thread :: proc(data: rawptr) {
	server := cast(^Thumb_Server)data
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	buf: [1024]byte
	for {
		n, rerr := net.recv_tcp(client, buf[:])
		if rerr != nil || n == 0 {
			server.failed = true
			return
		}
		// A GET request head fits one packet on loopback and has no body.
		break
	}
	write_all := proc(sock: net.TCP_Socket, data: []u8) -> bool {
		sent := 0
		for sent < len(data) {
			n, err := net.send_tcp(sock, data[sent:])
			if err != nil || n <= 0 {
				return false
			}
			sent += n
		}
		return true
	}
	if !write_all(client, transmute([]u8)server.head) {
		server.failed = true
		return
	}
	if len(server.body) > 0 && !write_all(client, server.body) {
		// A client rejecting an oversized response after the head may close
		// before the body is fully written; that is an expected abort path.
	}
}

thumb_server_start :: proc(t: ^testing.T, status: string, body: []u8) -> (server: ^Thumb_Server, url: string, th: ^thread.Thread) {
	server = new(Thumb_Server, context.allocator)
	server.body = body
	head, herr := strings.concatenate([]string{"HTTP/1.1 ", status, "\r\nContent-Length: ", format_len(len(body)), "\r\nConnection: close\r\n\r\n"}, context.temp_allocator)
	testing.expect(t, herr == nil, "head concat failed")
	server.head = head
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "listen failed")
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound_endpoint failed")
	th = thread.create_and_start_with_data(rawptr(server), thumb_server_thread)
	port_text, _ := format_u64_decimal(u64(ep.port), context.temp_allocator)
	url, _ = strings.concatenate([]string{"http://127.0.0.1:", port_text, "/thumb.jpg"}, context.allocator)
	return server, url, th
}

format_len :: proc(n: int) -> string {
	text, _ := format_u64_decimal(u64(n), context.temp_allocator)
	return text
}

thumb_server_stop :: proc(t: ^testing.T, server: ^Thumb_Server, th: ^thread.Thread) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "thumb server thread failed")
	free(server, context.allocator)
}

@(test)
test_derive_thumbnail_url :: proc(t: ^testing.T) {
	cases := [][2]string{
		{"https://www.youtube.com/watch?v=jNQXAC9IVRw", "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"},
		{"https://www.youtube.com/watch?time_continue=3&v=jNQXAC9IVRw", "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"},
		{"https://www.youtube.com/shorts/jNQXAC9IVRw", "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"},
		{"https://www.youtube.com/embed/jNQXAC9IVRw", "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"},
		{"https://www.youtube.com/live/jNQXAC9IVRw?si=x", "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"},
		{"https://youtu.be/jNQXAC9IVRw?t=42", "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"},
		{"https://music.youtube.com/watch?v=jNQXAC9IVRw", "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"},
		{"https://www.tiktok.com/@x/video/7710348513128828191", ""},
		{"https://vimeo.com/123456789", ""},
		{"https://www.youtube.com/watch?v=short", ""},
		{"https://www.youtube.com/watch?v=bad!!chars!!", ""},
		{"https://example.com/watch?v=jNQXAC9IVRw", ""},
		{"", ""},
	}
	for pair in cases {
		got, err := derive_thumbnail_url(pair[0], context.allocator)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, got, pair[1])
		if len(got) > 0 {
			defer delete(got, context.allocator)
		}
	}
	_, bad_err := youtube_thumbnail_url("nope", context.allocator)
	testing.expect_value(t, bad_err, Error.Bad_Url)
}

@(test)
test_encode_decode_roundtrip :: proc(t: ^testing.T) {
	pixels := make([]u32, 4, context.allocator)
	defer delete(pixels, context.allocator)
	pixels[0] = 0xffff0000
	pixels[1] = 0xff00ff00
	pixels[2] = 0x80000080
	pixels[3] = 0x00000000
	src := gfx_image.Canvas_Image{pixels = pixels, width = 2, height = 2}
	encoded, eerr := encode_image(src, context.allocator)
	testing.expect_value(t, eerr, Error.None)
	defer delete(encoded, context.allocator)
	testing.expect_value(t, len(encoded), HEADER_SIZE + 16)
	got, derr := decode_cached(encoded, context.allocator)
	testing.expect_value(t, derr, Error.None)
	defer gfx_image.image_free(&got, context.allocator)
	testing.expect_value(t, got.width, i32(2))
	for i in 0 ..< 4 {
		testing.expect_value(t, got.pixels[i], pixels[i])
	}
	_, trunc_err := decode_cached(encoded[:len(encoded) - 1], context.allocator)
	testing.expect_value(t, trunc_err, Error.Corrupt_Cache)
	bad := make([]u8, len(encoded), context.allocator)
	defer delete(bad, context.allocator)
	copy(bad, encoded)
	bad[0] = 'X'
	_, magic_err := decode_cached(bad, context.allocator)
	testing.expect_value(t, magic_err, Error.Corrupt_Cache)
	// Non-premultiplied pixel (red 255 > alpha 0) is corrupt.
	copy(bad, encoded)
	bad[HEADER_SIZE + 3] = 0
	_, premul_err := decode_cached(bad, context.allocator)
	testing.expect_value(t, premul_err, Error.Corrupt_Cache)
}

@(test)
test_fetch_store_reload_delete :: proc(t: ^testing.T) {
	dir := thumb_test_dir(t, "roundtrip")
	defer os.remove_all(dir)
	jpg := thumb_jpeg_fixture(t, 48, 36)
	server, url, th := thumb_server_start(t, "200 OK", jpg)
	defer delete(url, context.allocator)
	ferr := fetch_and_store(dir, 42, url, context.allocator)
	thumb_server_stop(t, server, th)
	testing.expect_value(t, ferr, Error.None)
	testing.expect(t, thumbnail_cached(dir, 42), "cache file stored")
	img, found, lerr := load_thumbnail(dir, 42, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	testing.expect(t, found, "reload after restart finds thumbnail")
	defer gfx_image.image_free(&img, context.allocator)
	testing.expect_value(t, img.width, i32(THUMB_WIDTH))
	testing.expect_value(t, img.height, i32(THUMB_HEIGHT))
	testing.expect_value(t, len(img.pixels), THUMB_WIDTH * THUMB_HEIGHT)
	testing.expect_value(t, img.pixels[0] >> 24, u32(255))
	// Fetch-once: a second fetch_and_store is a no-op (no server left).
	testing.expect_value(t, fetch_and_store(dir, 42, url, context.allocator), Error.None)
	// Delete on remove, then load reports none.
	testing.expect_value(t, delete_thumbnail(dir, 42, context.allocator), Error.None)
	testing.expect(t, !thumbnail_cached(dir, 42), "cache file deleted")
	gone, found2, lerr2 := load_thumbnail(dir, 42, context.allocator)
	testing.expect(t, !found2 && lerr2 == .None, "missing thumbnail is none, not an error")
	testing.expect_value(t, len(gone.pixels), 0)
	testing.expect_value(t, delete_thumbnail(dir, 42, context.allocator), Error.None)
}

@(test)
test_fetch_too_large_and_status :: proc(t: ^testing.T) {
	dir := thumb_test_dir(t, "toolarge")
	defer os.remove_all(dir)
	big := make([]u8, MAX_FETCH_BYTES + 1, context.temp_allocator)
	for i in 0 ..< len(big) {
		big[i] = 0x61
	}
	server, url, th := thumb_server_start(t, "200 OK", big)
	defer delete(url, context.allocator)
	ferr := fetch_and_store(dir, 7, url, context.allocator)
	thumb_server_stop(t, server, th)
	testing.expect_value(t, ferr, Error.Too_Large)
	testing.expect(t, !thumbnail_cached(dir, 7), "oversized body stores nothing")
	server2, url2, th2 := thumb_server_start(t, "404 Not Found", []u8{'n', 'o'})
	defer delete(url2, context.allocator)
	ferr2 := fetch_and_store(dir, 8, url2, context.allocator)
	thumb_server_stop(t, server2, th2)
	testing.expect_value(t, ferr2, Error.Http_Status)
	testing.expect(t, !thumbnail_cached(dir, 8), "404 stores nothing")
}

@(test)
test_corrupt_image_no_thumbnail :: proc(t: ^testing.T) {
	dir := thumb_test_dir(t, "corrupt")
	defer os.remove_all(dir)
	junk := transmute([]u8)string("this is not a jpeg at all, just text bytes....")
	server, url, th := thumb_server_start(t, "200 OK", junk)
	defer delete(url, context.allocator)
	ferr := fetch_and_store(dir, 9, url, context.allocator)
	thumb_server_stop(t, server, th)
	testing.expect(t, ferr != .None, "corrupt image must fail")
	testing.expect(t, !thumbnail_cached(dir, 9), "corrupt image stores nothing")
	// A corrupt cache file loads as none + Corrupt_Cache, no crash.
	path, perr := cache_path(dir, 9, context.temp_allocator)
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, os.write_entire_file(path, "garbage-cache-bytes") == nil, "write corrupt cache")
	img, found, lerr := load_thumbnail(dir, 9, context.allocator)
	testing.expect(t, !found, "corrupt cache is not found")
	testing.expect_value(t, lerr, Error.Corrupt_Cache)
	testing.expect_value(t, len(img.pixels), 0)
	// Oversized direct bytes are rejected before decoding too.
	big := make([]u8, MAX_FETCH_BYTES + 1, context.temp_allocator)
	serr := store_thumbnail_bytes(dir, 10, big, context.allocator)
	testing.expect_value(t, serr, Error.Too_Large)
	testing.expect(t, !thumbnail_cached(dir, 10), "oversized bytes store nothing")
}
