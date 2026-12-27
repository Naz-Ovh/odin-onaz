#+build linux
package main

// The load generator: raw non-blocking sockets and epoll, so that it costs little.

import "core:fmt"
import "core:sys/linux"
import "core:time"
import wc "onaz:net/ws/codec"

MASK_KEY :: [4]u8{0x37, 0xfa, 0x21, 0x3d}

Client :: struct {
	fd:      linux.Fd,
	in_:     int, // response bytes received
	done:    int, // whole responses counted
	owed:    int, // request bytes still to send
	sent:    int, // request bytes sent
	blocked: bool,
	held:    int, // paced runs: requests that wait for their turn
}

@(require_results)
client_connect :: proc(port: int, deflate: bool) -> (linux.Fd, bool) {
	fd, err := linux.socket(.INET, .STREAM, {}, .TCP)
	if err != .NONE {
		return 0, false
	}
	addr := linux.Sock_Addr_In{sin_family = .INET, sin_port = u16be(port), sin_addr = {127, 0, 0, 1}}
	if linux.connect(fd, &addr) != .NONE {
		linux.close(fd)
		return 0, false
	}
	request := "GET /bench HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\n" +
		"Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
	with_deflate := "GET /bench HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\n" +
		"Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n" +
		"Sec-WebSocket-Extensions: permessage-deflate; client_max_window_bits\r\n\r\n"
	if deflate {
		request = with_deflate
	}
	if !send_all(fd, transmute([]u8)request) {
		linux.close(fd)
		return 0, false
	}
	reply: [1024]u8
	have := 0
	for {
		n, rerr := linux.recv(fd, reply[have:], {})
		if rerr != .NONE || n <= 0 {
			linux.close(fd)
			return 0, false
		}
		have += n
		if have >= 4 && string(reply[have - 4:have]) == "\r\n\r\n" {
			break
		}
		if have == len(reply) {
			linux.close(fd)
			return 0, false
		}
	}
	return fd, string(reply[:12]) == "HTTP/1.1 101"
}

@(require_results)
send_all :: proc(fd: linux.Fd, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := linux.send(fd, data[sent:], {.NOSIGNAL})
		if err != .NONE {
			return false
		}
		sent += n
	}
	return true
}

@(require_results)
recv_all :: proc(fd: linux.Fd, data: []u8) -> bool {
	have := 0
	for have < len(data) {
		n, err := linux.recv(fd, data[have:], {})
		if err != .NONE || n <= 0 {
			return false
		}
		have += n
	}
	return true
}

// make_payload fills an ASCII payload, or one with two and three byte code points.
make_payload :: proc(size: int, kind: string) -> []u8 {
	out := make([]u8, size)
	for i in 0 ..< size {
		out[i] = u8('a' + i % 26)
	}
	if kind == "utf8" {
		piece := "h\u00e9llo \u4e16\u754c "
		for i := 0; i + len(piece) <= size; i += len(piece) {
			copy(out[i:], piece)
		}
	}
	return out
}

make_frame :: proc(payload: []u8, opcode: wc.Opcode, rsv1: bool) -> []u8 {
	out := make([]u8, len(payload) + 14)
	n, err := wc.encode_frame_ex(out, opcode, payload, true, rsv1, MASK_KEY, true)
	assert(err == .None)
	return out[:n]
}

response_len :: proc(size: int) -> int {
	return wc.header_len_of(size, false) + size
}

client_flush :: proc(c: ^Client, ep: linux.Fd, index: int, blob: []u8, frame_len: int) -> bool {
	for c.owed > 0 {
		off := c.sent % frame_len
		n, err := linux.send(c.fd, blob[off:off + min(c.owed, len(blob) - off)], {.NOSIGNAL, .DONTWAIT})
		if err == .EAGAIN {
			break
		}
		if err != .NONE {
			return false
		}
		c.sent += n
		c.owed -= n
	}
	blocked := c.owed > 0
	if blocked != c.blocked {
		c.blocked = blocked
		ev := linux.EPoll_Event{events = blocked ? {.IN, .OUT} : {.IN}}
		ev.data.u64 = u64(index)
		return linux.epoll_ctl(ep, .MOD, c.fd, &ev) == .NONE
	}
	return true
}

