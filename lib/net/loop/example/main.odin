package main

import "core:fmt"
import "core:net"
import "core:os"
import io "onaz:net/loop"

State :: struct {
	listener: io.Socket,
	got: int,
	ok: bool,
}

finish :: proc(l: ^io.Loop, s: io.Socket, err: io.Error) {
	state := cast(^State)l.user_data
	state.ok = err == .None
	io.close(l, state.listener)
}

send_hello :: proc(l: ^io.Loop, s: io.Socket) {
	msg := [5]u8{'h', 'e', 'l', 'l', 'o'}
	if n, err := io.write(l, s, msg[:]); n != 5 || err != .None {
		io.close(l, s)
	}
}

reflect :: proc(l: ^io.Loop, s: io.Socket, data: []u8) {
	if n, err := io.write(l, s, data); n != len(data) || err != .None {
		io.close(l, s)
	}
}

verify :: proc(l: ^io.Loop, s: io.Socket, data: []u8) {
	state := cast(^State)l.user_data
	expected := "hello"
	if len(data) > 5 - state.got || string(data) != expected[state.got:state.got + len(data)] {
		io.close(l, s)
		return
	}
	state.got += len(data)
	if state.got == 5 {
		io.close(l, s)
	}
}

closed :: proc(l: ^io.Loop, s: io.Socket) {
	state := cast(^State)l.user_data
	state.ok = state.got == 5
	io.close(l, state.listener)
}

@(require_results)
exchange :: proc(high: bool) -> (err: io.Error) {
	l: io.Loop
	if e := io.loop_init(&l, 3); e != .None {
		return e
	}
	defer io.loop_destroy(&l)
	msg := [5]u8{'h', 'e', 'l', 'l', 'o'}
	state: State
	l.user_data = &state
	ep := net.Endpoint{address = net.IP4_Loopback}
	server := io.Context{max_backpressure = 1024, on_data = reflect}
	client := io.Context{max_backpressure = 1024, on_open = send_hello, on_data = verify, on_close = closed}
	if high {
		state.listener, err = io.echo_server(&l, ep)
	} else {
		state.listener, err = io.listen(&l, &server, ep)
	}
	if err == .Permission_Denied && !#config(LOOP_REQUIRE_TCP, false) {
		fmt.println("TCP disabled, using a local stream pair")
		if high {
			_ = io.echo_pair(&l, msg[:], finish) or_return
		} else {
			_, _ = io.socket_pair(&l, &client, &server) or_return
		}
	} else if err != .None {
		return err
	} else {
		ep.port = io.local_port(&l, state.listener) or_return
		if high {
			_ = io.echo_client(&l, ep, msg[:], finish) or_return
		} else {
			_ = io.connect(&l, &client, ep) or_return
		}
	}
	if e := io.loop_run(&l); e != .None {
		return e
	}
	if !state.ok {
		return .System
	}
	return .None
}

main :: proc() {
	for high in ([2]bool{true, false}) {
		if err := exchange(high); err != .None {
			fmt.println("echo failed", err)
			os.exit(1)
		}
		fmt.println("hello")
	}
}
