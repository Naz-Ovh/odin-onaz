package realtime

import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// Pf_In is the HTTP body of the publish-from tests.
Pf_In :: struct {
	name: string,
	text: string,
}

// pf_opened identifies the connection by its path id and joins the plain and ruled topics.
pf_opened :: proc(ws: ^ono.Ws(Rt_State)) {
	id, has_id := ono.ws_param(ws, "id")
	if has_id {
		_ = identify(ws, id)
	}
	_ = ono.ws_join(ws, "live")
	_ = join(ws, "room/x")
}

// pf_on_shout publishes one note with the connection form of publish.
pf_on_shout :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Note) {
	_ = publish(ws, "live", "note", v)
}

// pf_on_say publishes one note with the connection form of publish on a ruled topic.
pf_on_say :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Note) {
	_ = publish(ws, "room/x", "note", v)
}

// pf_on_me publishes one note to the sender's user with the connection form.
pf_on_me :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Note) {
	_ = publish_user(ws, user(ws), "note", v)
}

// pf_on_raw publishes plain text with the connection form of ono.ws_publish.
pf_on_raw :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Note) {
	_ = ono.ws_publish(ws, "live", v.text)
}

// pf_on_who answers with the connection form of online.
pf_on_who :: proc(ws: ^ono.Ws(Rt_State), v: Rt_Note) {
	_ = v
	_ = emit(ws, "online", Rt_Ack{count = i32(online(ws, user(ws)))})
}

// pf_http_shout handles POST /shout with the context form of publish.
pf_http_shout :: proc(c: ^ono.Ctx(Rt_State)) -> ono.Res {
	v := ono.bind_json(c, Rt_Note) or_return
	if !publish(c, "live", "note", v) {
		return ono.text(503, "refused")
	}
	return ono.text(200, "sent")
}

// pf_http_raw handles POST /raw with the context form of ono.ws_publish.
pf_http_raw :: proc(c: ^ono.Ctx(Rt_State)) -> ono.Res {
	v := ono.bind_json(c, Rt_Note) or_return
	if !ono.ws_publish(c, "live", v.text) {
		return ono.text(503, "refused")
	}
	return ono.text(200, "sent")
}

// pf_http_notify handles POST /notify with the context forms of online and publish_user.
pf_http_notify :: proc(c: ^ono.Ctx(Rt_State)) -> ono.Res {
	v := ono.bind_json(c, Pf_In) or_return
	if online(c, v.name) == 0 {
		return ono.text(404, "no such user online")
	}
	if !publish_user(c, v.name, "note", Rt_Note{text = v.text}) {
		return ono.text(503, "refused")
	}
	return ono.text(200, "sent")
}

// pf_http_post sends one raw POST and returns the status code.
pf_http_post :: proc(t: ^testing.T, port: int, path: string, body_text: string) -> int {
	c, ok := rt_dial(t, port)
	if !ok {
		return 0
	}
	defer rt_close_cli(&c)
	len_text := rt_u64_text(u64(len(body_text)))
	defer delete(len_text)
	req := strings.concatenate({"POST ", path, " HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: ", len_text, "\r\nConnection: close\r\n\r\n", body_text})
	defer delete(req)
	testing.expect(t, rt_send_all(&c, transmute([]u8)req), "post sent")
	for rt_fill(&c) {
	}
	head := string(c.inbuf[:])
	status := 0
	if len(head) >= 12 {
		for ch in head[9:12] {
			status = status * 10 + int(ch - '0')
		}
	}
	return status
}

