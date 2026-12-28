package realtime

import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// Rc_Pub_Job carries one publisher thread of the recent-during-join test.
Rc_Pub_Job :: struct {
	app: ^ono.App(Rt_State),
	mu:  sync.Mutex,
	stop: bool,
}

// rc_pub_stop reads the stop flag of a publisher job.
rc_pub_stop :: proc(job: ^Rc_Pub_Job) -> bool {
	sync.mutex_lock(&job.mu)
	defer sync.mutex_unlock(&job.mu)
	return job.stop
}

// rc_publisher publishes numbered ticks until stopped.
rc_publisher :: proc(data: rawptr) {
	job := cast(^Rc_Pub_Job)data
	for n := 1; ; n += 1 {
		if rc_pub_stop(job) {
			return
		}
		_ = publish(job.app, "prices/A", "tick", Rt_Ack{count = i32(n)})
		time.sleep(time.Millisecond)
	}
}

@(test)
test_topic_recent_newcomer_then_live :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 10, recent = 3}, "prices/*", ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "prices/A") + 1
	first_texts := [3]string{"m1", "m2", "m3"}
	for text in first_texts {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = text}), "publish kept")
	}
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m4"}), "publish kept")
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m5"}), "publish kept")
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_join_send(t, &c, "prices/A", "")
	rt_expect_tick_seq(t, &c, "prices/A", base + 2, `{"text":"m3"}`)
	rt_expect_tick_seq(t, &c, "prices/A", base + 3, `{"text":"m4"}`)
	rt_expect_tick_seq(t, &c, "prices/A", base + 4, `{"text":"m5"}`)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m6"}), "live publish")
	rt_expect_tick_seq(t, &c, "prices/A", base + 5, `{"text":"m6"}`)
	rt_expect_none(t, &c)
}

@(test)
test_topic_recent_zero_keeps_live_only :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 10}, "prices/*", ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "m1"}), "publish kept")
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_join_send(t, &c, "prices/A", "")
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_none(t, &c)
}

@(test)
test_topic_recent_newest_keys :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 20, recent = 2, slow = .Newest}, "prices/*", ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "prices/A") + 1
	keys := [5]string{"AAA", "BBB", "AAA", "BBB", "CCC"}
	for key, i in keys {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Price{v = i64(i + 1)}, key), "keyed publish")
	}
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_join_send(t, &c, "prices/A", "")
	// Newest per key is AAA=3, BBB=4, CCC=5; recent=2 keeps the newest two of those.
	rt_expect_tick_seq(t, &c, "prices/A", base + 3, `{"v":4,"pad":""}`)
	rt_expect_tick_seq(t, &c, "prices/A", base + 4, `{"v":5,"pad":""}`)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_none(t, &c)
}

@(test)
test_topic_recent_after_reset :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 3, recent = 2}, "prices/*", ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "prices/A") + 1
	for i in 1 ..= 6 {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Ack{count = i32(i)}), "publish kept")
	}
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(base)
	defer delete(since_text)
	rt_join_send(t, &c, "prices/A", since_text)
	rt_expect_reset_seq(t, &c, "prices/A", base + 5)
	rt_expect_tick_seq(t, &c, "prices/A", base + 4, `{"count":5}`)
	rt_expect_tick_seq(t, &c, "prices/A", base + 5, `{"count":6}`)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"gap"}}`)
	testing.expect(t, publish(&app, "prices/A", "tick", Rt_Ack{count = 7}), "live after reset")
	rt_expect_tick_seq(t, &c, "prices/A", base + 6, `{"count":7}`)
}

@(test)
test_topic_recent_leaves_valid_since_alone :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 10, recent = 3}, "prices/*", ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	base := rt_topic_newest(t, rs.port, "prices/A") + 1
	all_texts := [5]string{"m1", "m2", "m3", "m4", "m5"}
	for text in all_texts {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = text}), "publish kept")
	}
	c, cok := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	since_text := rt_u64_text(base + 2)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_expect_tick_seq(t, &c, "prices/A", base + 3, `{"text":"m4"}`)
	rt_expect_tick_seq(t, &c, "prices/A", base + 4, `{"text":"m5"}`)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_none(t, &c)

	c2, cok2 := rt_open(t, rs.port, "/live/2")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	since_text = rt_u64_text(base + 4)
	rt_join_send(t, &c2, "prices/A", since_text)
	delete(since_text)
	rt_expect_text(t, &c2, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_none(t, &c2)
}

@(test)
test_topic_recent_during_publishes_on_many_loops :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_topic_begin(t, &app, Topic{history = 100, recent = 5}, "prices/*", ono.Ws_Options{}, 4)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	job := new(Rc_Pub_Job)
	testing.expect(t, job != nil, "publisher job made")
	if job == nil {
		return
	}
	job.app = &app
	th := thread.create_and_start_with_data(rawptr(job), rc_publisher)
	testing.expect(t, th != nil, "publisher thread started")
	// Let the history fill before the first join.
	time.sleep(100 * time.Millisecond)
	for join_round in 0 ..< 3 {
		_ = join_round
		c, cok := rt_open(t, rs.port, "/live/1")
		if !cok {
			break
		}
		rt_join_send(t, &c, "prices/A", "")
		_ = net.set_option(c.sock, .Receive_Timeout, 300 * time.Millisecond)
		prev_seq: u64
		count := 0
		joined := false
		deadline := time.tick_now()
		for count < 40 && time.tick_since(deadline) < 5 * time.Second {
			opcode, payload, got := rt_read_frame(&c)
			if !got {
				if joined {
					break
				}
				continue
			}
			if opcode != 1 {
				continue
			}
			text := string(payload)
			if seq, sok := rt_field_u64(text, "seq"); sok {
				if count > 0 {
					testing.expectf(t, seq == prev_seq + 1, "contiguous seq %d after %d", seq, prev_seq)
				}
				prev_seq = seq
				count += 1
			} else if strings.contains(text, `"event":"joined"`) {
				joined = true
			}
		}
		testing.expectf(t, count >= 15, "newcomer saw recent plus live ticks, got %d", count)
		rt_close_cli(&c)
	}
	sync.mutex_lock(&job.mu)
	job.stop = true
	sync.mutex_unlock(&job.mu)
	if th != nil {
		thread.join(th)
		thread.destroy(th)
	}
	free(job)
}

@(test)
test_topic_recent_above_history_is_startup_error :: proc(t: ^testing.T) {
	cfgs := [2]Topic{{history = 2, recent = 3}, {history = 2, recent = -1}}
	for cfg in cfgs {
		app := ono.app_init(Rt_State, Rt_State{})
		topic(&app, "prices/*", cfg)
		testing.expectf(t, len(ono.app_error(&app)) > 0, "recent %d with history %d noted: %s", cfg.recent, cfg.history, ono.app_error(&app))
		ono.app_destroy(&app)
	}
}
