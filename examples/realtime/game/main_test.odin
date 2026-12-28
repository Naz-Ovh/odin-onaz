package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import "onaz:ono"
import tw "onaz:../examples/realtime/testws"

// send_move sends one direction to the game server.
send_move :: proc(t: ^testing.T, c: ^tw.Cli, dx, dy: int) {
	dx_text := fmt.aprintf("%d", dx)
	defer delete(dx_text)
	dy_text := fmt.aprintf("%d", dy)
	defer delete(dy_text)
	msg := strings.concatenate({`{"event":"move","data":{"dx":`, dx_text, `,"dy":`, dy_text, `}}`})
	defer delete(msg)
	tw.send_text(t, c, msg)
}

// player_x reads the x of one player id in a players frame.
player_x :: proc(frame: string, id: u64) -> (i32, bool) {
	id_text := fmt.aprintf("%d", id)
	defer delete(id_text)
	marker := strings.concatenate({`"id":`, id_text, `,"x":`})
	defer delete(marker)
	idx := strings.index(frame, marker)
	if idx < 0 {
		return 0, false
	}
	rest := frame[idx + len(marker):]
	end := 0
	for end < len(rest) && rest[end] >= '0' && rest[end] <= '9' {
		end += 1
	}
	if end == 0 {
		return 0, false
	}
	n, ok := strconv.parse_i64_of_base(rest[:end], 10)
	return i32(n), ok
}

// first_you reads frames until one players message carries a nonzero you.
first_you :: proc(t: ^testing.T, c: ^tw.Cli) -> u64 {
	for _ in 0 ..< 200 {
		opcode, payload, ok := tw.read_frame(c)
		testing.expect(t, ok, "a players frame arrives")
		if !ok || opcode != 1 {
			continue
		}
		if you, yok := tw.field_u64(string(payload), "you"); yok && you > 0 {
			return you
		}
	}
	testing.expect(t, false, "no you in players messages")
	return 0
}

// wait_x_gt reads players frames until the x of id exceeds threshold.
wait_x_gt :: proc(t: ^testing.T, c: ^tw.Cli, id: u64, threshold: i32, max_frames := 400) -> i32 {
	for _ in 0 ..< max_frames {
		opcode, payload, ok := tw.read_frame(c)
		testing.expect(t, ok, "a players frame arrives")
		if !ok || opcode != 1 {
			continue
		}
		if x, xok := player_x(string(payload), id); xok && x > threshold {
			return x
		}
	}
	testing.expectf(t, false, "x of %d never exceeded %d", id, threshold)
	return threshold
}

// wait_x_lt reads players frames until the x of id is below threshold.
wait_x_lt :: proc(t: ^testing.T, c: ^tw.Cli, id: u64, threshold: i32, max_frames := 200) -> i32 {
	for _ in 0 ..< max_frames {
		opcode, payload, ok := tw.read_frame(c)
		testing.expect(t, ok, "a players frame arrives")
		if !ok || opcode != 1 {
			continue
		}
		if x, xok := player_x(string(payload), id); xok && x < threshold {
			return x
		}
	}
	testing.expectf(t, false, "x of %d never went below %d", id, threshold)
	return threshold
}

// wait_x_eq reads players frames until the x of id equals want.
wait_x_eq :: proc(t: ^testing.T, c: ^tw.Cli, id: u64, want: i32, max_frames := 600) -> i32 {
	for _ in 0 ..< max_frames {
		opcode, payload, ok := tw.read_frame(c)
		testing.expect(t, ok, "a players frame arrives")
		if !ok || opcode != 1 {
			continue
		}
		if x, xok := player_x(string(payload), id); xok && x == want {
			return x
		}
	}
	testing.expectf(t, false, "x of %d never reached %d", id, want)
	return want
}

@(test)
test_game_server_moves_dots_and_bounds_them :: proc(t: ^testing.T) {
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
	testing.expect(t, strings.contains(body, "<title>Game</title>"), "game page served")
	delete(body)

	a, aok := tw.open(t, rs.port, "/game/1")
	b, bok := tw.open(t, rs.port, "/game/1")
	if !aok || !bok {
		tw.close(&a)
		tw.close(&b)
		return
	}
	you_a := first_you(t, &a)
	x0: i32
	found_x0 := false
	for _ in 0 ..< 200 {
		opcode, payload, ok := tw.read_frame(&b)
		if !ok || opcode != 1 {
			continue
		}
		if x, xok := player_x(string(payload), you_a); xok {
			x0 = x
			found_x0 = true
			break
		}
	}
	testing.expect(t, found_x0, "b saw a first")
	send_move(t, &a, 1, 0)
	wait_x_gt(t, &b, you_a, x0)

	// Seventeen players in all: the last one must move too (positions live in member_data).
	clients: [dynamic]tw.Cli
	clients.allocator = context.allocator
	defer {
		for i in 0 ..< len(clients) {
			tw.close(&clients[i])
		}
		delete(clients)
	}
	append(&clients, a)
	append(&clients, b)
	for i in 2 ..< 17 {
		_ = i
		c, cok := tw.open(t, rs.port, "/game/1")
		testing.expect(t, cok, "extra player joined")
		if !cok {
			break
		}
		append(&clients, c)
	}
	last := &clients[len(clients) - 1]
	you_last := first_you(t, last)
	x_last0: i32
	found_last := false
	for _ in 0 ..< 200 {
		opcode, payload, ok := tw.read_frame(last)
		if !ok || opcode != 1 {
			continue
		}
		if x, xok := player_x(string(payload), you_last); xok {
			x_last0 = x
			found_last = true
			break
		}
	}
	testing.expect(t, found_last, "last player position seen")
	send_move(t, last, 1, 0)
	wait_x_gt(t, last, you_last, x_last0)

	// The server clamps positions to the world and clamps wild directions to -1..1.
	wait_x_eq(t, last, you_last, WORLD_W)
	send_move(t, last, -9999, 0)
	wait_x_lt(t, last, you_last, WORLD_W)
}
