package ono

import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/loop"
import "onaz:ono/middleware"

// Load, several targets and backpressure tests of the proxy.

@(private)
proxy_read_small_answer :: proc(c: ^Socket_Client, body: []u8) -> (ok: bool) {
	line_buf: [512]u8
	n, lok := client_read_line(c, line_buf[:])
	if !lok || n < 12 || !strings.contains(string(line_buf[:n]), " 200 ") {
		return false
	}
	length := -1
	for {
		n, lok = client_read_line(c, line_buf[:])
		if !lok {
			return false
		}
		if n == 0 {
			break
		}
		header := string(line_buf[:n])
		if strings.has_prefix(header, "Content-Length: ") {
			value, pok := strconv.parse_int(header[len("Content-Length: "):])
			if !pok {
				return false
			}
			length = value
		}
	}
	if length != len(body) {
		return false
	}
	return client_read_exact(c, body)
}

@(test)
test_proxy_thousand_requests_few_connections_two_loops :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	all(&app, "/api/*", cfg)
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	defer stop(&rs)
	clients := [4]Socket_Client{}
	opened := 0
	defer for i in 0 ..< opened {
		client_close(&clients[i])
	}
	for i in 0 ..< len(clients) {
		c, ok := client_dial(rs.port)
		if !testing.expect(t, ok, "dial") {
			return
		}
		clients[i] = c
		opened += 1
	}
	body: [5]u8
	all_ok := true
	for round in 0 ..< 250 {
		for i in 0 ..< len(clients) {
			if !client_send_str(&clients[i], "GET /api/item HTTP/1.1\r\nHost: x\r\n\r\n") {
				all_ok = false
				break
			}
			if !proxy_read_small_answer(&clients[i], body[:]) || string(body[:]) != "hello" {
				all_ok = false
				break
			}
		}
		if !all_ok {
			break
		}
		_ = round
	}
	testing.expect(t, all_ok, "all 1000 requests must have exact bodies")
	accepted := sync.atomic_load(&f.accepted)
	testing.expectf(t, accepted > 0 && accepted <= 8, "few kept target connections: %d", accepted)
	testing.expect_value(t, sync.atomic_load(&f.heads), 1000)
}

@(test)
test_proxy_pipelined_requests_answer_in_order :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	all(&app, "/api/*", cfg)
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
	batch_buf: [512]u8
	n := 0
	one := "GET /api/item HTTP/1.1\r\nHost: x\r\n\r\n"
	for _ in 0 ..< 8 {
		n += copy(batch_buf[n:], one)
	}
	if !testing.expect(t, client_send_str(&c, string(batch_buf[:n]))) {
		return
	}
	body: [5]u8
	all_ok := true
	for _ in 0 ..< 8 {
		if !proxy_read_small_answer(&c, body[:]) || string(body[:]) != "hello" {
			all_ok = false
			break
		}
	}
	testing.expect(t, all_ok, "all pipelined answers must arrive in order")
	testing.expect_value(t, sync.atomic_load(&f.heads), 8)
}

@(test)
test_proxy_two_targets_take_turns_and_skip_a_dead_one :: proc(t: ^testing.T) {
	f0, f1: Proxy_Fake
	if !proxy_fake_start(t, &f0) {
		return
	}
	defer proxy_fake_stop(&f0)
	if !proxy_fake_start(t, &f1) {
		proxy_fake_stop(&f0)
		return
	}
	defer proxy_fake_stop(&f1)
	buf0, buf1: [64]u8
	cfg := middleware.Proxy{
		targets = []string{proxy_fake_url(&f0, buf0[:]), proxy_fake_url(&f1, buf1[:])},
		strip_prefix = "/api",
	}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 4 {
		a := test_send(rig.client, "GET", "/api/item")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "hello")
	}
	testing.expect(t, sync.atomic_load(&f0.heads) >= 1, "first target takes a turn")
	testing.expect(t, sync.atomic_load(&f1.heads) >= 1, "second target takes a turn")
	// Stop one target: the next requests still answer through the other one.
	proxy_fake_stop(&f0)
	before := sync.atomic_load(&f1.heads)
	for _ in 0 ..< 3 {
		a := test_send(rig.client, "GET", "/api/item")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "hello")
	}
	testing.expect(t, sync.atomic_load(&f1.heads) >= before + 3, "all later requests go to the live target")
}

@(private)
Proxy_Big_Result :: struct {
	port:    int,
	status:  int,
	length:  int,
	body_ok: bool,
	err:     int,
}

