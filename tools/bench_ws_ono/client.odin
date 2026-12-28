#+build linux
package main

// Shared helpers of the realtime cases: clocks, the fd limit, raw-socket handshakes,
// prepared client frames, and a streaming frame reader. The reader counts text
// messages and payload bytes and looks for needles in the payload text. It does
// not parse JSON. One client thread owns each Rx_Conn it feeds.

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"

// bench_fail prints a FAILED line for case_name and ends the program with exit code 1.
bench_fail :: proc(case_name, what: string) {
	fmt.printfln("FAILED %s: %s", case_name, what)
	os.exit(1)
}

// clock_seconds returns the value of one process or thread CPU clock in seconds.
clock_seconds :: proc(clock: posix.Clock) -> f64 {
	ts: posix.timespec
	if posix.clock_gettime(clock, &ts) != .OK {
		return 0
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9
}

// process_cpu_seconds returns the CPU time of this process in seconds.
process_cpu_seconds :: proc() -> f64 {
	return clock_seconds(.PROCESS_CPUTIME_ID)
}

// thread_cpu_seconds returns the CPU time of the calling thread in seconds.
thread_cpu_seconds :: proc() -> f64 {
	return clock_seconds(.THREAD_CPUTIME_ID)
}

// median3 returns the middle one of three values.
median3 :: proc(a, b, c: f64) -> f64 {
	x, y, z := a, b, c
	if x > y {
		x, y = y, x
	}
	if y > z {
		y, z = z, y
	}
	if x > y {
		x, y = y, x
	}
	return y
}

// fd_limit_soft returns the soft NOFILE limit of this process, or 0 when it cannot be read.
fd_limit_soft :: proc() -> int {
	lim: linux.RLimit
	if linux.getrlimit(.NOFILE, &lim) != .NONE {
		return 0
	}
	return int(lim.cur)
}

// raise_fd_limit raises the soft NOFILE limit to the hard limit and returns the soft limit.
// It says plainly on standard output when a step does not go.
raise_fd_limit :: proc() -> int {
	lim: linux.RLimit
	if linux.getrlimit(.NOFILE, &lim) != .NONE {
		fmt.println("warning: cannot read the fd soft limit; cases with many connections may fail")
		return 0
	}
	if lim.cur < lim.max {
		lim.cur = lim.max
		if linux.setrlimit(.NOFILE, &lim) != .NONE {
			fmt.printfln("warning: could not raise the fd soft limit to the hard limit %d", int(lim.max))
		}
	}
	return fd_limit_soft()
}

// require_fd_limit ends the program when the soft fd limit is below need.
require_fd_limit :: proc(case_name: string, need: int) {
	have := fd_limit_soft()
	if have < need {
		fmt.printfln("FAILED %s: fd soft limit is %d but at least %d fds are needed; raise it, for example with ulimit -n", case_name, have, need)
		os.exit(1)
	}
}

// socket_fd returns the poll fd of one TCP socket.
socket_fd :: proc(sock: net.TCP_Socket) -> linux.Fd {
	return linux.Fd(sock)
}

// raw_send_all sends all of data on sock and tells whether every byte went out.
raw_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

// CLIENT_MASK is the fixed mask key of every prepared client frame.
CLIENT_MASK :: [4]u8{0x11, 0x22, 0x33, 0x44}

// make_client_frame builds one masked client text or control frame for payload.
// Memory: the frame belongs to allocator. Failure: ok is false, with no allocation kept.
make_client_frame :: proc(opcode: u8, payload: []u8, allocator: mem.Allocator) -> (frame: []u8, ok: bool) {
	head_len := 2
	if len(payload) >= 126 {
		head_len += 2
	}
	if len(payload) >= 65_536 {
		head_len += 6
	}
	head_len += 4
	out, err := make([]u8, head_len + len(payload), allocator)
	if err != nil {
		return nil, false
	}
	out[0] = 0x80 | opcode
	if len(payload) < 126 {
		out[1] = 0x80 | u8(len(payload))
	} else if len(payload) < 65_536 {
		out[1] = 0x80 | 126
		out[2] = u8(len(payload) >> 8)
		out[3] = u8(len(payload))
	} else {
		out[1] = 0x80 | 127
		for i in 0 ..< 8 {
			out[2 + i] = u8(u64(len(payload)) >> uint(56 - 8 * i))
		}
	}
	mask := CLIENT_MASK
	mask_at := head_len - 4
	copy(out[mask_at:head_len], mask[:])
	for b, i in payload {
		out[head_len + i] = b ~ mask[i % 4]
	}
	return out, true
}

// raw_pong_send answers one ping payload with one masked pong frame.
raw_pong_send :: proc(sock: net.TCP_Socket, payload: []u8) -> bool {
	frame, ok := make_client_frame(0xA, payload, context.allocator)
	if !ok {
		return false
	}
	defer delete(frame, context.allocator)
	return raw_send_all(sock, frame)
}

// Raw_Handshake is one finished raw handshake: the socket, the read head, and the bytes after it.
Raw_Handshake :: struct {
	sock:     net.TCP_Socket,
	buf:      [512]u8,
	used:     int,
	body_off: int,
	ok:       bool,
}

// handshake_append copies text into buf at pos and returns the new position.
handshake_append :: proc(buf: []u8, pos: int, text: string) -> int {
	return pos + copy(buf[pos:], transmute([]u8)text)
}

// handshake_head_end returns the index just after the blank line of buf, or -1.
handshake_head_end :: proc(buf: []u8) -> int {
	for i in 0 ..< len(buf) - 3 {
		if buf[i] == '\r' && buf[i + 1] == '\n' && buf[i + 2] == '\r' && buf[i + 3] == '\n' {
			return i + 4
		}
	}
	return -1
}

// raw_handshake opens one connection to path on port and reads the 101 head.
// Memory: buf holds the head and any frame bytes that arrived with it; body_off splits them.
raw_handshake :: proc(port: int, path: string) -> Raw_Handshake {
	res: Raw_Handshake
	if len(path) == 0 || len(path) > 800 {
		return res
	}
	conn, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		return res
	}
	res.sock = conn
	if net.set_option(conn, .TCP_Nodelay, true) != nil {
		net.close(conn)
		return {}
	}
	if net.set_option(conn, .Receive_Timeout, 10 * time.Second) != nil {
		net.close(conn)
		return {}
	}
	req: [1024]u8
	pos := handshake_append(req[:], 0, "GET ")
	pos = handshake_append(req[:], pos, path)
	pos = handshake_append(req[:], pos, " HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
	if !raw_send_all(conn, req[:pos]) {
		net.close(conn)
		return {}
	}
	for res.used < len(res.buf) {
		n, rerr := net.recv_tcp(conn, res.buf[res.used:])
		if rerr != nil || n <= 0 {
			net.close(conn)
			return {}
		}
		res.used += n
		end := handshake_head_end(res.buf[:res.used])
		if end >= 0 {
			if res.used < 12 || string(res.buf[:12]) != "HTTP/1.1 101" {
				net.close(conn)
				return {}
			}
			res.body_off = end
			res.ok = true
			return res
		}
	}
	net.close(conn)
	return {}
}

// Rx_Stage tells which part of one server frame the reader expects next.
Rx_Stage :: enum u8 {
	Head1,
	Head2,
	Ext,
	Mask,
	Payload,
}

// MISSED_NEEDLE is the payload text of a missed notice, searched without parsing JSON.
MISSED_NEEDLE :: "\"missed\""

// Rx_Conn is the frame reader state of one socket, owned by the thread that feeds it.
Rx_Conn :: struct {
	sock:          net.TCP_Socket,
	eof:           bool,
	closed_seen:   bool,
	stage:         Rx_Stage,
	fin:           bool,
	opcode:        u8,
	masked:        bool,
	payload_left:  u64,
	ext_left:      int,
	ext_len:       u64,
	mask_key:      [4]u8,
	mask_pos:      int,
	msg_bytes:     u64,
	ping_acc:      int,
	ping_buf:      [125]u8,
	ping_pending:  bool,
	expected:      []u8,
	compare_pos:   int,
	compare_bad:   bool,
	expect_sub:    string,
	expect_found:  bool,
	miss_tail:     [32]u8,
	miss_tail_len: int,
	exp_tail:      [32]u8,
	exp_tail_len:  int,
	msg_missed:    bool,
	prev_at:       time.Tick,
	seen_at:       bool,
	max_gap:       time.Duration,
	messages:      int,
	payload_bytes: int,
	missed:        int,
	bad_payloads:  int,
	ev_messages:   int,
	ev_bytes:      int,
	ev_missed:     int,
	ev_bad:        int,
	ev_closed:     int,
}

// rx_message_reset clears the per-message search and compare state of c.
rx_message_reset :: proc(c: ^Rx_Conn) {
	c.msg_bytes = 0
	c.msg_missed = false
	c.miss_tail_len = 0
	c.exp_tail_len = 0
	c.expect_found = len(c.expect_sub) == 0
	c.compare_pos = 0
	c.compare_bad = false
}

// rx_needle_seen tells whether needle occurs in chunk or across the tail and chunk join.
rx_needle_seen :: proc(tail: []u8, chunk: []u8, needle: string) -> bool {
	if strings.contains(transmute(string)chunk, needle) {
		return true
	}
	if len(tail) == 0 || len(chunk) == 0 || len(needle) < 2 {
		return false
	}
	scratch: [64]u8
	n := copy(scratch[:], tail)
	n += copy(scratch[n:], chunk[:min(len(chunk), len(needle) - 1)])
	return strings.contains(transmute(string)scratch[:n], needle)
}

// rx_tail_update keeps the last keep bytes of the message text in tail.
rx_tail_update :: proc(tail: ^[32]u8, tail_len: ^int, chunk: []u8, keep: int) {
	if keep <= 0 {
		tail_len^ = 0
		return
	}
	want := min(keep, tail_len^ + len(chunk))
	if len(chunk) >= want {
		copy(tail[:want], chunk[len(chunk) - want:])
		tail_len^ = want
		return
	}
	need := want - len(chunk)
	src: [32]u8
	copy(src[:need], tail[tail_len^ - need:tail_len^])
	copy(tail[:need], src[:need])
	copy(tail[need:want], chunk)
	tail_len^ = want
}

// rx_payload_chunk searches and compares one payload chunk of the current frame.
rx_payload_chunk :: proc(c: ^Rx_Conn, chunk: []u8) {
	if c.opcode == 9 {
		n := min(len(chunk), len(c.ping_buf) - c.ping_acc)
		if n > 0 {
			copy(c.ping_buf[c.ping_acc:c.ping_acc + n], chunk[:n])
			c.ping_acc += n
		}
		return
	}
	if c.opcode != 0 && c.opcode != 1 && c.opcode != 2 {
		return
	}
	c.msg_bytes += u64(len(chunk))
	if !c.msg_missed && rx_needle_seen(c.miss_tail[:c.miss_tail_len], chunk, MISSED_NEEDLE) {
		c.msg_missed = true
	}
	rx_tail_update(&c.miss_tail, &c.miss_tail_len, chunk, len(MISSED_NEEDLE) - 1)
	if len(c.expect_sub) > 0 && !c.expect_found && rx_needle_seen(c.exp_tail[:c.exp_tail_len], chunk, c.expect_sub) {
		c.expect_found = true
	}
	if len(c.expect_sub) > 0 {
		rx_tail_update(&c.exp_tail, &c.exp_tail_len, chunk, len(c.expect_sub) - 1)
	}
	if c.expected != nil {
		for b in chunk {
			if c.compare_pos >= len(c.expected) || c.expected[c.compare_pos] != b {
				c.compare_bad = true
			}
			c.compare_pos += 1
		}
	}
}

// rx_frame_done records one finished frame in the event counters of the current feed.
rx_frame_done :: proc(c: ^Rx_Conn) {
	switch c.opcode {
	case 8:
		c.closed_seen = true
		c.ev_closed += 1
	case 9:
		c.ping_pending = true
	case 1, 2, 0:
		if !c.fin {
			return
		}
		c.messages += 1
		c.ev_messages += 1
		now := time.tick_now()
		if c.seen_at {
			if gap := time.tick_diff(c.prev_at, now); gap > c.max_gap {
				c.max_gap = gap
			}
		}
		c.prev_at = now
		c.seen_at = true
		c.payload_bytes += int(c.msg_bytes)
		c.ev_bytes += int(c.msg_bytes)
		if c.msg_missed {
			c.missed += 1
			c.ev_missed += 1
		}
		bad := (c.expected != nil && (c.compare_bad || c.compare_pos != len(c.expected))) || (len(c.expect_sub) > 0 && !c.expect_found)
		if bad {
			c.bad_payloads += 1
			c.ev_bad += 1
		}
		c.msg_bytes = 0
	case 10:
	}
}

// rx_feed consumes wire bytes and updates the counters and flags of c.
// The ev counters of c describe this one call; the total counters describe all calls.
rx_feed :: proc(c: ^Rx_Conn, data: []u8) {
	c.ev_messages = 0
	c.ev_bytes = 0
	c.ev_missed = 0
	c.ev_bad = 0
	c.ev_closed = 0
	i := 0
	for i < len(data) {
		switch c.stage {
		case .Head1:
			c.fin = data[i] & 0x80 != 0
			c.opcode = data[i] & 0x0F
			c.mask_pos = 0
			if c.opcode == 1 || c.opcode == 2 {
				rx_message_reset(c)
			}
			if c.opcode == 9 {
				c.ping_acc = 0
			}
			c.stage = .Head2
			i += 1
		case .Head2:
			c.masked = data[i] & 0x80 != 0
			len7 := data[i] & 0x7F
			if len7 < 126 {
				c.payload_left = u64(len7)
				c.stage = .Payload if !c.masked else .Mask
			} else {
				c.ext_left = 2 if len7 == 126 else 8
				c.ext_len = 0
				c.stage = .Ext
			}
			i += 1
		case .Ext:
			c.ext_len = (c.ext_len << 8) | u64(data[i])
			c.ext_left -= 1
			if c.ext_left == 0 {
				c.payload_left = c.ext_len
				c.stage = .Payload if !c.masked else .Mask
			}
			i += 1
		case .Mask:
			c.mask_key[c.mask_pos] = data[i]
			c.mask_pos += 1
			if c.mask_pos == 4 {
				c.mask_pos = 0
				c.stage = .Payload
			}
			i += 1
		case .Payload:
			if c.payload_left == 0 {
				rx_frame_done(c)
				c.stage = .Head1
				continue
			}
			n := len(data) - i
			if c.payload_left < u64(n) {
				n = int(c.payload_left)
			}
			chunk := data[i:i + n]
			if c.masked {
				for j in 0 ..< len(chunk) {
					chunk[j] ~= c.mask_key[c.mask_pos]
					c.mask_pos = (c.mask_pos + 1) % 4
				}
			}
			rx_payload_chunk(c, chunk)
			c.payload_left -= u64(n)
			i += n
			if c.payload_left == 0 {
				rx_frame_done(c)
				c.stage = .Head1
			}
		}
	}
}
