#+build linux
package main

// Echo with permessage-deflate, one message in flight on each connection. The answers differ
// in length, so their headers are read.

import "core:fmt"
import "core:sys/linux"
import "core:time"
import wc "onaz:net/ws/codec"

// frame_size returns the length of the server frame that starts in head, or 0 while the
// header is not complete.
frame_size :: proc(head: []u8) -> int {
	if len(head) < 2 {
		return 0
	}
	n := int(head[1] & 0x7f)
	if n == 126 {
		return len(head) < 4 ? 0 : 4 + (int(head[2]) << 8 | int(head[3]))
	}
	if n == 127 {
		if len(head) < 10 {
			return 0
		}
		v := 0
		for i in 2 ..< 10 {
			v = v << 8 | int(head[i])
		}
		return 10 + v
	}
	return 2 + n
}

Answer :: struct {
	head: [10]u8,
	have: int, // bytes of the current answer seen
	size: int, // its length, 0 while the header is open
}

run_deflate :: proc(name: string, size: int, shared: bool) -> bool {
	s := new(Bench_Server)
	defer free(s)
	s.mode = .Echo
	s.deflate = true
	s.shared = shared
	server_start(s) or_return
	defer server_stop(s)
	payload := make_payload(size, "text")
	defer delete(payload)
	compressed, cerr := wc.compress_permessage(payload)
	if cerr != .None {
		return false
	}
	defer delete(compressed)
	frame := make_frame(compressed, .Text, true)
	defer delete(frame)
	ep, eerr := linux.epoll_create1({})
	if eerr != .NONE {
		return false
	}
	defer linux.close(ep)
	clients: [ECHO_CONNS]linux.Fd
	answers: [ECHO_CONNS]Answer
	scratch := make([]u8, 256 * 1024)
	defer delete(scratch)
	for &fd, i in clients {
		fd = client_connect(s.port, true) or_return
		ev := linux.EPoll_Event{events = {.IN}}
		ev.data.u64 = u64(i)
		if linux.epoll_ctl(ep, .ADD, fd, &ev) != .NONE {
			return false
		}
	}
	defer for fd in clients {
		linux.close(fd)
	}
	for fd in clients {
		send_all(fd, frame) or_return
	}
	events: [ECHO_CONNS]linux.EPoll_Event
	start := time.tick_now()
	total, base := 0, 0
	cpu_base: i64
	measuring := false
	t0: time.Tick
	for {
		if !measuring && now_ms(start) >= WARMUP_MS {
			measuring = true
			base = total
			cpu_base = server_cpu_ns(s) or_return
			t0 = time.tick_now()
		}
		if measuring && now_ms(t0) >= MEASURE_MS {
			break
		}
		n, werr := linux.epoll_wait(ep, &events[0], len(events), 1000)
		if werr == .EINTR {
			continue
		}
		if werr != .NONE || n == 0 {
			return false
		}
		for ev in events[:n] {
			i := int(ev.data.u64)
			a := &answers[i]
			got, rerr := linux.recv(clients[i], scratch, {.DONTWAIT})
			if rerr != .NONE || got <= 0 {
				return false
			}
			// One message is in flight, so the bytes belong to one answer.
			if a.have < len(a.head) {
				copy(a.head[a.have:], scratch[:got])
			}
			a.have += got
			if a.size == 0 {
				a.size = frame_size(a.head[:min(a.have, len(a.head))])
			}
			if a.size > 0 && a.have >= a.size {
				a^ = {}
				total += 1
				send_all(clients[i], frame) or_return
			}
		}
	}
	seconds := now_ms(t0) / 1000
	cpu := (server_cpu_ns(s) or_return) - cpu_base
	count := total - base
	fmt.printfln("case=%s msgs_s=%.0f cpu_ns_msg=%.1f peak_kb=%d server_busy=%.2f", name, f64(count) / seconds, f64(cpu) / f64(max(1, count)), peak_rss_kb(), f64(cpu) / 1e9 / seconds)
	return true
}
