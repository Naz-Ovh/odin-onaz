#+build linux
package main

// Memory of one quiet connection with MEM_CONNS of them open. "rss" reads the resident
// memory of the process, "heap" counts the live heap bytes of the server thread.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:time"
import wc "onaz:net/ws/codec"

PAGE :: 4096
MESSAGE :: 125

@(require_results)
rss_bytes :: proc() -> (int, bool) {
	data, err := os.read_entire_file("/proc/self/statm", context.allocator)
	if err != nil {
		return 0, false
	}
	defer delete(data)
	rest := string(data)
	_, _ = strings.split_iterator(&rest, " ")
	field, ok := strings.split_iterator(&rest, " ")
	if !ok {
		return 0, false
	}
	pages, pok := strconv.parse_int(field)
	return pages * PAGE, pok
}

// peak_rss_kb returns the largest resident memory the process has had. It holds the load
// generator too, which is the same for every build that is compared.
peak_rss_kb :: proc() -> int {
	data, err := os.read_entire_file("/proc/self/status", context.allocator)
	if err != nil {
		return 0
	}
	defer delete(data)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "VmHWM:") {
			continue
		}
		value := strings.trim_space(strings.trim_suffix(line[len("VmHWM:"):], "kB"))
		kb, ok := strconv.parse_int(value)
		return ok ? kb : 0
	}
	return 0
}

run_memory :: proc(name: string, mode: string, count_heap: bool) -> bool {
	s := new(Bench_Server)
	defer free(s)
	used := strings.has_suffix(mode, "used")
	s.mode = .Quiet
	s.subscribe = mode == "sub" || mode == "sub_used"
	s.deflate = strings.has_prefix(mode, "deflate")
	s.shared = strings.has_prefix(mode, "deflate_shared")
	track: mem.Tracking_Allocator
	if count_heap {
		mem.tracking_allocator_init(&track, context.allocator, context.allocator)
		s.heap = &track
	}
	server_start(s) or_return
	payload := make_payload(MESSAGE, "text")
	defer delete(payload)
	frame: []u8
	if s.deflate {
		compressed, err := wc.compress_permessage(payload)
		if err != .None {
			return false
		}
		defer delete(compressed)
		frame = make_frame(compressed, .Text, true)
	} else {
		frame = make_frame(payload, .Text, false)
	}
	defer delete(frame)
	fds := make([]linux.Fd, MEM_CONNS + 1)
	defer delete(fds)
	for &fd in fds {
		fd = -1
	}
	defer for fd in fds {
		if fd >= 0 {
			linux.close(fd)
		}
	}
	// One warm-up connection allocates what the server allocates once.
	fds[MEM_CONNS] = client_connect(s.port, s.deflate) or_return
	exchange(fds[MEM_CONNS], frame, s.deflate) or_return
	time.sleep(100 * time.Millisecond)
	rss_before := rss_bytes() or_return
	heap_before := heap_bytes(s)
	for i in 0 ..< MEM_CONNS {
		fds[i] = client_connect(s.port, s.deflate) or_return
		if used {
			exchange(fds[i], frame, s.deflate) or_return
		}
	}
	time.sleep(300 * time.Millisecond)
	rss_after := rss_bytes() or_return
	heap_after := heap_bytes(s)
	if count_heap {
		fmt.printfln("case=%s heap_per_conn=%d peak_kb=%d", name, (heap_after - heap_before) / MEM_CONNS, peak_rss_kb())
	} else {
		fmt.printfln("case=%s rss_per_conn=%d peak_kb=%d", name, (rss_after - rss_before) / MEM_CONNS, peak_rss_kb())
	}
	server_stop(s)
	if count_heap {
		mem.tracking_allocator_destroy(&track)
	}
	return true
}

heap_bytes :: proc(s: ^Bench_Server) -> int {
	if s.heap == nil {
		return 0
	}
	sync.lock(&s.heap.mutex)
	defer sync.unlock(&s.heap.mutex)
	return int(s.heap.current_memory_allocated)
}

// exchange sends one message and reads the whole answer.
@(require_results)
exchange :: proc(fd: linux.Fd, frame: []u8, deflate: bool) -> bool {
	send_all(fd, frame) or_return
	head: [2]u8
	recv_all(fd, head[:]) or_return
	n := int(head[1] & 0x7f)
	if n > 125 || (!deflate && n != MESSAGE) {
		return false
	}
	body: [125]u8
	return recv_all(fd, body[:n])
}