@(private)
proxy_big_read :: proc(sock: net.TCP_Socket, out: []u8) -> (status: int, length: int, body_ok: bool, err: int) {
	// Read the head first.
	head: [2048]u8
	used := 0
	for used < len(head) {
		n, rerr := net.recv_tcp(sock, head[used:])
		if rerr != nil {
			return 0, 0, false, 1
		}
		if n <= 0 {
			return 0, 0, false, 2
		}
		used += n
		if used >= 4 && strings.contains(string(head[:used]), "\r\n\r\n") {
			break
		}
	}
	head_end := strings.index(string(head[:used]), "\r\n\r\n")
	if head_end < 0 {
		return 0, 0, false, 3
	}
	head_text := string(head[:head_end])
	first_line_end := strings.index_byte(head_text, '\r')
	status_line := head_text[:first_line_end] if first_line_end >= 0 else head_text
	space := strings.index_byte(status_line, ' ')
	if space < 0 || len(status_line) < space + 4 {
		return 0, 0, false, 4
	}
	code, pok := strconv.parse_int(status_line[space + 1:space + 4])
	if !pok {
		return 0, 0, false, 4
	}
	length = -1
	rest := head_text
	for len(rest) > 0 {
		line_end := strings.index_byte(rest, '\n')
		line := rest[:line_end] if line_end >= 0 else rest
		rest = rest[line_end + 1:] if line_end >= 0 else ""
		if strings.has_prefix(line, "Content-Length: ") {
			value, lok := strconv.parse_int(strings.trim_space(line[len("Content-Length: "):]))
			if !lok {
				return 0, 0, false, 4
			}
			length = value
		}
	}
	if length != len(out) {
		return code, length, false, 5
	}
	body_start := head_end + 4
	have := used - body_start
	if have > 0 {
		copy(out[:min(have, len(out))], head[body_start:used])
	}
	pos := have
	if pos > len(out) {
		return code, length, false, 6
	}
	for pos < len(out) {
		n, rerr := net.recv_tcp(sock, out[pos:])
		if rerr != nil {
			return code, length, false, 7
		}
		if n <= 0 {
			return code, length, false, 8
		}
		pos += n
	}
	for i in 0 ..< len(out) {
		if out[i] != u8(i * 7 + (i >> 8)) {
			return code, length, false, 9
		}
	}
	return code, length, true, 0
}

@(private)
Proxy_Big_Thread :: struct {
	port: int,
	res:  Proxy_Big_Result,
	out:  []u8,
}

@(private)
proxy_big_client :: proc(data: rawptr) {
	job := cast(^Proxy_Big_Thread)data
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = job.port})
	if err != nil {
		job.res.err = 20
		return
	}
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Buffer_Size, 4096)
	_ = net.set_option(sock, .Receive_Timeout, 8 * time.Second)
	request := transmute([]u8)string("GET /api/bytes/4194304 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	sent := 0
	for sent < len(request) {
		n, serr := net.send_tcp(sock, request[sent:])
		if serr != nil || n <= 0 {
			job.res.err = 21
			return
		}
		sent += n
	}
	// Do not read for a while: the proxy must pause the target.
	time.sleep(80 * time.Millisecond)
	job.res.status, job.res.length, job.res.body_ok, job.res.err = proxy_big_read(sock, job.out)
}

@(test)
test_proxy_slow_client_backpressure_exact_body :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	all(&app, "/api/*", middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	defer stop(&rs)
	body := make([]u8, 4 * 1024 * 1024)
	defer delete(body)
	job := Proxy_Big_Thread{port = rs.port, out = body}
	th := thread.create_and_start_with_data(&job, proxy_big_client)
	if !testing.expect(t, th != nil) {
		return
	}
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, job.res.err == 0, "client error %d", job.res.err)
	testing.expect_value(t, job.res.status, 200)
	testing.expect_value(t, job.res.length, len(body))
	testing.expect(t, job.res.body_ok, "the slow client got every byte in order")
}

@(private)
Proxy_Slow_Job :: struct {
	port:     int,
	path:     string,
	sleep_ms: int,
	want:     int,
	status:   int,
	bytes:    int,
	ok:       bool,
	err:      int,
}

