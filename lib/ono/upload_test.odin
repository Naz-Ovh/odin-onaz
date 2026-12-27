package ono

import "core:testing"

@(private)
Upload_Test_State :: struct {
	begins: int,
	pieces: int,
	bytes:  int,
	ends:   int,
	cuts:   int,
}

@(test)
test_upload_callback_lifetime :: proc(t: ^testing.T) {
	counts: Upload_Test_State
	ctx := Ctx(Upload_Test_State){app = &counts}
	route := Upload_Route(Upload_Test_State){callbacks = Upload(Upload_Test_State){
		begin = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			c.app.begins += 1
			return nil
		},
		piece = proc(c: ^Ctx(Upload_Test_State), data: []u8) -> Res {
			c.app.pieces += 1
			c.app.bytes += len(data)
			return nil
		},
		end = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			c.app.ends += 1
			return nil
		},
		cut = proc(c: ^Ctx(Upload_Test_State)) {
			c.app.cuts += 1
		},
	}}
	state := Upload_State(Upload_Test_State){route = &route}
	testing.expect(t, upload_begin(&state, &ctx) == nil)
	bytes := [3]u8{1, 2, 3}
	for b in bytes {
		one := [1]u8{b}
		testing.expect(t, upload_piece(&state, &ctx, one[:]) == nil)
	}
	testing.expect(t, upload_end(&state, &ctx) == nil)
	upload_cut(&state, &ctx)
	_ = upload_end(&state, &ctx)
	testing.expect_value(t, counts.begins, 1)
	testing.expect_value(t, counts.pieces, 3)
	testing.expect_value(t, counts.bytes, 3)
	testing.expect_value(t, counts.ends, 1)
	testing.expect_value(t, counts.cuts, 0)
}

@(test)
test_upload_cut_runs_once :: proc(t: ^testing.T) {
	counts: Upload_Test_State
	ctx := Ctx(Upload_Test_State){app = &counts}
	route := Upload_Route(Upload_Test_State){callbacks = Upload(Upload_Test_State){
		end = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			c.app.ends += 1
			return nil
		},
		cut = proc(c: ^Ctx(Upload_Test_State)) {
			c.app.cuts += 1
		},
	}}
	state := Upload_State(Upload_Test_State){route = &route}
	_ = upload_begin(&state, &ctx)
	upload_cut(&state, &ctx)
	upload_cut(&state, &ctx)
	_ = upload_end(&state, &ctx)
	testing.expect_value(t, counts.cuts, 1)
	testing.expect_value(t, counts.ends, 0)
}

@(test)
test_upload_wire_length :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	ok := post_upload(&app, "/upload", Upload(Upload_Test_State){
		begin = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			c.app.begins += 1
			return nil
		},
		piece = proc(c: ^Ctx(Upload_Test_State), data: []u8) -> Res {
			c.app.bytes += len(data)
			return nil
		},
		end = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			if c.app.begins == 1 && c.app.bytes == 3 {
				return text(200, "ok")
			}
			return text(500, "wrong callbacks")
		},
	})
	if !testing.expect(t, ok) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	body: [64]u8
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
}

@(test)
test_upload_wire_max_bytes :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	ok := post_upload(&app, "/upload", Upload(Upload_Test_State){
		end = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			_ = c
			return text(200, "ok")
		},
	}, Upload_Options{max_bytes = 2})
	if !testing.expect(t, ok) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	body: [64]u8
	status, _, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 413)
}

@(test)
test_upload_refuses_before_continue :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	ok := post_upload(&app, "/upload", Upload(Upload_Test_State){
		begin = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			_ = c
			return text(401, "refused")
		},
	})
	if !testing.expect(t, ok) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nExpect: 100-continue\r\n\r\n"))
	body: [64]u8
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 401)
	testing.expect_value(t, answer, "refused")
}

@(test)
test_upload_refuses_piece :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	ok := put_upload(&app, "/upload", Upload(Upload_Test_State){
		piece = proc(c: ^Ctx(Upload_Test_State), data: []u8) -> Res {
			_ = c
			_ = data
			return text(422, "bad piece")
		},
	})
	if !testing.expect(t, ok) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "PUT /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 4\r\n\r\na"))
	body: [64]u8
	status, answer, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 422)
	testing.expect_value(t, answer, "bad piece")
}

@(test)
test_upload_max_length_before_continue :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_upload(&app, "/upload", Upload(Upload_Test_State){}, Upload_Options{max_bytes = 2})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\nExpect: 100-continue\r\n\r\n"))
	body: [64]u8
	status, _, read_ok := wire_read_answer(&client, body[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 413)
}

@(test)
test_upload_chunked_and_limit :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Test_State){
		piece = proc(c: ^Ctx(Upload_Test_State), data: []u8) -> Res {
			c.app.bytes += len(data)
			return nil
		},
		end = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			if c.app.bytes == 3 {
				return text(200, "ok")
			}
			return text(500, "wrong size")
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks, Upload_Options{max_bytes = 3})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	for sample in ([2]string{"1\r\na\r\n2\r\nbc\r\n0\r\n\r\n", "4\r\nabcd\r\n0\r\n\r\n"}) {
		client, connected := client_dial(rs.port)
		if !testing.expect(t, connected) {
			return
		}
		testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n"))
		testing.expect(t, client_send_str(&client, sample))
		body: [64]u8
		status, _, read_ok := wire_read_answer(&client, body[:])
		testing.expect(t, read_ok)
		expected := 200 if len(sample) > 14 else 413
		testing.expect_value(t, status, expected)
		client_close(&client)
	}
}


@(test)
test_upload_unavailable_without_loop :: proc(t: ^testing.T) {
	ctx: Ctx(Empty)
	config: Upload_Route(Empty)
	result := upload_route_run(&ctx, &config)
	problem, is_error := result.(Http_Error)
	testing.expect(t, is_error)
	if is_error {
		testing.expect_value(t, problem.status, u16(503))
	}
}

@(test)
test_upload_begin_cannot_return_later :: proc(t: ^testing.T) {
	app := app_init(Upload_Test_State, Upload_Test_State{})
	defer app_destroy(&app)
	callbacks := Upload(Upload_Test_State){
		begin = proc(c: ^Ctx(Upload_Test_State)) -> Res {
			_ = c
			return later()
		},
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\n"))
	body: [80]u8
	status, _, ok := wire_read_answer(&client, body[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 500)
}
