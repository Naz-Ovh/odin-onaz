package main

import "core:strings"
import "core:testing"
import "onaz:ono"
import "onaz:ono/realtime"
import tw "onaz:../examples/realtime/testws"

// Tick_Big is one fat tick for the slow reader test; the demo publisher sends Price instead.
Tick_Big :: struct {
	cents: i64,
	pad:   string,
}

// join_symbol sends one join for a price topic.
join_symbol :: proc(t: ^testing.T, c: ^tw.Cli, topic: string) {
	msg := strings.concatenate({`{"event":"join","data":{"topic":"`, topic, `","since":0}}`})
	defer delete(msg)
	tw.send_text(t, c, msg)
}

@(test)
test_prices_thread_ticks_and_slow_reader_gets_newest :: proc(t: ^testing.T) {
	app := ono.app_init(State, make_state())
	defer ono.app_destroy(&app)
	setup(&app)
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)

	status, page_body := tw.http_get(t, rs.port, "/")
	testing.expect_value(t, status, 200)
	testing.expect(t, strings.contains(page_body, "<title>Prices</title>"), "prices page served")
	delete(page_body)

	fast, fok := tw.open(t, rs.port, "/live")
	defer tw.close(&fast)
	if !fok {
		return
	}
	for topic in TOPICS {
		join_symbol(t, &fast, topic)
	}
	th := begin_publisher(&app) // First round goes to the joined fast reader.
	defer end_publisher(&app, th)
	seen: [4]bool
	for _ in 0 ..< 100 {
		frame := tw.next_text(t, &fast)
		for topic, i in TOPICS {
			if strings.contains(frame, topic) {
				seen[i] = true
			}
		}
		delete(frame)
		if seen[0] && seen[1] && seen[2] && seen[3] {
			break
		}
	}
	testing.expect(t, seen[0] && seen[1] && seen[2] && seen[3], "one tick per symbol")

	slow, sok := tw.open(t, rs.port, "/live")
	defer tw.close(&slow)
	if !sok {
		return
	}
	join_symbol(t, &slow, "prices/AAPL")

	pad, perr := strings.repeat("x", 8192)
	testing.expect(t, perr == nil, "pad made")
	defer delete(pad)
	for v in 1 ..= 4000 {
		_ = realtime.publish(&app, "prices/AAPL", "tick", Tick_Big{cents = 10000 + i64(v), pad = pad}, "AAPL")
	}
	_ = realtime.publish(&app, "prices/AAPL", "tick", Tick_Big{cents = 999999, pad = pad}, "AAPL")

	seen_sentinel := false
	count := 0
	for _ in 0 ..< 4000 {
		opcode, payload, ok := tw.read_frame(&slow)
		testing.expect(t, ok, "slow reader frame arrives")
		if !ok {
			break
		}
		if opcode != 1 {
			continue
		}
		text := string(payload)
		if !strings.contains(text, `"topic":"prices/AAPL"`) {
			continue
		}
		count += 1
		if cents, cok := tw.field_i64(text, "cents"); cok && cents == 999999 {
			seen_sentinel = true
			break
		}
	}
	testing.expect(t, seen_sentinel, "slow reader got the newest tick")
	testing.expectf(t, count < 2000, "slow reader skipped ticks, read %d of about 4000", count)
}
