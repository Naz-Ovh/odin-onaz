package main

import "core:fmt"
import "core:strings"
import "core:testing"
import "onaz:ono"
import tw "onaz:../examples/realtime/testws"

// join_room sends the join event of the chat example.
join_room :: proc(t: ^testing.T, c: ^tw.Cli, name: string, since: u64) {
	since_text := fmt.aprintf("%d", since)
	defer delete(since_text)
	text := strings.concatenate({`{"event":"join","data":{"name":"`, name, `","since":`, since_text, `}}`})
	defer delete(text)
	tw.send_text(t, c, text)
}

// send_chat sends one chat text.
send_chat :: proc(t: ^testing.T, c: ^tw.Cli, text: string) {
	msg := strings.concatenate({`{"event":"chat","data":{"text":"`, text, `"}}`})
	defer delete(msg)
	tw.send_text(t, c, msg)
}

// send_numbered sends chat text msgN.
send_numbered :: proc(t: ^testing.T, c: ^tw.Cli, n: int) {
	num := fmt.aprintf("%d", n)
	defer delete(num)
	msg := strings.concatenate({`{"event":"chat","data":{"text":"msg`, num, `"}}`})
	defer delete(msg)
	tw.send_text(t, c, msg)
}

// until_numbered reads until the chat frame of msgN arrives; caller deletes the frame.
until_numbered :: proc(t: ^testing.T, c: ^tw.Cli, n: int) -> string {
	num := fmt.aprintf("%d", n)
	defer delete(num)
	needle := strings.concatenate({`"text":"msg`, num, `"`})
	defer delete(needle)
	return tw.until_text(t, c, needle)
}

// read_chat_texts collects chat texts until a quiet timeout; caller deletes the strings and members.
read_chat_texts :: proc(t: ^testing.T, c: ^tw.Cli, want_count: int) -> (texts: [dynamic]string, last_seq: u64, members: string) {
	texts.allocator = context.allocator
	// A short timeout ends the collect; the 5 s default is restored at the end.
	tw.set_timeout_ms(c, 400)
	for len(texts) < want_count {
		frame, got := tw.try_next_text(c)
		if !got {
			break
		}
		if strings.contains(frame, `"event":"members"`) {
			delete(members)
			members = strings.clone(frame)
		}
		if strings.contains(frame, `"event":"chat"`) {
			text, tok := tw.string_field(frame, "text")
			testing.expect(t, tok, "chat text field")
			append(&texts, strings.clone(text))
			if seq, sok := tw.field_u64(frame, "seq"); sok {
				last_seq = seq
			}
		}
		delete(frame)
	}
	tw.set_timeout_ms(c, 5000)
	return texts, last_seq, members
}

// free_texts deletes collected strings and their slice.
free_texts :: proc(texts: [dynamic]string) {
	for text in texts {
		delete(text)
	}
	delete(texts)
}