// pace_rate holds an echo case at this many messages a second; 0 sends at full speed.
pace_rate: int

// pace_release gives each waiting client one request in turn, up to the rate.
@(require_results)
pace_release :: proc(clients: []Client, ep: linux.Fd, blob: []u8, frame_len: int, due: int, issued: ^int) -> bool {
	for moved := true; moved && issued^ < due; {
		moved = false
		for &c, i in clients {
			if c.held == 0 || issued^ >= due {
				continue
			}
			c.held -= 1
			c.owed += frame_len
			issued^ += 1
			moved = true
			client_flush(&c, ep, i, blob, frame_len) or_return
		}
	}
	return true
}

// echo_open connects the clients and checks one answer of each byte for byte.
@(require_results)
echo_open :: proc(clients: []Client, ep: linux.Fd, port: int, frame, payload: []u8, opcode: u8, got: []u8) -> bool {
	head := len(got) - len(payload)
	for &c, i in clients {
		c.fd = client_connect(port, false) or_return
		ev := linux.EPoll_Event{events = {.IN}}
		ev.data.u64 = u64(i)
		if linux.epoll_ctl(ep, .ADD, c.fd, &ev) != .NONE {
			return false
		}
		send_all(c.fd, frame) or_return
		recv_all(c.fd, got) or_return
		if got[0] != 0x80 | opcode || string(got[head:]) != string(payload) {
			return false
		}
	}
	return true
}

run_echo :: proc(name: string, size: int, depth: int, kind: string, conns: int) -> bool {
	s := new(Bench_Server)
	defer free(s)
	s.mode = .Echo
	server_start(s) or_return
	defer server_stop(s)
	payload := make_payload(size, kind)
	defer delete(payload)
	opcode := wc.Opcode.Binary if kind == "binary" else wc.Opcode.Text
	frame := make_frame(payload, opcode, false)
	frame_len := len(frame)
	blob := make([]u8, frame_len * depth)
	defer delete(blob)
	for i in 0 ..< depth {
		copy(blob[i * frame_len:], frame)
	}
	answer := response_len(size)
	ep, eerr := linux.epoll_create1({})
	if eerr != .NONE {
		return false
	}
	defer linux.close(ep)
	clients_all: [ECHO_CONNS]Client
	clients := clients_all[:conns]
	scratch := make([]u8, 1024 * 1024)
	defer delete(scratch)
	echo_open(clients, ep, s.port, frame, payload, u8(opcode), scratch[:answer]) or_return
	defer for &c in clients {
		linux.close(c.fd)
	}
	for &c, i in clients {
		if pace_rate > 0 {
			c.held = depth
			continue
		}
		c.owed = len(blob)
		client_flush(&c, ep, i, blob, frame_len) or_return
	}
	issued := 0
	events: [ECHO_CONNS]linux.EPoll_Event
	start := time.tick_now()
	total, base := 0, 0
	cpu_base: i64
	measuring := false
	t0: time.Tick
	for {
		ms := now_ms(start)
		if !measuring && ms >= WARMUP_MS {
			measuring = true
			base = total
			cpu_base = server_cpu_ns(s) or_return
			t0 = time.tick_now()
		}
		if measuring && now_ms(t0) >= MEASURE_MS {
			break
		}
		if pace_rate > 0 {
			due := int(f64(pace_rate) * now_ms(start) / 1000)
			pace_release(clients, ep, blob, frame_len, due, &issued) or_return
		}
		n, werr := linux.epoll_wait(ep, &events[0], len(events), pace_rate > 0 ? 1 : 100)
		if werr == .EINTR {
			continue
		}
		if werr != .NONE || (n == 0 && pace_rate == 0) {
			return false
		}
		for ev in events[:n] {
			i := int(ev.data.u64)
			c := &clients[i]
			if .IN in ev.events {
				got, rerr := linux.recv(c.fd, scratch, {.DONTWAIT})
				if rerr != .EAGAIN {
					if rerr != .NONE || got <= 0 {
						return false
					}
					c.in_ += got
					done := c.in_ / answer
					fresh := done - c.done
					c.done = done
					total += fresh
					if pace_rate > 0 {
						c.held += fresh
					} else {
						c.owed += fresh * frame_len
					}
				}
			}
			client_flush(c, ep, i, blob, frame_len) or_return
		}
	}
	seconds := now_ms(t0) / 1000
	cpu := (server_cpu_ns(s) or_return) - cpu_base
	count := total - base
	fmt.printfln("case=%s msgs_s=%.0f cpu_ns_msg=%.1f peak_kb=%d server_busy=%.2f", name, f64(count) / seconds, f64(cpu) / f64(max(1, count)), peak_rss_kb(), f64(cpu) / 1e9 / seconds)
	return true
}

