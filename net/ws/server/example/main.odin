package main

// Runnable demo: a loopback echo through the high-level server and
// async client, then the same frame built and parsed through the
// low-level codec procs. Needs no network beyond loopback.

import "core:fmt"
import "core:net"
import "core:os"
import loop "onaz:net/loop"
import wsx "onaz:net/ws/server"
import wc "onaz:net/ws/codec"

State :: struct {
	l:         ^loop.Loop,
	srv:       ^wsx.Server,
	cli_alive: bool,
	done:      bool,
	echoes:    int,
}

srv_msg :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	_ = kind
	res, err := wsx.send_text(c, transmute(string)data)
	fmt.println("server echo:", transmute(string)data, "->", res, err)
}

cli_open :: proc(ud: rawptr, c: ^wsx.Conn) {
	st := cast(^State)ud
	st.cli_alive = true
	_, err := wsx.send_text(c, "hello")
	fmt.println("client sent hello, err:", err)
}

cli_msg :: proc(ud: rawptr, c: ^wsx.Conn, kind: wsx.Message_Kind, data: []u8) {
	st := cast(^State)ud
	_ = kind
	st.echoes += 1
	fmt.println("client got:", transmute(string)data)
	st.done = true
	loop.close(st.l, wsx.server_socket(st.srv))
	wsx.terminate(c)
}

cli_close :: proc(ud: rawptr, c: ^wsx.Conn, code: u16, reason: []u8) {
	st := cast(^State)ud
	st.cli_alive = false
	fmt.println("client close:", code, transmute(string)reason)
}

main :: proc() {
	l: loop.Loop
	if err := loop.loop_init(&l, 64, size_of(rawptr)); err != .None {
		fmt.println("loop_init:", err)
		os.exit(1)
	}
	defer loop.loop_destroy(&l)
	st: State
	st.l = &l
	srv, serr := wsx.listen(
		&l,
		net.Endpoint{address = net.IP4_Loopback},
		wsx.Server_Options{
			handlers = wsx.Handlers{on_message = srv_msg, user_data = &st},
		},
	)
	if serr != .None {
		fmt.println("listen:", serr)
		os.exit(1)
	}
	st.srv = srv
	defer wsx.server_destroy(srv)
	port, perr := wsx.server_local_port(srv)
	if perr != .None {
		fmt.println("local_port:", perr)
		os.exit(1)
	}
	cli, cerr := wsx.connect(
		&l,
		net.Endpoint{address = net.IP4_Loopback, port = port},
		"127.0.0.1",
		"/echo",
		wsx.Client_Options{
			handlers = wsx.Handlers{on_open = cli_open, on_message = cli_msg, on_close = cli_close, user_data = &st},
		},
	)
	if cerr != .None {
		fmt.println("connect:", cerr)
		os.exit(1)
	}
	for _ in 0 ..< 200 {
		if st.done {
			break
		}
		if err := loop.loop_run_once(&l, 20); err != .None {
			fmt.println("run_once:", err)
			os.exit(1)
		}
	}
	if !st.done {
		fmt.println("echo did not complete")
		if st.cli_alive {
			wsx.terminate(cli)
		}
		os.exit(1)
	}
	// Low-level: build one masked client frame and parse it back
	// with a fresh server-role codec, entirely in memory.
	srv_codec: wc.Codec
	if cerr := wc.codec_init(&srv_codec, .Server, wc.OPTS_DEFAULT); cerr != .None {
		fmt.println("codec_init:", cerr)
		os.exit(1)
	}
	defer wc.codec_destroy(&srv_codec)
	cli_codec: wc.Codec
	if cerr := wc.codec_init(&cli_codec, .Client, wc.OPTS_DEFAULT); cerr != .None {
		fmt.println("codec_init client:", cerr)
		os.exit(1)
	}
	defer wc.codec_destroy(&cli_codec)
	frame: [64]u8
	n, werr := wc.encode_message(&cli_codec, frame[:], .Text, transmute([]u8)string("low-level"), wc.generate_mask_key())
	if werr != .None {
		fmt.println("encode_message:", werr)
		os.exit(1)
	}
	consumed, ev, ferr := wc.feed(&srv_codec, frame[:n])
	if ferr != .None {
		fmt.println("feed:", ferr)
		os.exit(1)
	}
	if msg, ok := ev.(wc.Message); ok {
		fmt.println("codec roundtrip:", transmute(string)msg.data, "consumed:", consumed)
	} else {
		fmt.println("codec roundtrip: no message event")
		os.exit(1)
	}
	fmt.println("ok")
	_ = os.args
	return
}