@(test)
test_chat_rooms_presence_history_and_reconnect :: proc(t: ^testing.T) {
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
	testing.expect(t, strings.contains(body, "<title>Chat</title>"), "chat page served")
	delete(body)

	a, aok := tw.open(t, rs.port, "/live/general")
	defer tw.close(&a)
	b, bok := tw.open(t, rs.port, "/live/general")
	defer tw.close(&b)
	d, dok := tw.open(t, rs.port, "/live/other")
	defer tw.close(&d)
	if !aok || !bok || !dok {
		return
	}
	join_room(t, &a, "ada", 0)
	you_a := tw.until_text(t, &a, `"event":"you"`)
	delete(you_a)
	join_room(t, &b, "bob", 0)
	you_b := tw.until_text(t, &b, `"event":"you"`)
	bob_id, id_ok := tw.field_u64(you_b, "id")
	testing.expect(t, id_ok && bob_id > 0, "bob presence id")
	delete(you_b)
	ada_sees_bob := tw.until_text(t, &a, `"name":"bob"`)
	testing.expect(t, strings.contains(ada_sees_bob, `"event":"presence"`), "bob joined, presence frame")
	delete(ada_sees_bob)

	for n in 1 ..= 3 {
		send_numbered(t, &a, n)
	}
	seq3: u64
	for n in 1 ..= 3 {
		frame := until_numbered(t, &b, n)
		if n == 3 {
			seq3, _ = tw.field_u64(frame, "seq")
		}
		delete(frame)
	}
	testing.expect(t, seq3 > 0, "third sequence captured")

	join_room(t, &d, "dan", 0)
	you_d := tw.until_text(t, &d, `"event":"you"`)
	delete(you_d)
	dan_list := tw.until_text(t, &d, `"event":"members"`)
	testing.expect(t, strings.contains(dan_list, `"name":"dan"`), "dan alone in other room")
	delete(dan_list)

	tw.close(&b)
	left_needle := fmt.aprintf(`"left":[%d]`, bob_id)
	defer delete(left_needle)
	left := tw.until_text(t, &a, left_needle)
	delete(left)

	send_numbered(t, &a, 4)
	send_numbered(t, &a, 5)

	b2, b2ok := tw.open(t, rs.port, "/live/general")
	defer tw.close(&b2)
	if !b2ok {
		return
	}
	join_room(t, &b2, "bob", seq3)
	missed, missed_last, missed_members := read_chat_texts(t, &b2, 2)
	defer free_texts(missed)
	defer delete(missed_members)
	testing.expect_value(t, len(missed), 2)
	if len(missed) == 2 {
		testing.expect_value(t, missed[0], "msg4")
		testing.expect_value(t, missed[1], "msg5")
	}
	testing.expect_value(t, missed_last, seq3 + 2)

	send_numbered(t, &a, 6)
	tw.set_timeout_ms(&d, 700)
	_, d_got := tw.try_next_text(&d)
	testing.expect(t, !d_got, "other room got nothing")
	tw.set_timeout_ms(&d, 5000)

	for n in 7 ..= 60 {
		send_numbered(t, &a, n)
	}
	// Ada's own copy of msg60 proves every flood message was stored and published.
	last := until_numbered(t, &a, 60)
	delete(last)

	c, cok := tw.open(t, rs.port, "/live/general")
	defer tw.close(&c)
	if !cok {
		return
	}
	join_room(t, &c, "cid", 0)
	snap, _, members := read_chat_texts(t, &c, 50)
	defer free_texts(snap)
	defer { if len(members) > 0 { delete(members) } }
	testing.expect_value(t, len(snap), 50)
	if len(snap) == 50 {
		testing.expect_value(t, snap[0], "msg11")
		testing.expect_value(t, snap[49], "msg60")
	}
	// The members frame can land before or after the snapshot chats; the collect above keeps it.
	if len(members) == 0 {
		members = tw.until_text(t, &c, `"event":"members"`)
	}
	testing.expect(t, strings.contains(members, `"name":"ada"`), "ada online")
	testing.expect(t, strings.contains(members, `"name":"bob"`), "bob online")
	testing.expect(t, strings.contains(members, `"name":"cid"`), "cid online")

	bad, badok := tw.open(t, rs.port, "/live/general")
	defer tw.close(&bad)
	if badok {
		join_room(t, &bad, "bad name!", 0)
		code := 0
		for _ in 0 ..< 10 {
			opcode, payload, got := tw.read_frame(&bad)
			if !got || opcode == 8 {
				if got && len(payload) >= 2 {
					code = int(payload[0]) << 8 | int(payload[1])
				}
				break
			}
		}
		testing.expect_value(t, code, 1008)
	}

	pad, perr := strings.repeat("x", 501)
	testing.expect(t, perr == nil, "pad made")
	defer delete(pad)
	send_chat(t, &a, pad)
	too_long := tw.until_text(t, &a, "1..500", 300)
	delete(too_long)
}
