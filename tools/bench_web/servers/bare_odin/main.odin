#+build linux
package main

// The bare Odin server of the cross-framework benchmark: only epoll, recv and
// send, one loop thread per --loops value on SO_REUSEPORT listeners. It answers
// GET / and GET /static with the same prebuilt response (the C twin in
// ../bare_c uses the same 16-byte scan for the end of a request head).

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sys/linux"
import "core:thread"
import "core:time"

IN_CAP :: 8192
OUT_CAP :: 1 << 20
MAX_FD :: 1 << 20
WEEKDAYS := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
MONTHS := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}

// Conn is one accepted connection with its input leftover and pending output.
Conn :: struct {
	fd:       linux.Fd,
	in_len:   int,
	out_len:  int,
	out_off:  int,
	want_out: bool,
	in_buf:   [IN_CAP]u8,
	out_buf:  [OUT_CAP]u8,
}

// Worker is one loop thread: its listener, epoll set and fd-indexed connections.
Worker :: struct {
	port:  int,
	ans:   string,
	ready: int,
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

// is_get_request reports whether a complete head segment is a GET of / or /static.
@(private)
is_get_request :: proc(seg: []u8) -> bool {
	return len(seg) >= 5 && string(seg[:5]) == "GET /"
}

// ensure_slots grows the fd table so slot fd exists.
@(private)
ensure_slots :: proc(conns: ^[dynamic]^Conn, fd: linux.Fd) -> bool {
	for len(conns^) <= int(fd) {
		if _, err := append(conns, nil); err != nil {
			return false
		}
	}
	return true
}

// mod_events rewrites the epoll interest of a connection when it changes.
@(private)
mod_events :: proc(ep: linux.Fd, c: ^Conn, want_out: bool) -> bool {
	if c.want_out == want_out {
		return true
	}
	c.want_out = want_out
	ev := linux.EPoll_Event{events = {.IN}}
	if want_out {
		ev.events = {.IN, .OUT}
	}
	ev.data.fd = c.fd
	return linux.epoll_ctl(ep, .MOD, c.fd, &ev) == .NONE
}

// flush_conn sends pending output until it drains or the socket refuses more.
@(private)
flush_conn :: proc(ep: linux.Fd, c: ^Conn) -> bool {
	for c.out_off < c.out_len {
		n, err := linux.send(c.fd, c.out_buf[c.out_off:c.out_len], {.NOSIGNAL})
		if err == .EAGAIN {
			return mod_events(ep, c, true)
		}
		if err != .NONE || n <= 0 {
			return false
		}
		c.out_off += n
	}
	c.out_off = 0
	c.out_len = 0
	return mod_events(ep, c, false)
}

// drain_requests answers every complete head in the input buffer.
// It returns the bytes consumed; alive is false when the connection must close.
@(private)
drain_requests :: proc(ep: linux.Fd, c: ^Conn, ans: string) -> (consumed: int, alive: bool) {
	for {
		end := find_header_end(c.in_buf[:c.in_len], consumed)
		if end < 0 {
			return consumed, true
		}
		if !is_get_request(c.in_buf[consumed:end]) {
			return consumed, false
		}
		if c.out_len + len(ans) > OUT_CAP {
			if !flush_conn(ep, c) {
				return consumed, false
			}
			if c.out_len + len(ans) > OUT_CAP {
				return consumed, false
			}
		}
		copy(c.out_buf[c.out_len:], ans)
		c.out_len += len(ans)
		consumed = end
	}
}

// read_conn receives until a read is not full, answering complete heads.
@(private)
read_conn :: proc(ep: linux.Fd, c: ^Conn, ans: string) -> bool {
	for {
		if c.in_len == IN_CAP {
			return false
		}
		room := IN_CAP - c.in_len
		n, err := linux.recv(c.fd, c.in_buf[c.in_len:], {})
		if err == .EAGAIN {
			break
		}
		if err != .NONE || n <= 0 {
			return false
		}
		c.in_len += n
		consumed, alive := drain_requests(ep, c, ans)
		if !alive {
			return false
		}
		if consumed > 0 {
			copy(c.in_buf[:], c.in_buf[consumed:c.in_len])
			c.in_len -= consumed
		}
		if n < room {
			break
		}
	}
	if c.out_off < c.out_len {
		return flush_conn(ep, c)
	}
	return true
}

// close_conn removes a connection from epoll, the fd table and the heap.
@(private)
close_conn :: proc(ep: linux.Fd, conns: ^[dynamic]^Conn, c: ^Conn) {
	_ = linux.epoll_ctl(ep, .DEL, c.fd, nil)
	_ = linux.close(c.fd)
	if int(c.fd) < len(conns^) {
		conns^[int(c.fd)] = nil
	}
	free(c)
}

// accept_all accepts every pending connection on the listener.
@(private)
accept_all :: proc(w: ^Worker, ep: linux.Fd, ls: linux.Fd, conns: ^[dynamic]^Conn) {
	one: i32 = 1
	peer: linux.Sock_Addr_Any
	for {
		fd, err := linux.accept(ls, &peer, {.NONBLOCK})
		if err != .NONE {
			return
		}
		if int(fd) >= MAX_FD || !ensure_slots(conns, fd) {
			_ = linux.close(fd)
			continue
		}
		if linux.setsockopt(fd, linux.SOL_TCP, linux.Socket_TCP_Option.NODELAY, &one) != .NONE {
			_ = linux.close(fd)
			continue
		}
		c := new(Conn)
		c.fd = fd
		ev := linux.EPoll_Event{events = {.IN}}
		ev.data.fd = fd
		if linux.epoll_ctl(ep, .ADD, fd, &ev) != .NONE {
			free(c)
			_ = linux.close(fd)
			continue
		}
		conns^[int(fd)] = c
	}
}

// worker_main runs one epoll loop on its own SO_REUSEPORT listener.
@(private)
worker_main :: proc(data: rawptr) {
	w := cast(^Worker)data
	ls, serr := linux.socket(.INET, .STREAM, {.NONBLOCK}, .TCP)
	if serr != .NONE {
		fail("bare-odin: socket failed")
	}
	one: i32 = 1
	if linux.setsockopt(ls, linux.SOL_SOCKET, linux.Socket_Option.REUSEADDR, &one) != .NONE ||
	   linux.setsockopt(ls, linux.SOL_SOCKET, linux.Socket_Option.REUSEPORT, &one) != .NONE {
		fail("bare-odin: setsockopt failed")
	}
	addr := linux.Sock_Addr_In{sin_family = .INET, sin_port = u16be(u16(w.port)), sin_addr = {127, 0, 0, 1}}
	if linux.bind(ls, &addr) != .NONE || linux.listen(ls, 1024) != .NONE {
		fail("bare-odin: bind or listen failed")
	}
	ep, eperr := linux.epoll_create1({})
	if eperr != .NONE {
		fail("bare-odin: epoll_create1 failed")
	}
	ev := linux.EPoll_Event{events = {.IN}}
	ev.data.fd = ls
	if linux.epoll_ctl(ep, .ADD, ls, &ev) != .NONE {
		fail("bare-odin: epoll_ctl failed")
	}
	conns: [dynamic]^Conn
	conns.allocator = context.allocator
	defer delete(conns)
	events: [256]linux.EPoll_Event
	for {
		n, werr := linux.epoll_wait(ep, &events[0], len(events), -1)
		if werr != .NONE {
			continue
		}
		for &e in events[:max(n, 0)] {
			fd := e.data.fd
			if fd == ls {
				accept_all(w, ep, ls, &conns)
				continue
			}
			if int(fd) >= len(conns) {
				continue
			}
			c := conns[int(fd)]
			if c == nil {
				continue
			}
			alive := true
			if .OUT in e.events {
				if c.out_off < c.out_len {
					alive = flush_conn(ep, c)
				}
			}
			if alive && (.IN in e.events || .ERR in e.events || .HUP in e.events) {
				alive = read_conn(ep, c, w.ans)
			}
			if !alive {
				close_conn(ep, &conns, c)
			}
		}
	}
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
				fmt.eprintln("usage: bare_odin --port <n> --loops <n|0=all>")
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
			fmt.eprintln("usage: bare_odin --port <n> --loops <n|0=all>")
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
		fmt.eprintln("usage: bare_odin --port <n> --loops <n|0=all>")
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
		workers[i].port = port
		workers[i].ans = ans
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&workers[i], worker_main)
	}
	for t in threads {
		thread.join(t)
	}
}