@(test)
test_publish_from_ws_and_ctx :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	topic(&app, "room/*", Topic{history = 10})
	events(&app, "/live/:id", Events(Rt_State) {
		on = {
			on("shout", pf_on_shout),
			on("say", pf_on_say),
			on("me", pf_on_me),
			on("raw", pf_on_raw),
			on("who", pf_on_who),
		},
		open = pf_opened,
	})
	ono.post(&app, "/shout", pf_http_shout)
	ono.post(&app, "/raw", pf_http_raw)
	ono.post(&app, "/notify", pf_http_notify)
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)

	a, aok := rt_open(t, rs.port, "/live/alice")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/live/bob")
	defer rt_close_cli(&b)
	if !aok || !bok {
		return
	}
	rt_send_text(t, &a, `{"event":"shout","data":{"text":"via-ws"}}`)
	rt_expect_text(t, &a, `{"event":"note","data":{"text":"via-ws"}}`)
	rt_expect_text(t, &b, `{"event":"note","data":{"text":"via-ws"}}`)

	rt_send_text(t, &a, `{"event":"say","data":{"text":"ruled"}}`)
	ruled := rt_next_text(t, &b)
	testing.expectf(t, strings.contains(ruled, `"topic":"room/x"`) && strings.contains(ruled, `"seq":`), "ruled frame: %s", ruled)
	ruled_a := rt_next_text(t, &a)
	testing.expect(t, strings.contains(ruled_a, `"text":"ruled"`), "sender also got the ruled note")

	rt_send_text(t, &a, `{"event":"me","data":{"text":"for-alice"}}`)
	rt_expect_text(t, &a, `{"event":"note","data":{"text":"for-alice"}}`)
	rt_expect_none(t, &b)

	rt_send_text(t, &a, `{"event":"who","data":{"text":"x"}}`)
	rt_expect_text(t, &a, `{"event":"online","data":{"count":1}}`)

	testing.expect_value(t, pf_http_post(t, rs.port, "/shout", `{"text":"via-http"}`), 200)
	rt_expect_text(t, &a, `{"event":"note","data":{"text":"via-http"}}`)
	rt_expect_text(t, &b, `{"event":"note","data":{"text":"via-http"}}`)

	rt_send_text(t, &a, `{"event":"raw","data":{"text":"raw-ws"}}`)
	rt_expect_text(t, &a, "raw-ws")
	rt_expect_text(t, &b, "raw-ws")

	testing.expect_value(t, pf_http_post(t, rs.port, "/raw", `{"text":"raw-http"}`), 200)
	rt_expect_text(t, &a, "raw-http")
	rt_expect_text(t, &b, "raw-http")

	testing.expect_value(t, pf_http_post(t, rs.port, "/notify", `{"name":"bob","text":"http-user"}`), 200)
	rt_expect_text(t, &b, `{"event":"note","data":{"text":"http-user"}}`)
	testing.expect_value(t, pf_http_post(t, rs.port, "/notify", `{"name":"nobody","text":"x"}`), 404)

	nil_ws: ^ono.Ws(Rt_State)
	nil_ctx: ^ono.Ctx(Rt_State)
	nil_app: ^ono.App(Rt_State)
	testing.expectf(t, !publish(nil_ws, "live", "note", Rt_Note{text = "x"}), "nil ws publish refused")
	testing.expectf(t, !publish(nil_ctx, "live", "note", Rt_Note{text = "x"}), "nil ctx publish refused")
	testing.expectf(t, !publish(nil_app, "live", "note", Rt_Note{text = "x"}), "nil app publish refused")
	testing.expectf(t, !publish_user(nil_ws, "alice", "note", Rt_Note{text = "x"}), "nil ws publish_user refused")
	testing.expect_value(t, online(nil_ws, "alice"), 0)
	testing.expect_value(t, online(nil_ctx, "alice"), 0)
	_ = net.set_option(a.sock, .Receive_Timeout, 15 * time.Second)
}

// pf2_opened publishes before joining; pf2_closed publishes while closing.
pf2_opened :: proc(ws: ^ono.Ws(Rt_State)) {
	_ = publish(ws, "live", "note", Rt_Note{text = "arrived"})
	_ = ono.ws_join(ws, "live")
}

// pf2_closed publishes the leave note from the close handler.
pf2_closed :: proc(ws: ^ono.Ws(Rt_State), code: u16, reason: string) {
	_ = code
	_ = reason
	_ = publish(ws, "live", "note", Rt_Note{text = "left"})
}

@(test)
test_publish_in_open_and_close_handlers :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	events(&app, "/live/:id", Events(Rt_State) {
		on = {on("ping", pf_on_who)},
		open = pf2_opened,
		close = pf2_closed,
	})
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	b, bok := rt_open(t, rs.port, "/live/bob")
	defer rt_close_cli(&b)
	a, aok := rt_open(t, rs.port, "/live/alice")
	if !bok || !aok {
		rt_close_cli(&a)
		return
	}
	arrived := rt_next_text(t, &b)
	testing.expectf(t, strings.contains(arrived, `"text":"arrived"`), "open publish reached bob: %s", arrived)
	rt_close_cli(&a)
	left := rt_next_text(t, &b)
	testing.expectf(t, strings.contains(left, `"text":"left"`), "close publish reached bob: %s", left)
}
