package loop

import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(private)
SF_FILE_SIZE :: 12 * 1024 * 1024

@(private)
SF_START :: i64(777_777)

@(private)
SF_LENGTH :: i64(SF_FILE_SIZE - 1_000_000)

@(private)
sf_byte :: proc(index: i64) -> u8 {
	return u8(((index * 131 + 17) % 251 + 251) % 251)
}

@(private)
SF_State :: struct {
	t:             ^testing.T,
	path:          string,
	listener:      Socket,
	client:        Socket,
	file:          ^os.File,
	offset:        i64,
	remaining:     i64,
	got:           i64,
	backpressures: int,
	closed_client: bool,
}

@(private)
sf_cleanup_file :: proc(st: ^SF_State) {
	if st.file != nil {
		_ = os.close(st.file)
		st.file = nil
	}
}

@(private)
sf_server_pump :: proc(l: ^Loop, s: Socket, st: ^SF_State) {
	for st.remaining > 0 {
		take := min(st.remaining, i64(128 * 1024))
		n, err := sendfile(l, s, st.file, &st.offset, int(take))
		if n > 0 {
			st.remaining -= i64(n)
		}
		if err == .Backpressure {
			st.backpressures += 1
			return
		}
		if err != .None {
			testing.expect_value(st.t, err, .None)
			close(l, s)
			return
		}
		if n <= 0 {
			testing.expectf(st.t, false, "sendfile ended early: %d left", st.remaining)
			close(l, s)
			return
		}
	}
	sf_cleanup_file(st)
	if serr := shutdown(l, s); serr != .None {
		close(l, s)
	}
}

@(private)
sf_server_open :: proc(l: ^Loop, s: Socket) {
	st := cast(^SF_State)l.user_data
	testing.expect_value(st.t, set_tcp_cork(l, s, true), .None)
	testing.expect_value(st.t, set_tcp_cork(l, s, false), .None)
	f, err := os.open(st.path)
	if err != nil || f == nil {
		testing.expectf(st.t, err == nil, "open temp file failed: %v", err)
		close(l, s)
		return
	}
	st.file = f
	st.offset = SF_START
	st.remaining = SF_LENGTH
	sf_server_pump(l, s, st)
}

@(private)
sf_server_writable :: proc(l: ^Loop, s: Socket) {
	st := cast(^SF_State)l.user_data
	sf_server_pump(l, s, st)
}

@(private)
sf_server_close :: proc(l: ^Loop, s: Socket) {
	st := cast(^SF_State)l.user_data
	sf_cleanup_file(st)
}

@(private)
sf_client_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	st := cast(^SF_State)l.user_data
	if st.got + i64(len(data)) > SF_LENGTH {
		testing.expectf(st.t, false, "received too many bytes: %d", st.got + i64(len(data)))
		st.got = SF_LENGTH + 1
		return
	}
	for b, i in data {
		want := sf_byte(SF_START + st.got + i64(i))
		if b != want {
			testing.expectf(st.t, false, "byte mismatch at %d: got %d want %d",
				st.got + i64(i), b, want)
			st.got = SF_LENGTH + 1
			return
		}
	}
	st.got += i64(len(data))
}

@(test)
test_loop_sendfile_loopback_backpressure_and_bounds :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	f, ferr := os.create_temp_file("", "onaz-loop-sendfile-*")
	if !testing.expectf(t, ferr == nil && f != nil, "temp file: %v", ferr) {
		return
	}
	path := strings.clone(os.name(f))
	defer delete(path)
	defer _ = os.remove(path)
	chunk := make([]u8, 64 * 1024)
	defer delete(chunk)
	base: i64 = 0
	write_ok := true
	for base < SF_FILE_SIZE {
		take := min(i64(len(chunk)), i64(SF_FILE_SIZE) - base)
		for &b, i in chunk[:int(take)] {
			b = sf_byte(base + i64(i))
		}
		written := 0
		for written < int(take) {
			n, werr := os.write(f, chunk[written:int(take)])
			if werr != nil || n <= 0 {
				write_ok = false
				break
			}
			written += n
		}
		if !write_ok {
			break
		}
		base += take
	}
	_ = os.close(f)
	if !testing.expect(t, write_ok, "write temp file failed") {
		return
	}

	l: Loop
	if !testing.expect_value(t, loop_init(&l, 8, 0, allocator), .None) {
		return
	}
	st := SF_State{t = t, path = path}
	l.user_data = &st
	server_ctx := Context{
		max_backpressure = 4096,
		on_open           = sf_server_open,
		on_writable       = sf_server_writable,
		on_close          = sf_server_close,
	}
	client_ctx := Context{on_data = sf_client_data}
	ep := net.Endpoint{address = net.IP4_Loopback}
	listener, lerr := listen(&l, &server_ctx, ep, false)
	if !testing.expect_value(t, lerr, .None) {
		loop_destroy(&l)
		return
	}
	st.listener = listener
	port, perr := local_port(&l, listener)
	if !testing.expect_value(t, perr, .None) {
		close(&l, listener)
		loop_destroy(&l)
		return
	}
	client, cerr := connect(&l, &client_ctx, net.Endpoint{address = net.IP4_Loopback, port = port})
	if !testing.expect_value(t, cerr, .None) {
		close(&l, listener)
		loop_destroy(&l)
		return
	}
	st.client = client

	start := time.tick_now()
	for l.active > 0 && time.tick_diff(start, time.tick_now()) < 20 * time.Second {
		if err := loop_run_once(&l, 1000); err != .None {
			testing.expect_value(t, err, .None)
			break
		}
		if !st.closed_client && st.got == SF_LENGTH {
			st.closed_client = true
			close(&l, listener)
			close(&l, client)
		}
	}
	if l.active > 0 {
		loop_destroy(&l)
	} else {
		loop_destroy(&l)
	}
	testing.expect_value(t, st.got, SF_LENGTH)
	testing.expect(t, st.backpressures > 0, "expected sendfile backpressure")
	testing.expect_value(t, st.offset, SF_START + SF_LENGTH)
	testing.expect(t, st.file == nil)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_loop_sendfile_invalid_and_cork_noop :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 4, 0), .None) {
		return
	}
	defer loop_destroy(&l)
	ctx := Context{}
	a, b, err := socket_pair(&l, &ctx, &ctx)
	testing.expect_value(t, err, .None)
	if err != .None {
		return
	}
	for _ in 0 ..< 2 {
		_ = loop_run_once(&l, 10)
	}
	// Unix socket pairs accept TCP cork calls as a no-op.
	testing.expect_value(t, set_tcp_cork(&l, a, true), .None)
	testing.expect_value(t, set_tcp_cork(&l, a, false), .None)
	testing.expect_value(t, set_tcp_cork(&l, Socket(123456), true), .Invalid)
	off: i64
	n, serr := sendfile(&l, a, nil, &off, 16)
	testing.expect_value(t, n, 0)
	testing.expect_value(t, serr, .Invalid)
	close(&l, a)
	close(&l, b)
}
