#+build linux
package loop

import "core:os"
import "core:testing"
import "core:time"

@(private)
Unix_State :: struct {
	t:            ^testing.T,
	listener:     Socket,
	accepted:     int,
	done:         int,
}

@(private)
Unix_Client :: struct {
	got: int,
}

@(private)
unix_must :: proc(t: ^testing.T, err: Error, loc := #caller_location) {
	testing.expect_value(t, err, .None, loc)
}

@(private)
unix_client_open :: proc(l: ^Loop, s: Socket) {
	msg := [5]u8{1, 2, 3, 4, 5}
	n, err := write(l, s, msg[:])
	if err != .None || n != len(msg) {
		close(l, s)
		return
	}
	if err2 := shutdown(l, s); err2 != .None {
		close(l, s)
	}
}

@(private)
unix_client_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	msg := [5]u8{1, 2, 3, 4, 5}
	st := cast(^Unix_Client)socket_ext(l, s)
	if len(data) > len(msg) - st.got {
		close(l, s)
		return
	}
	for b, i in data {
		if b != msg[st.got + i] {
			close(l, s)
			return
		}
	}
	st.got += len(data)
	if st.got == len(msg) {
		close(l, s)
	}
}

@(private)
unix_client_close :: proc(l: ^Loop, s: Socket) {
	st := cast(^Unix_State)l.user_data
	st.done += 1
}

@(private)
unix_server_open :: proc(l: ^Loop, s: Socket) {
	st := cast(^Unix_State)l.user_data
	st.accepted += 1
}

@(private)
unix_server_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	n, err := write(l, s, data)
	if err != .None || n != len(data) {
		close(l, s)
	}
}

@(private)
unix_wait_done :: proc(l: ^Loop, st: ^Unix_State, want: int) {
	start := time.tick_now()
	for st.done < want && time.tick_diff(start, time.tick_now()) < 10 * time.Second {
		unix_must(st.t, loop_run_once(l, 100))
	}
	testing.expect_value(st.t, st.done, want)
}

@(private)
unix_drain :: proc(l: ^Loop, t: ^testing.T) {
	start := time.tick_now()
	for l.active > 0 && time.tick_diff(start, time.tick_now()) < 10 * time.Second {
		unix_must(t, loop_run_once(l, 100))
	}
	testing.expect_value(t, l.active, 0)
}

@(test)
unix_listen_echo_multiple :: proc(t: ^testing.T) {
	l: Loop
	unix_must(t, loop_init(&l, 32))
	defer loop_destroy(&l)
	path := "/tmp/onaz-loop-unix-echo.sock"
	_ = os.remove(path)
	defer _ = os.remove(path)
	st := Unix_State{t = t}
	l.user_data = &st
	server := Context{
		max_backpressure = 1024,
		on_open           = unix_server_open,
		on_data           = unix_server_data,
	}
	client := Context{
		ext_size         = size_of(Unix_Client),
		max_backpressure = 1024,
		on_open          = unix_client_open,
		on_data          = unix_client_data,
		on_close         = unix_client_close,
	}
	listener, err := listen_unix(&l, &server, path)
	unix_must(t, err)
	st.listener = listener
	clients :: 4
	for _ in 0 ..< clients {
		_, err = connect_unix(&l, &client, path)
		unix_must(t, err)
	}
	unix_wait_done(&l, &st, clients)
	testing.expect_value(t, st.accepted, clients)
	close(&l, st.listener)
	unix_drain(&l, t)
}

@(test)
unix_invalid_paths :: proc(t: ^testing.T) {
	l: Loop
	unix_must(t, loop_init(&l, 4))
	defer loop_destroy(&l)
	ctx := Context{}
	_, err := listen_unix(&l, &ctx, "")
	testing.expect_value(t, err, .Invalid)
	_, err = connect_unix(&l, &ctx, "")
	testing.expect_value(t, err, .Invalid)
	nul_path := "abc\x00def"
	_, err = listen_unix(&l, &ctx, nul_path)
	testing.expect_value(t, err, .Invalid)
	_, err = connect_unix(&l, &ctx, nul_path)
	testing.expect_value(t, err, .Invalid)
	too_long: [108]u8
	for &b in too_long {
		b = 'a'
	}
	_, err = listen_unix(&l, &ctx, string(too_long[:]))
	testing.expect_value(t, err, .Invalid)
	_, err = connect_unix(&l, &ctx, string(too_long[:]))
	testing.expect_value(t, err, .Invalid)
	testing.expect_value(t, l.active, 0)
}

@(test)
unix_close_cleanup :: proc(t: ^testing.T) {
	l: Loop
	unix_must(t, loop_init(&l, 4))
	defer loop_destroy(&l)
	path := "/tmp/onaz-loop-unix-close.sock"
	_ = os.remove(path)
	defer _ = os.remove(path)
	ctx := Context{}
	first, err := listen_unix(&l, &ctx, path)
	unix_must(t, err)
	testing.expect_value(t, l.active, 1)
	close(&l, first)
	testing.expect(t, lookup(&l, first) == nil)
	testing.expect_value(t, l.active, 0)
	unix_must(t, loop_run(&l))
	// POSIX leaves the socket file behind; a second bind fails until unlinked.
	_, err = listen_unix(&l, &ctx, path)
	testing.expect_value(t, err, .System)
	testing.expect_value(t, l.active, 0)
	testing.expect(t, os.remove(path) == nil, "remove socket path")
	second, err2 := listen_unix(&l, &ctx, path)
	unix_must(t, err2)
	close(&l, second)
	testing.expect_value(t, l.active, 0)
}
