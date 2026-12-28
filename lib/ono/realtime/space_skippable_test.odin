package realtime

import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// SK_BIG_BYTES is the size of one big skippable flood message.
SK_BIG_BYTES :: 32768

// sk_on_flood_all sends v.n big skippable messages to every member.
sk_on_flood_all :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Flood) {
	_ = m
	pad := make([]u8, SK_BIG_BYTES)
	defer delete(pad)
	for &b in pad {
		b = 'a'
	}
	big := Sp_Big{text = string(pad)}
	for _ in 0 ..< int(v.n) {
		_ = space_send_all(sp, "big", big, 0, true)
	}
}

// sk_on_flood_one sends v.n big skippable messages to the first member.
sk_on_flood_one :: proc(sp: ^Live_Space(Sp_State, Sp_Game), m: ^Space_Member(Sp_State, Sp_Game), v: Sp_Flood) {
	_ = m
	if len(sp.members) == 0 {
		return
	}
	pad := make([]u8, SK_BIG_BYTES)
	defer delete(pad)
	for &b in pad {
		b = 'a'
	}
	big := Sp_Big{text = string(pad)}
	for _ in 0 ..< int(v.n) {
		_ = space_send(sp, sp.members[0], "big", big, true)
	}
}

// payload_code reads the close code of a close frame payload, or 0.
payload_code :: proc(payload: []u8) -> int {
	if len(payload) < 2 {
		return 0
	}
	return int(payload[0]) << 8 | int(payload[1])
}

// sk_drain_big reads until the socket is quiet, counting big frames; a close frame fails the test.
sk_drain_big :: proc(t: ^testing.T, c: ^Rt_Cli) -> int {
	big := 0
	_ = net.set_option(c.sock, .Receive_Timeout, 300 * time.Millisecond)
	for {
		opcode, payload, ok := rt_read_frame(c)
		if !ok {
			break
		}
		testing.expectf(t, opcode != 8, "member was closed code=%d reason=%q", payload_code(payload), string(payload))
		if opcode == 1 && strings.contains(string(payload), `"event":"big"`) {
			big += 1
		}
	}
	_ = net.set_option(c.sock, .Receive_Timeout, 15 * time.Second)
	return big
}

// sk_expect_moved reads frames until one moved reply arrives.
sk_expect_moved :: proc(t: ^testing.T, c: ^Rt_Cli) {
	for _ in 0 ..< 100 {
		opcode, payload, ok := rt_read_frame(c)
		testing.expect(t, ok, "a frame arrives in the skippable test")
		if !ok {
			return
		}
		testing.expectf(t, opcode != 8, "member was closed code=%d reason=%q", payload_code(payload), string(payload))
		if opcode == 1 && strings.contains(string(payload), `"event":"moved"`) {
			return
		}
	}
	testing.expect(t, false, "the moved reply arrived")
}

@(test)
test_space_skippable_slow_members_survive_close_rule :: proc(t: ^testing.T) {
	app := ono.app_init(Sp_State, Sp_State{})
	defer ono.app_destroy(&app)
	cfg := sp_cfg_default()
	cfg.on = {space_on("move", sp_on_move), space_on("floodall", sk_on_flood_all), space_on("floodone", sk_on_flood_one)}
	cfg.slow = .Close
	rs, ok := sp_begin(t, &app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 64 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow, sok := rt_open(t, rs.port, "/game/1") // First member: its loop owns the space.
	defer rt_close_cli(&slow)
	sender, fok := rt_open(t, rs.port, "/game/1") // Second member: another loop.
	defer rt_close_cli(&sender)
	if !sok || !fok {
		return
	}
	sp_wait_count(t, &app.state, 1, 2)

	// Skippable flood to all: neither the owner-loop slow member nor the other-loop sender closes.
	// Drain first: a non-skippable reply to a still-full socket would close under .Close, by design.
	rt_send_text(t, &sender, `{"event":"floodall","data":{"n":300,"size":32768}}`)
	time.sleep(time.Second)
	slow_big := sk_drain_big(t, &slow)
	testing.expectf(t, slow_big < 300, "owner-loop slow member kept %d of 300 big frames", slow_big)
	sp_send_move(t, &slow, 1)
	sk_expect_moved(t, &slow)
	sender_big := sk_drain_big(t, &sender)
	testing.expectf(t, sender_big < 300, "other-loop member kept %d of 300 big frames", sender_big)
	sp_send_move(t, &sender, 1)
	sk_expect_moved(t, &sender)

	// Skippable flood to the slow member alone: it stays alive and answers the next move.
	rt_send_text(t, &sender, `{"event":"floodone","data":{"n":300,"size":32768}}`)
	time.sleep(time.Second)
	one_big := sk_drain_big(t, &slow)
	testing.expectf(t, one_big < 300, "slow member kept %d of 300 one-to-one big frames", one_big)
	sp_send_move(t, &slow, 2)
	sk_expect_moved(t, &slow)
}
