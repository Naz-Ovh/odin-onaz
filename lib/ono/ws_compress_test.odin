package ono

import "core:strings"
import "core:testing"
import wc "onaz:net/ws/codec"

@(private)
WS_DEFLATE_OFFER :: "Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover\r\n"

@(test)
test_ws_compress_per_route_and_shared_publish :: proc(t: ^testing.T) {
	app := app_init(Ws_Room_State, Ws_Room_State{join_room = true})
	defer app_destroy(&app)
	app.state.app_ptr = &app
	ws(&app, "/compressed", ws_room_handlers(), Ws_Options{compress = true})
	ws(&app, "/plain", ws_room_handlers())
	testing.expectf(t, app_error(&app) == "", "problem: %s", app_error(&app))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	// The compressed route negotiates permessage-deflate; the plain route does not.
	c_plain, head_plain, ok_plain := ws_test_open(t, rs.port, "/plain", nil, WS_DEFLATE_OFFER)
	defer delete(head_plain)
	if !ok_plain {
		return
	}
	defer ws_test_close(&c_plain)
	testing.expect(t, !strings.contains(head_plain, "Sec-WebSocket-Extensions"), "the plain route declines deflate")
	a, head_a, ok_a := ws_test_open(t, rs.port, "/compressed", nil, WS_DEFLATE_OFFER)
	defer delete(head_a)
	b, head_b, ok_b := ws_test_open(t, rs.port, "/compressed", nil, WS_DEFLATE_OFFER)
	defer delete(head_b)
	if !ok_a || !ok_b {
		return
	}
	defer ws_test_close(&a)
	defer ws_test_close(&b)
	testing.expect(t, strings.contains(head_a, "Sec-WebSocket-Extensions: permessage-deflate"), "deflate is negotiated")
	testing.expect(t, strings.contains(head_b, "Sec-WebSocket-Extensions: permessage-deflate"), "deflate is negotiated")
	testing.expect(t, ws_room_wait_opens(&app.state, 3), "all connections opened")
	testing.expect(t, ws_publish(&app, "room", "compressed message"))
	payload_a, payload_b: [1024]u8
	op_a, na, _, rsv1_a, ra := ws_test_read_frame(&a, payload_a[:])
	op_b, nb, _, rsv1_b, rb := ws_test_read_frame(&b, payload_b[:])
	testing.expect(t, ra && rb && op_a == 1 && op_b == 1, "text frames arrive")
	testing.expect(t, rsv1_a && rsv1_b, "the frames are compressed")
	testing.expect_value(t, na, nb)
	testing.expect_value(t, string(payload_a[:na]), string(payload_b[:nb]))
	plain_a, err_a := wc.decompress_permessage(payload_a[:na], 1024, context.allocator)
	defer delete(plain_a)
	testing.expect_value(t, err_a, wc.Error.None)
	testing.expect_value(t, string(plain_a), "compressed message")
}
