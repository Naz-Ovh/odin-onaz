package realtime

import "core:net"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono"

// Sp_Burst is one numbered frame of the space batch tests.
Sp_Burst :: struct {
	seq: i32,
}

// sp_burst_bad notes one failed burst send of the batch tests.
sp_burst_bad :: proc(sp: ^Live_Space(Sp_State, Sp_Game), which: int) {
	st := sp_st(sp)
	sync.mutex_lock(&st.mu)
	if which == 0 {
		st.burst_bad += 1
	} else {
		st.big_bad += 1
	}
	sync.mutex_unlock(&st.mu)
}

// sp_on_burst8 sends seq 0 to 7 to every other member in one callback.
sp_on_burst8 :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Burst) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	_ = v
	for seq in 0 ..< 8 {
		if !space_send_all(sp, "burst", Sp_Burst{seq = i32(seq)}, m.id) {
			sp_burst_bad(sp, 0)
		}
	}
}

// sp_on_burst_end sends three notes to everybody, then ends the space in the same callback.
sp_on_burst_end :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Burst) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	_ = m
	_ = v
	for seq in 0 ..< 3 {
		if !space_send_all(sp, "note", Sp_Burst{seq = i32(seq)}) {
			sp_burst_bad(sp, 0)
		}
	}
	_ = space_end(sp)
}

// sp_on_bigburst sends n big binary frames to the other members in one callback.
sp_on_bigburst :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Flood) {
	sp_cb_enter(sp)
	defer sp_cb_exit(sp)
	size := int(v.size)
	if size <= 0 {
		size = 32768
	}
	for seq in 0 ..< int(v.n) {
		data := make([]u8, 4 + size)
		data[0] = u8(seq >> 24)
		data[1] = u8(seq >> 16)
		data[2] = u8(seq >> 8)
		data[3] = u8(seq)
		for i in 4 ..< len(data) {
			data[i] = 'x'
		}
		if !space_send_all_bytes(sp, data, m.id) {
			sp_burst_bad(sp, 1)
		}
		delete(data)
	}
}

// sp_recv_chunk reads one socket chunk. It returns the frame count, whether the chunk held
// nothing but complete frames, and whether the seq fields ran 0, 1, 2 in order.
sp_recv_chunk :: proc(c: ^Rt_Cli, buf: []u8) -> (count: int, whole: bool, ordered: bool) {
	_ = net.set_option(c.sock, .Receive_Timeout, 10 * time.Second)
	n, rerr := net.recv_tcp(c.sock, buf)
	if rerr != nil || n <= 0 {
		return 0, false, false
	}
	chunk := buf[:n]
	ordered = true
	off := 0
	for off < len(chunk) {
		if len(chunk) - off < 2 {
			return count, false, ordered
		}
		length := int(chunk[off + 1] & 0x7f)
		header := 2
		if length == 126 {
			if len(chunk) - off < 4 {
				return count, false, ordered
			}
			length = int(chunk[off + 2]) << 8 | int(chunk[off + 3])
			header = 4
		} else if length == 127 {
			if len(chunk) - off < 10 {
				return count, false, ordered
			}
			length = 0
			for i in 0 ..< 8 {
				length = length << 8 | int(chunk[off + 2 + i])
			}
			header = 10
		}
		if length < 0 || off + header + length > len(chunk) {
			return count, false, ordered
		}
		if int(chunk[off] & 0x0f) != 1 {
			return count, false, ordered
		}
		seq, sok := rt_field_u64(string(chunk[off + header:off + header + length]), "seq")
		if !sok || int(seq) != count {
			ordered = false
		}
		count += 1
		off += header + length
	}
	return count, off == len(chunk), ordered
}