run_publish :: proc(name: string, receivers: int, size: int) -> bool {
	s := new(Bench_Server)
	defer free(s)
	s.mode = .Publish
	s.subscribe = true
	s.message = make_payload(size, "text")
	defer delete(s.message)
	server_start(s) or_return
	defer server_stop(s)
	ep, eerr := linux.epoll_create1({})
	if eerr != .NONE {
		return false
	}
	defer linux.close(ep)
	fds := make([]linux.Fd, receivers)
	defer delete(fds)
	opened := 0
	defer for fd in fds[:opened] {
		linux.close(fd)
	}
	for i in 0 ..< receivers {
		fds[i] = client_connect(s.port, false) or_return
		opened += 1
		ev := linux.EPoll_Event{events = {.IN}}
		ev.data.u64 = u64(i)
		if linux.epoll_ctl(ep, .ADD, fds[i], &ev) != .NONE {
			return false
		}
	}
	trigger := make_frame(transmute([]u8)string("p"), .Text, false)
	defer delete(trigger)
	answer := response_len(size)
	scratch := make([]u8, 64 * 1024)
	defer delete(scratch)
	events: [256]linux.EPoll_Event
	round := answer * receivers
	start := time.tick_now()
	rounds, base := 0, 0
	cpu_base: i64
	measuring := false
	t0: time.Tick
	for {
		ms := now_ms(start)
		if !measuring && ms >= WARMUP_MS {
			measuring = true
			base = rounds
			cpu_base = server_cpu_ns(s) or_return
			t0 = time.tick_now()
		}
		if measuring && now_ms(t0) >= MEASURE_MS {
			break
		}
		send_all(fds[0], trigger) or_return
		got := 0
		for got < round {
			n, werr := linux.epoll_wait(ep, &events[0], len(events), 2000)
			if werr == .EINTR {
				continue
			}
			if werr != .NONE || n == 0 {
				return false
			}
			for ev in events[:n] {
				m, rerr := linux.recv(fds[ev.data.u64], scratch, {.DONTWAIT})
				if rerr != .NONE || m <= 0 {
					return false
				}
				got += m
			}
		}
		if got != round {
			return false
		}
		rounds += 1
	}
	seconds := now_ms(t0) / 1000
	cpu := (server_cpu_ns(s) or_return) - cpu_base
	count := (rounds - base) * receivers
	fmt.printfln("case=%s deliveries_s=%.0f cpu_ns_delivery=%.1f peak_kb=%d server_busy=%.2f", name, f64(count) / seconds, f64(cpu) / f64(max(1, count)), peak_rss_kb(), f64(cpu) / 1e9 / seconds)
	return true
}
