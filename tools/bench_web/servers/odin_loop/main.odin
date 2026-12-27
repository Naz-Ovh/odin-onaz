package main

// The bare loop server of the cross-framework benchmark: the same GET / and
// GET /static work as bare-odin, but on onaz:net/loop. One loop thread per
// --loops value, each with its own SO_REUSEPORT listener.

import "base:intrinsics"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:thread"
import "core:time"
import loop "onaz:net/loop"

IN_CAP :: 8192
OUT_CAP :: 16 * 1024
WEEKDAYS := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
MONTHS := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}

// Ext is the per-connection state kept in the loop slot.
Ext :: struct {
	in_len:  int,
	out_len: int,
	out_off: int,
	in_buf:  [IN_CAP]u8,
	out_buf: [OUT_CAP]u8,
}

// Worker is one loop thread with its immutable listener context.
Worker :: struct {
	lp:    loop.Loop,
	ctx:   loop.Context,
	ep:    net.Endpoint,
	ans:   string,
	ready: int,
	err:   loop.Error,
}

@(private)
fail :: proc(msg: string) {
	fmt.eprintln(msg)
	os.exit(1)
}

// build_answer renders the one response every request gets, Date included.
@(private)
build_answer :: proc() -> string {
	buf := make([]u8, 256)
	now := time.now()
	y, mo, d := time.date(now)
	h, mi, s := time.clock(now)
	return fmt.bprintf(buf, "HTTP/1.1 200 OK\r\nDate: %s, %02d %s %d %02d:%02d:%02d GMT\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 13\r\n\r\nHello, World!",
		WEEKDAYS[int(time.weekday(now))], d, MONTHS[int(mo) - 1], y, h, mi, s)
}

// flush_ext writes pending answers; the rest waits for on_writable.
@(private)
flush_ext :: proc(l: ^loop.Loop, s: loop.Socket, x: ^Ext) -> bool {
	for x.out_off < x.out_len {
		n, err := loop.write(l, s, x.out_buf[x.out_off:x.out_len])
		if err == .Backpressure {
			if n > 0 {
				x.out_off += n
			}
			return true
		}
		if err != .None || n <= 0 {
			return false
		}
		x.out_off += n
	}
	x.out_off = 0
	x.out_len = 0
	return true
}

