package ono

import "core:strings"
import "core:testing"
import "core:time"
import "onaz:net/loop"
import "onaz:ono/middleware"

// Split-answer tests: the target head and body arrive in different reads, so the proxy
// must send the head to the client in the read that brought it. Header names and values
// are checked every time.

@(test)
test_proxy_head_alone_then_length_body :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 3 {
		a := test_send(rig.client, "GET", "/api/headlen")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "hello")
		mark, has_mark := test_header(&a, "X-Mark")
		testing.expect(t, has_mark && mark == "len-answer", "X-Mark must survive the split")
		length, has_len := test_header(&a, "Content-Length")
		testing.expect(t, has_len && length == "5", "Content-Length must survive the split")
	}
}

@(test)
test_proxy_head_then_chunk_size_line_then_data :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 3 {
		a := test_send(rig.client, "GET", "/api/headchunk")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "hello")
		mark, has_mark := test_header(&a, "X-Mark")
		testing.expect(t, has_mark && mark == "chunk-answer", "X-Mark must survive the split")
	}
}

@(test)
test_proxy_head_alone_then_until_close :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 2 {
		a := test_send(rig.client, "GET", "/api/headclose")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "streamed")
		mark, has_mark := test_header(&a, "X-Mark")
		testing.expect(t, has_mark && mark == "close-answer", "X-Mark must survive the split")
	}
}

@(test)
test_proxy_head_in_many_small_packets :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 2 {
		a := test_send(rig.client, "GET", "/api/dribblex")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "hello")
		mark, has_mark := test_header(&a, "X-Mark")
		testing.expect(t, has_mark && mark == "dribble-answer", "X-Mark must survive the dribble")
		length, has_len := test_header(&a, "Content-Length")
		testing.expect(t, has_len && length == "5", "Content-Length must survive the dribble")
	}
}

@(test)
test_proxy_head_split_with_on_response :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy {
		targets = []string{proxy_fake_url(&f, buf[:])},
		strip_prefix = "/api",
		on_response = proc(r: ^Request, down: ^middleware.Proxy_Response) {
			_ = r
			append(&down.headers, Header_Pair{name = "X-Down", value = "yes"})
		},
	}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/headlen")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "hello")
	mark, has_mark := test_header(&a, "X-Mark")
	testing.expect(t, has_mark && mark == "len-answer", "X-Mark must survive the split")
	down, has_down := test_header(&a, "X-Down")
	testing.expect(t, has_down && down == "yes", "on_response header must be sent")
}

@(test)
test_proxy_bodyless_answers_keep_headers :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	head_a := test_send(rig.client, "HEAD", "/api/headonly")
	testing.expect_value(t, head_a.error, Test_Error.None)
	testing.expect_value(t, head_a.status, 200)
	testing.expect_value(t, len(head_a.body), 0)
	mark, has_mark := test_header(&head_a, "X-Mark")
	testing.expect(t, has_mark && mark == "head-answer", "HEAD X-Mark")
	length, has_len := test_header(&head_a, "Content-Length")
	testing.expect(t, has_len && length == "9", "HEAD keeps the target length")

	nc := test_send(rig.client, "GET", "/api/nocontentx")
	testing.expect_value(t, nc.error, Test_Error.None)
	testing.expect_value(t, nc.status, 204)
	testing.expect_value(t, len(nc.body), 0)
	mark, has_mark = test_header(&nc, "X-Mark")
	testing.expect(t, has_mark && mark == "nc-answer", "204 X-Mark")

	nm := test_send(rig.client, "GET", "/api/notmodifiedx")
	testing.expect_value(t, nm.error, Test_Error.None)
	testing.expect_value(t, nm.status, 304)
	testing.expect_value(t, len(nm.body), 0)
	mark, has_mark = test_header(&nm, "X-Mark")
	testing.expect(t, has_mark && mark == "nm-answer", "304 X-Mark")
	tag, has_tag := test_header(&nm, "ETag")
	testing.expect(t, has_tag && tag == "\"v1\"", "304 ETag")
}

@(test)
test_proxy_head_reaches_client_before_slow_body :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	all(&app, "/api/*", middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	defer stop(&rs)
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	defer client_close(&c)
	if !testing.expect(t, client_send_str(&c, "GET /api/waithead HTTP/1.1\r\nHost: x\r\n\r\n")) {
		return
	}
	started := time.tick_now()
	head_at: time.Duration = -1
	raw: [4096]u8
	used := 0
	for used < len(raw) {
		b, rok := client_read_byte(&c)
		if !rok {
			break
		}
		raw[used] = b
		used += 1
		text := string(raw[:used])
		if head_at < 0 && strings.contains(text, "\r\n\r\n") {
			head_at = time.tick_since(started)
		}
		if strings.contains(text, "hello") {
			break
		}
	}
	text := string(raw[:used])
	testing.expect(t, strings.has_prefix(text, "HTTP/1.1 200"), text)
	testing.expect(t, strings.contains(text, "X-Mark: slow-answer"), text)
	testing.expect(t, strings.contains(text, "hello"), text)
	testing.expect(t, head_at >= 0 && head_at < 250 * time.Millisecond,
		"the head must reach the client before the slow body")
}

@(test)
test_proxy_target_dies_after_head :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/headdie")
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, a.error, Test_Error.Closed)
	testing.expect_value(t, len(a.body), 0)
	mark, has_mark := test_header(&a, "X-Mark")
	testing.expect(t, has_mark && mark == "die-answer", "X-Mark must survive the head")
	length, has_len := test_header(&a, "Content-Length")
	testing.expect(t, has_len && length == "5", "Content-Length must survive the head")
}
