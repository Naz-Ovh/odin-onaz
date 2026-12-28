package main

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"
import pool "onaz:task/work_pool"
import tw "onaz:../examples/realtime/testws"

// send_ask sends one question with numeric id.
send_ask :: proc(t: ^testing.T, c: ^tw.Cli, id: int, text: string, fail, slow: bool) {
	id_text := fmt.aprintf("%d", id)
	defer delete(id_text)
	fail_text := "false"
	if fail {
		fail_text = "true"
	}
	slow_text := "false"
	if slow {
		slow_text = "true"
	}
	msg := strings.concatenate({`{"id":`, id_text, `,"event":"ask","data":{"text":"`, text, `","fail":`, fail_text, `,"slow":`, slow_text, `}}`})
	defer delete(msg)
	tw.send_text(t, c, msg)
}

@(test)
test_questions_answer_error_late_and_limit :: proc(t: ^testing.T) {
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	testing.expect(t, setup(&app), "pool and routes set up")
	defer pool.pool_destroy(&jobs)
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)

	status, body := tw.http_get(t, rs.port, "/")
	testing.expect_value(t, status, 200)
	testing.expect(t, strings.contains(body, "<title>Questions</title>"), "questions page served")
	delete(body)

	c, cok := tw.open(t, rs.port, "/live")
	defer tw.close(&c)
	if !cok {
		return
	}
	send_ask(t, &c, 1, "hello", false, false)
	got := tw.next_text(t, &c)
	testing.expect_value(t, got, `{"id":1,"data":{"text":"hello"}}`)
	delete(got)

	send_ask(t, &c, 2, "hello", true, false)
	failed := tw.until_text(t, &c, `"code":"nope"`)
	delete(failed)

	send_ask(t, &c, 3, "", false, false)
	invalid := tw.until_text(t, &c, `"code":"invalid"`)
	delete(invalid)

	send_ask(t, &c, 4, "later", false, true)
	tw.set_timeout_ms(&c, 100)
	_, early := tw.try_next_text(&c)
	testing.expect(t, !early, "slow answer is late")
	tw.set_timeout_ms(&c, 5000)
	late := tw.next_text(t, &c)
	testing.expect_value(t, late, `{"id":4,"data":{"text":"later"}}`)
	delete(late)

	// The message limit drops asks over 20 per second on a fresh connection.
	c2, c2ok := tw.open(t, rs.port, "/live")
	defer tw.close(&c2)
	if !c2ok {
		return
	}
	for id in 1 ..= 30 {
		send_ask(t, &c2, id, "x", false, false)
	}
	seen: [31]bool
	count := 0
	tw.set_timeout_ms(&c2, 400)
	for {
		frame, got_frame := tw.try_next_text(&c2)
		if !got_frame {
			break
		}
		if id, idok := tw.field_u64(frame, "id"); idok && id >= 1 && id <= 30 && !seen[id] {
			seen[int(id)] = true
			count += 1
		}
		delete(frame)
	}
	testing.expect_value(t, count, 20)
	testing.expect(t, seen[1] && seen[20] && !seen[21] && !seen[30], "first 20 answered, rest dropped")

	time.sleep(1100 * time.Millisecond)
	tw.set_timeout_ms(&c2, 5000)
	send_ask(t, &c2, 31, "again", false, false)
	again := tw.next_text(t, &c2)
	testing.expect_value(t, again, `{"id":31,"data":{"text":"again"}}`)
	delete(again)
}