// find_header_end returns the index just past the next blank line, or -1.
// The 16-byte loads read only when 16 bytes remain; the 4-byte load below is
// guarded by the loop condition, so both loads stay inside data.
@(private)
find_header_end :: proc(data: []u8, from: int) -> int #no_bounds_check {
	i := from
	for i + 4 <= len(data) {
		if i + 16 <= len(data) {
			a := intrinsics.unaligned_load((^#simd[16]u8)(raw_data(data)[i:]))
			m := transmute(u16)intrinsics.simd_extract_msbs(intrinsics.simd_lanes_eq(a, #simd[16]u8{0 ..< 16 = '\r'}))
			if m == 0 {
				i += 16
				continue
			}
			i += int(intrinsics.count_trailing_zeros(m))
		}
		if i + 4 <= len(data) && intrinsics.unaligned_load((^u32)(raw_data(data)[i:])) == 0x0a0d0a0d {
			return i + 4
		}
		i += 1
	}
	return -1
}

// answer_heads answers every complete head in data and returns the bytes consumed.
@(private)
answer_heads :: proc(l: ^loop.Loop, s: loop.Socket, x: ^Ext, data: []u8, ans: string) -> (consumed: int, alive: bool) {
	for {
		end := find_header_end(data, consumed)
		if end < 0 {
			return consumed, true
		}
		if end - consumed < 5 || string(data[consumed:][:5]) != "GET /" {
			return consumed, false
		}
		if x.out_len + len(ans) > OUT_CAP {
			if !flush_ext(l, s, x) || x.out_len + len(ans) > OUT_CAP {
				return consumed, false
			}
		}
		copy(x.out_buf[x.out_len:], ans)
		x.out_len += len(ans)
		consumed = end
	}
}

// on_data answers the heads of one received batch; only a cut head is copied.
@(private)
on_data :: proc(l: ^loop.Loop, s: loop.Socket, data: []u8) {
	raw := loop.socket_ext(l, s)
	// The loop user_data points at the worker's answer string.
	ans := cast(^string)l.user_data
	if raw == nil || ans == nil {
		loop.close(l, s)
		return
	}
	x := cast(^Ext)raw
	input := data
	if x.in_len > 0 {
		if len(data) > IN_CAP - x.in_len {
			loop.close(l, s)
			return
		}
		copy(x.in_buf[x.in_len:], data)
		x.in_len += len(data)
		input = x.in_buf[:x.in_len]
	}
	consumed, alive := answer_heads(l, s, x, input, ans^)
	rest := input[consumed:]
	if !alive || len(rest) > IN_CAP {
		loop.close(l, s)
		return
	}
	copy(x.in_buf[:], rest)
	x.in_len = len(rest)
	if !flush_ext(l, s, x) {
		loop.close(l, s)
	}
}

// on_writable resumes a flush that met backpressure.
@(private)
on_writable :: proc(l: ^loop.Loop, s: loop.Socket) {
	raw := loop.socket_ext(l, s)
	if raw == nil {
		return
	}
	x := cast(^Ext)raw
	if x.out_off < x.out_len && !flush_ext(l, s, x) {
		loop.close(l, s)
	}
}

// worker_main initializes one loop, listens with SO_REUSEPORT and runs it.
@(private)
worker_main :: proc(data: rawptr) {
	w := cast(^Worker)data
	w.err = loop.loop_init(&w.lp, 4096, size_of(Ext))
	if w.err == .None {
		w.lp.user_data = cast(rawptr)&w.ans
		_, w.err = loop.listen(&w.lp, &w.ctx, w.ep, true)
	}
	// Seq_cst ready publish: w.err and the listener are visible to main
	// after it observes ready == 1.
	sync.atomic_store(&w.ready, 1)
	if w.err == .None {
		w.err = loop.loop_run(&w.lp)
	}
	loop.loop_destroy(&w.lp)
}

// parse_args reads --port and --loops; loops 0 means every core.
@(private)
parse_args :: proc() -> (port: int, loops: int) {
	port = 8080
	loops = 1
	for i := 1; i < len(os.args); i += 1 {
		switch os.args[i] {
		case "--port", "--loops":
			if i + 1 >= len(os.args) {
				fmt.eprintln("usage: odin_loop --port <n> --loops <n|0=all>")
				os.exit(2)
			}
			value, ok := strconv.parse_int(os.args[i + 1], 10)
			if !ok {
				fmt.eprintln("bad integer:", os.args[i + 1])
				os.exit(2)
			}
			if os.args[i] == "--port" {
				port = value
			} else {
				loops = value
			}
			i += 1
		case:
			fmt.eprintln("usage: odin_loop --port <n> --loops <n|0=all>")
			os.exit(2)
		}
	}
	if loops == 0 {
		loops = os.get_processor_core_count()
		if loops < 1 {
			loops = 1
		}
	}
	if port < 1 || port > 65535 || loops < 1 {
		fmt.eprintln("usage: odin_loop --port <n> --loops <n|0=all>")
		os.exit(2)
	}
	return port, loops
}

main :: proc() {
	port, loops := parse_args()
	ans := build_answer()
	workers := make([]Worker, loops)
	defer delete(workers)
	threads := make([]^thread.Thread, loops)
	defer delete(threads)
	for i in 0 ..< loops {
		workers[i].ep = net.Endpoint{address = net.IP4_Loopback, port = port}
		workers[i].ans = ans
		workers[i].ctx = loop.Context{
			ext_size        = size_of(Ext),
			max_backpressure = 1 << 20,
			on_data         = on_data,
			on_writable     = on_writable,
		}
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&workers[i], worker_main)
	}
	for i in 0 ..< loops {
		for sync.atomic_load(&workers[i].ready) == 0 {
			time.sleep(time.Millisecond)
		}
		if workers[i].err != .None {
			fail("odin-loop: worker failed to listen")
		}
	}
	for t in threads {
		thread.join(t)
	}
}