@(private)
proxy_slow_job_run :: proc(data: rawptr) {
	job := cast(^Proxy_Slow_Job)data
	sock, dok := proxy_slow_dial(job.port)
	if !dok {
		job.err = 1
		return
	}
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 10 * time.Second)
	sc := Socket_Client{sock = sock, open = true}
	req := strings.concatenate({"GET ", job.path, " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"})
	defer delete(req)
	if !client_send_str(&sc, req) {
		job.err = 2
		return
	}
	time.sleep(time.Duration(job.sleep_ms) * time.Millisecond)
	line_buf: [1024]u8
	n, lok := client_read_line(&sc, line_buf[:])
	if !lok || n < 12 {
		job.err = 3
		return
	}
	status_line := string(line_buf[:n])
	space := strings.index_byte(status_line, ' ')
	if space < 0 || len(status_line) < space + 4 {
		job.err = 4
		return
	}
	code, pok := strconv.parse_int(status_line[space + 1:space + 4])
	if !pok {
		job.err = 4
		return
	}
	job.status = code
	chunked := false
	length := -1
	for {
		n, lok = client_read_line(&sc, line_buf[:])
		if !lok {
			job.err = 5
			return
		}
		if n == 0 {
			break
		}
		h := string(line_buf[:n])
		if strings.has_prefix(h, "Content-Length: ") {
			length, _ = strconv.parse_int(strings.trim_space(h[len("Content-Length: "):]))
		} else if strings.has_prefix(h, "Transfer-Encoding: ") && strings.contains(h, "chunked") {
			chunked = true
		}
	}
	total := 0
	if chunked {
		chunk := make([]u8, 65536)
		defer delete(chunk)
		since_sleep := 0
		for {
			n, lok = client_read_line(&sc, line_buf[:])
			if !lok {
				job.err = 6
				return
			}
			size, hok := parse_hex_size(string(line_buf[:n]))
			if !hok {
				job.err = 7
				return
			}
			if size == 0 {
				for {
					n, lok = client_read_line(&sc, line_buf[:])
					if !lok {
						job.err = 8
						return
					}
					if n == 0 {
						break
					}
				}
				break
			}
			if size > len(chunk) {
				job.err = 9
				return
			}
			if !client_read_exact(&sc, chunk[:size]) {
				job.err = 10
				return
			}
			for i in 0 ..< size {
				idx := total + i
				if chunk[i] != u8(idx * 7 + (idx >> 8)) {
					job.err = 11
					return
				}
			}
			total += size
			since_sleep += size
			if since_sleep >= 8192 {
				since_sleep = 0
				time.sleep(time.Millisecond)
			}
			crlf: [2]u8
			if !client_read_exact(&sc, crlf[:]) || crlf[0] != '\r' || crlf[1] != '\n' {
				job.err = 12
				return
			}
		}
	} else if length >= 0 {
		chunk := make([]u8, 65536)
		defer delete(chunk)
		rem := length
		waiting := 0
		for rem > 0 {
			take := min(rem, len(chunk))
			if !client_read_exact(&sc, chunk[:take]) {
				job.err = 13
				return
			}
			for i in 0 ..< take {
				idx := total + i
				if chunk[i] != u8(idx * 7 + (idx >> 8)) {
					job.err = 14
					return
				}
			}
			total += take
			rem -= take
			waiting += take
			if waiting >= 16384 {
				waiting = 0
				time.sleep(2 * time.Millisecond)
			}
		}
	} else {
		job.err = 15
		return
	}
	job.bytes = total
	job.ok = job.status == 200 && total == job.want
}

@(test)
test_proxy_slow_client_slow_target_all_framings_exact :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	fake_url := proxy_fake_url(&f, buf[:])
	urls := [5]string{tg.url, tg.url, fake_url, fake_url, fake_url}
	paths := [5]string{"/api/bytes/262144", "/api/chunks/262144", "/api/biglen/262144", "/api/bigchunk/262144", "/api/bigclose/131072"}
	wants := [5]int{262144, 262144, 262144, 262144, 131072}
	for i in 0 ..< len(paths) {
		app := app_init(Proxy_Test_State, Proxy_Test_State{}, App_Options{
			max_backpressure = 4096,
			max_pending_bytes  = 4096,
		})
		all(&app, "/api/*", middleware.Proxy{targets = []string{urls[i]}, strip_prefix = "/api"})
		rs, serr := start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, serr, loop.Error.None) {
			app_destroy(&app)
			return
		}
		job := Proxy_Slow_Job{port = rs.port, path = paths[i], sleep_ms = 120, want = wants[i]}
		th := thread.create_and_start_with_data(&job, proxy_slow_job_run)
		if !testing.expect(t, th != nil) {
			stop(&rs)
			app_destroy(&app)
			return
		}
		thread.join(th)
		thread.destroy(th)
		testing.expectf(t, job.ok, "case %d: status %d bytes %d err %d", i, job.status, job.bytes, job.err)
		stop(&rs)
		app_destroy(&app)
	}
}
