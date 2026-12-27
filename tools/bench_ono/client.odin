package main

import "core:fmt"
import "core:net"
import "core:strings"
import "core:thread"
import "core:time"
import compress "onaz:compress/zstd"

IO_TIMEOUT :: 3 * time.Second

// Load is the read-only plan that all client threads of one sample share.
Load :: struct {
	data:    ^Case_Data,
	// wire holds the body bytes expected on the socket, compressed for zstd.
	wire:    [SLOTS]string,
	depth:   int,
	measure: time.Tick,
	stop:    time.Tick,
}

// Client is one connection driven by one thread; only that thread writes it.
Client :: struct {
	load:     ^Load,
	reader:   Reader,
	worker:   ^thread.Thread,
	answers:  u64,
	wrong:    u64,
	missing:  u64,
	timeouts: u64,
	span_s:   f64,
	cpu_s:    f64,
	hist:     Histogram,
}

@(require_results)
send_all :: proc(sock: net.TCP_Socket, data: string) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, transmute([]u8)data[sent:])
		if n <= 0 || err != nil {
			return false
		}
		sent += n
	}
	return true
}

// connect dials the server with timeouts, so a silent server cannot hang the tool.
@(require_results)
connect :: proc(port: int) -> (net.TCP_Socket, bool) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		fmt.eprintln("connect failed:", err)
		return {}, false
	}
	receive := net.set_option(sock, .Receive_Timeout, IO_TIMEOUT)
	send := net.set_option(sock, .Send_Timeout, IO_TIMEOUT)
	nodelay := net.set_option(sock, .TCP_Nodelay, true)
	if receive != nil || send != nil || nodelay != nil {
		fmt.eprintln("socket options failed:", receive, send, nodelay)
		net.close(sock)
		return {}, false
	}
	return sock, true
}

// learn_wire fills load.wire; for zstd it fetches each answer once and verifies it decompresses to the body.
@(require_results)
learn_wire :: proc(load: ^Load, port: int, allocator := context.allocator) -> bool {
	d := load.data
	if .Zstd not_in d.checks {
		load.wire = d.bodies
		return true
	}
	sock := connect(port) or_return
	defer net.close(sock)
	buf := make([]u8, READ_BUFFER, allocator)
	reader := Reader{sock = sock, buf = buf}
	for i in 0 ..< SLOTS {
		res: Response
		if !send_all(sock, d.requests[i]) || read_response(&reader, &res) != .Ok {
			fmt.eprintln("zstd probe got no answer for slot", i)
			return false
		}
		plain, err := compress.decompress(transmute([]u8)res.body, allocator)
		if err != .None || string(plain) != d.bodies[i] || !response_matches(&res, d, res.body) {
			fmt.eprintln("zstd probe got a wrong answer for slot", i, err)
			return false
		}
		load.wire[i] = strings.clone(res.body, allocator)
	}
	return true
}

WS_HANDSHAKE_REQUEST :: "GET /ws HTTP/1.1\r\nHost: bench\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"

// ws_client_handshake upgrades a client socket of the ws-echo case and checks the 101 line.
@(require_results)
ws_client_handshake :: proc(sock: net.TCP_Socket) -> bool {
	if !send_all(sock, WS_HANDSHAKE_REQUEST) {
		return false
	}
	buf: [512]u8
	used := 0
	for used < len(buf) {
		n, err := net.recv_tcp(sock, buf[used:])
		if err != nil || n <= 0 {
			return false
		}
		used += n
		if used >= 4 && string(buf[used - 4:used]) == "\r\n\r\n" {
			return strings.has_prefix(string(buf[:used]), "HTTP/1.1 101 ")
		}
	}
	return false
}

// client_ws_run sends masked text frames and checks each text echo in order.
@(private)
client_ws_run :: proc(c: ^Client) {
	load := c.load
	d := load.data
	slot := 0
	measuring := false
	first, last: time.Tick
	cpu0: f64
	payload_buf: [256]u8
	for {
		sent_at := time.tick_now()
		if time.tick_diff(sent_at, load.stop) <= 0 {
			break
		}
		if !measuring && time.tick_diff(load.measure, sent_at) >= 0 {
			measuring = true
			first = sent_at
			cpu0 = thread_cpu_seconds()
		}
		request := load.depth == 1 ? d.requests[slot] : d.batch
		if !send_all(c.reader.sock, request) {
			c.missing += u64(load.depth)
			break
		}
		broken := false
		for i in 0 ..< load.depth {
			opcode, n, status := read_ws_frame(&c.reader, payload_buf[:])
			if status != .Ok {
				#partial switch status {
				case .Timeout:
					c.timeouts += 1
				case .Bad_Frame:
					c.wrong += 1
				}
				c.missing += u64(load.depth - i)
				broken = true
				break
			}
			if opcode != 1 || n != len(d.ws_payload) || string(payload_buf[:n]) != d.ws_payload {
				c.wrong += 1
			} else if measuring {
				c.answers += 1
			}
		}
		if broken {
			break
		}
		if c.reader.end != c.reader.start {
			c.wrong += 1
			break
		}
		if measuring {
			last = time.tick_now()
			hist_record(&c.hist, u64(time.tick_diff(sent_at, last)))
		}
		slot = (slot + 1) % SLOTS
	}
	if measuring && c.answers > 0 {
		c.span_s = time.duration_seconds(time.tick_diff(first, last))
		c.cpu_s = thread_cpu_seconds() - cpu0
	}
}

// client_run sends batches until the stop time and checks each answer in order.
@(private)
client_run :: proc(data: rawptr) {
	c := cast(^Client)data
	load := c.load
	d := load.data
	if d.kind == .Ws_Echo {
		client_ws_run(c)
		return
	}
	slot := 0
	measuring := false
	first, last: time.Tick
	cpu0: f64
	res: Response
	for {
		sent_at := time.tick_now()
		if time.tick_diff(sent_at, load.stop) <= 0 {
			break
		}
		if !measuring && time.tick_diff(load.measure, sent_at) >= 0 {
			measuring = true
			first = sent_at
			cpu0 = thread_cpu_seconds()
		}
		request := load.depth == 1 ? d.requests[slot] : d.batch
		if !send_all(c.reader.sock, request) {
			c.missing += u64(load.depth)
			break
		}
		broken := false
		for i in 0 ..< load.depth {
			status := read_response(&c.reader, &res)
			if status != .Ok {
				#partial switch status {
				case .Timeout:
					c.timeouts += 1
				case .Bad_Frame:
					c.wrong += 1
				}
				c.missing += u64(load.depth - i)
				broken = true
				break
			}
			index := load.depth == 1 ? slot : i
			if !response_matches(&res, d, load.wire[index]) {
				c.wrong += 1
			} else if measuring {
				c.answers += 1
			}
		}
		if broken {
			break
		}
		// Every request of the batch is answered, so leftover bytes are an extra answer.
		if c.reader.end != c.reader.start {
			c.wrong += 1
			break
		}
		if measuring {
			last = time.tick_now()
			hist_record(&c.hist, u64(time.tick_diff(sent_at, last)))
		}
		slot = (slot + 1) % SLOTS
	}
	if measuring && c.answers > 0 {
		c.span_s = time.duration_seconds(time.tick_diff(first, last))
		c.cpu_s = thread_cpu_seconds() - cpu0
	}
}
