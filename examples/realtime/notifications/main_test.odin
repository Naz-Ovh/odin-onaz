package main

import "core:strings"
import "core:testing"
import "onaz:ono"
import tw "onaz:../examples/realtime/testws"

// send_login sends one login event.
send_login :: proc(t: ^testing.T, c: ^tw.Cli, name: string) {
	msg := strings.concatenate({`{"event":"login","data":{"name":"`, name, `"}}`})
	defer delete(msg)
	tw.send_text(t, c, msg)
}

// send_note sends one note event.
send_note :: proc(t: ^testing.T, c: ^tw.Cli, text: string) {
	msg := strings.concatenate({`{"event":"note","data":{"text":"`, text, `"}}`})
	defer delete(msg)
	tw.send_text(t, c, msg)
}

@(test)
test_notifications_login_tabs_post_and_errors :: proc(t: ^testing.T) {
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	setup(&app)
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)

	status, body := tw.http_get(t, rs.port, "/")
	testing.expect_value(t, status, 200)
	testing.expect(t, strings.contains(body, "<title>Notifications</title>"), "notifications page served")
	delete(body)

	a, aok := tw.open(t, rs.port, "/live")
	defer tw.close(&a)
	b, bok := tw.open(t, rs.port, "/live")
	defer tw.close(&b)
	if !aok || !bok {
		return
	}
	send_login(t, &a, "alice")
	wa := tw.until_text(t, &a, `"event":"welcome"`)
	delete(wa)
	send_login(t, &b, "alice")
	wb := tw.until_text(t, &b, `"event":"welcome"`)
	delete(wb)

	send_note(t, &a, "tab-hi")
	na := tw.until_text(t, &a, "tab-hi")
	delete(na)
	nb := tw.until_text(t, &b, "tab-hi")
	delete(nb)

	post_status, post_body := tw.http_post(t, rs.port, "/notify", `{"user":"alice","text":"http-hi"}`)
	testing.expect_value(t, post_status, 200)
	testing.expect(t, strings.contains(post_body, "sent"), "post sent")
	delete(post_body)
	pa := tw.until_text(t, &a, "http-hi")
	delete(pa)
	pb := tw.until_text(t, &b, "http-hi")
	delete(pb)

	bob_status, bob_body := tw.http_post(t, rs.port, "/notify", `{"user":"bob","text":"nobody"}`)
	testing.expect_value(t, bob_status, 404)
	delete(bob_body)

	bad_status, bad_body := tw.http_post(t, rs.port, "/notify", `{bad json`)
	testing.expect_value(t, bad_status, 400)
	delete(bad_body)

	c, cok := tw.open(t, rs.port, "/live")
	defer tw.close(&c)
	if cok {
		send_note(t, &c, "too soon")
		early := tw.until_text(t, &c, "log in first")
		delete(early)
		send_login(t, &c, "bad name!")
		bad_name := tw.until_text(t, &c, "bad name")
		delete(bad_name)
	}
}