@(test)
test_space_burst_one_turn_one_chunk :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("burst", sp_on_burst8)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	sender, sok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&sender)
	receiver, rok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&receiver)
	if !sok || !rok {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)
	testing.expect_value(t, len(receiver.inbuf), 0)
	rt_send_text(t, &sender, `{"event":"burst","data":{"seq":0}}`)
	buf: [4096]u8
	// One recv must bring all 8 frames of the turn, in order, and nothing else.
	count, whole, ordered := sp_recv_chunk(&receiver, buf[:])
	testing.expect(t, whole, "the burst chunk held only complete frames")
	testing.expect(t, ordered, "the burst frames arrived in order")
	testing.expect_value(t, count, 8)
	// The sender itself got nothing of its burst.
	testing.expect_value(t, len(sender.inbuf), 0)
	_ = net.set_option(sender.sock, .Receive_Timeout, 300 * time.Millisecond)
	one: [16]u8
	n, rerr := net.recv_tcp(sender.sock, one[:])
	testing.expectf(t, rerr != nil && n == 0, "the sender received its own burst: %d bytes", n)
	sync.mutex_lock(&app.state.mu)
	bad := app.state.burst_bad
	sync.mutex_unlock(&app.state.mu)
	testing.expect_value(t, bad, 0)
}

@(test)
test_space_burst_then_end_order :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("burstend", sp_on_burst_end)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&b)
	if !aok || !bok {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)
	rt_send_text(t, &a, `{"event":"burstend","data":{"seq":0}}`)
	// Both members get the three notes in order, then the close of the ended space.
	for cli in ([2]^Rt_Cli{&a, &b}) {
		for seq in 0 ..< 3 {
			got := rt_next_text(t, cli)
			v, vok := rt_field_u64(got, "seq")
			testing.expect(t, vok && int(v) == seq, "a note arrives in order before the close")
		}
		testing.expect_value(t, rt_expect_close(t, cli), 1001)
	}
	sp_wait_count(t, &app.state, 3, 1)
	sync.mutex_lock(&app.state.mu)
	bad := app.state.burst_bad
	sync.mutex_unlock(&app.state.mu)
	testing.expect_value(t, bad, 0)
}

@(test)
test_space_bigburst_over_one_mib_one_turn :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("bigburst", sp_on_bigburst)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	sender, sok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&sender)
	receiver, rok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&receiver)
	if !sok || !rok {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)
	rt_send_text(t, &sender, `{"event":"bigburst","data":{"n":40,"size":32768}}`)
	for seq in 0 ..< 40 {
		opcode, payload, read_ok := rt_read_frame(&receiver)
		testing.expect(t, read_ok && opcode == 2, "a big frame arrives")
		if !read_ok {
			break
		}
		testing.expect_value(t, len(payload), 4 + 32768)
		got := int(payload[0]) << 24 | int(payload[1]) << 16 | int(payload[2]) << 8 | int(payload[3])
		testing.expect_value(t, got, seq)
		testing.expectf(t, payload[4] == 'x' && payload[len(payload) - 1] == 'x', "big frame %d is intact", seq)
	}
	sync.mutex_lock(&app.state.mu)
	bad := app.state.big_bad
	sync.mutex_unlock(&app.state.mu)
	testing.expect_value(t, bad, 0)
}

@(test)
test_space_loop_stop_after_burst :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("burst", sp_on_burst8)}
	cfg.idle_seconds = 60
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	sender, sok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&sender)
	receiver, rok := rt_open(t, rs.port, "/game/1")
	defer rt_close_cli(&receiver)
	if !sok || !rok {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)
	rt_send_text(t, &sender, `{"event":"burst","data":{"seq":0}}`)
	for seq in 0 ..< 8 {
		got := rt_next_text(t, &receiver)
		v, vok := rt_field_u64(got, "seq")
		testing.expect(t, vok && int(v) == seq, "a burst frame arrives before the stop")
	}
	// The own outbox buffer stays with its loop now. Stopping must finish the space and
	// drop that kept buffer cleanly; the test memory check catches any leak.
	ono.stop(&rs)
	sync.mutex_lock(&app.state.mu)
	closes := app.state.closes
	stops := app.state.stops
	sync.mutex_unlock(&app.state.mu)
	testing.expect_value(t, closes, 2)
	testing.expect_value(t, stops, 1)
}
