package ono

import "core:strconv"
import "core:strings"
import "core:testing"

@(private = "file")
wire_late_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		id := param(c, "id") or_return
		return text(200, strings.concatenate({"late:", id}, c.arena))
	})
}

@(private = "file")
wire_instant_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return text(200, "instant")
}

@(private)
wire_read_answer :: proc(c: ^Socket_Client, body_buf: []u8) -> (status: int, body: string, ok: bool) {
	line: [512]u8
	n, lok := client_read_line(c, line[:])
	if !lok {
		return 0, "", false
	}
	text := string(line[:n])
	sp := strings.index_byte(text, ' ')
	if sp < 0 || len(text) <= sp + 3 {
		return 0, "", false
	}
	rest := text[sp + 1:]
	end := strings.index_byte(rest, ' ')
	if end < 0 {
		end = len(rest)
	}
	status, ok = strconv.parse_int(rest[:end])
	if !ok {
		return 0, "", false
	}
	length := 0
	for {
		n, lok = client_read_line(c, line[:])
		if !lok {
			return 0, "", false
		}
		if n == 0 {
			break
		}
		header := string(line[:n])
		if strings.has_prefix(header, "Content-Length:") {
			value_text := strings.trim_space(header[len("Content-Length:"):])
			length, _ = strconv.parse_int(value_text)
		}
	}
	if length > len(body_buf) {
		return status, "", false
	}
	if length > 0 {
		if !client_read_exact(c, body_buf[:length]) {
			return status, "", false
		}
	}
	return status, string(body_buf[:length]), true
}

@(test)
test_late_pipelined_request_answers_in_order :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/late/:id", wire_late_handler)
	get(&app, "/instant", wire_instant_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	defer client_close(&c)
	two := "GET /late/1 HTTP/1.1\r\nHost: x\r\n\r\nGET /instant HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
	testing.expect(t, client_send_str(&c, two))
	body1: [64]u8
	s1, b1, ok1 := wire_read_answer(&c, body1[:])
	testing.expect(t, ok1)
	testing.expect_value(t, s1, 200)
	testing.expect_value(t, b1, "late:1")
	body2: [64]u8
	s2, b2, ok2 := wire_read_answer(&c, body2[:])
	testing.expect(t, ok2)
	testing.expect_value(t, s2, 200)
	testing.expect_value(t, b2, "instant")
}

@(test)
test_late_http_1_0_and_connection_close :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/late/:id", wire_late_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	for raw in ([2]string{
		"GET /late/2 HTTP/1.0\r\nHost: x\r\n\r\n",
		"GET /late/3 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
	}) {
		c, ok := client_dial(rs.port)
		if !testing.expect(t, ok) {
			return
		}
		testing.expect(t, client_send_str(&c, raw))
		body: [64]u8
		status, got, aok := wire_read_answer(&c, body[:])
		testing.expect(t, aok)
		testing.expect_value(t, status, 200)
		testing.expect(t, strings.has_prefix(got, "late:"))
		client_close(&c)
	}
}
