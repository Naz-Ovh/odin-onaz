package ono

import "base:intrinsics"
import "core:mem"
import "core:slice"
import "core:sync"
import "onaz:net/sse"

// LIVE_STACK_BYTES is the largest piece that is framed on the stack.
@(private)
LIVE_STACK_BYTES :: 4096

// LIVE_FRAME_PREFIX is the room for the size line of an HTTP chunk: 16 hex digits and CRLF.
@(private)
LIVE_FRAME_PREFIX :: 18

// Live_Msg is one encoded piece that any number of streams share. Its bytes follow it in the
// same block and never change after it is made.
@(private)
Live_Msg :: struct {
	refs:      int, // Atomic.
	allocator: mem.Allocator,
	size:      int, // Of the whole block.
	framed:    []u8, // As an HTTP chunk.
	raw:       []u8, // The piece alone, for HTTP/1.0.
	id:        string, // The id of an event, for Last-Event-ID.
}

// live_wire is the form of msg for one kind of stream.
@(private)
live_wire :: #force_inline proc(msg: ^Live_Msg, chunked: bool) -> []u8 {
	return msg.framed if chunked else msg.raw
}

// live_frame puts the chunk size and the line ends around the n bytes at buf[LIVE_FRAME_PREFIX:].
@(private)
live_frame :: proc(buf: []u8, n: int) -> (framed, raw: []u8) {
	end := LIVE_FRAME_PREFIX + n
	buf[end], buf[end + 1] = '\r', '\n'
	buf[LIVE_FRAME_PREFIX - 2], buf[LIVE_FRAME_PREFIX - 1] = '\r', '\n'
	start := LIVE_FRAME_PREFIX - 2
	digits := "0123456789abcdef"
	v := n
	for {
		start -= 1
		buf[start] = digits[v & 15]
		v >>= 4
		if v == 0 {
			break
		}
	}
	return buf[start:end + 2], buf[LIVE_FRAME_PREFIX:end]
}

// live_msg_alloc makes a message with room for a piece of room bytes and a copy of id.
@(private, require_results)
live_msg_alloc :: proc(room: int, id: string, allocator: mem.Allocator) -> (msg: ^Live_Msg, buf: []u8) {
	overhead := size_of(Live_Msg) + LIVE_FRAME_PREFIX + 2
	if room > max(int) - overhead - len(id) {
		return nil, nil
	}
	size := overhead + room + len(id)
	block, err := mem.alloc_bytes_non_zeroed(size, align_of(Live_Msg), allocator)
	if err != nil {
		return nil, nil
	}
	msg = cast(^Live_Msg)raw_data(block)
	msg^ = Live_Msg{refs = 1, allocator = allocator, size = size}
	body := block[size_of(Live_Msg):]
	at := len(body) - len(id)
	copy(body[at:], id)
	msg.id = string(body[at:])
	return msg, body[:at]
}

// live_msg_bytes copies data into a framed message.
@(private, require_results)
live_msg_bytes :: proc(data: []u8, allocator: mem.Allocator) -> ^Live_Msg {
	msg, buf := live_msg_alloc(len(data), "", allocator)
	if msg != nil {
		copy(buf[LIVE_FRAME_PREFIX:], data)
		msg.framed, msg.raw = live_frame(buf, len(data))
	}
	return msg
}

// live_msg_raw copies bytes that are sent as they are: the rest of a piece that is already framed.
@(private, require_results)
live_msg_raw :: proc(data: []u8, allocator: mem.Allocator) -> ^Live_Msg {
	msg, buf := live_msg_alloc(len(data), "", allocator)
	if msg != nil {
		copy(buf, data)
		msg.raw = buf[:len(data)]
		msg.framed = msg.raw
	}
	return msg
}

// live_event_bound is a size that the encoded event never passes.
@(private)
live_event_bound :: proc(ev: sse.Event) -> int {
	lines := 1
	for i in 0 ..< len(ev.data) {
		if ev.data[i] == '\n' {
			lines += 1
		}
	}
	// "event: ", "id: " and "retry: " with their line ends, "data: " per line, the empty line.
	return len(ev.event) + len(ev.id) + len(ev.data) + lines * 7 + 8 + 5 + 28 + 1
}

// live_encode writes the event into buf, which holds live_event_bound bytes. The encoder refuses
// every value that would start a new field.
@(private, require_results)
live_encode :: proc(buf: []u8, ev: sse.Event) -> (n: int, ok: bool) {
	out := slice.into_dynamic(buf)
	if sse.write_event(&out, ev) != .None {
		return 0, false
	}
	return len(out), true
}

// live_msg_event encodes an event once. It returns nil for an event the encoder refuses.
@(private, require_results)
live_msg_event :: proc(ev: sse.Event, allocator: mem.Allocator) -> ^Live_Msg {
	bound := live_event_bound(ev)
	msg, buf := live_msg_alloc(bound, ev.id if ev.has_id else "", allocator)
	if msg == nil {
		return nil
	}
	n, ok := live_encode(buf[LIVE_FRAME_PREFIX:][:bound], ev)
	if !ok {
		live_msg_release(msg)
		return nil
	}
	msg.framed, msg.raw = live_frame(buf, n)
	return msg
}

// live_msg_retain adds a reference.
@(private)
live_msg_retain :: #force_inline proc(msg: ^Live_Msg) {
	// Relaxed: the caller already holds a reference, so the message cannot go away meanwhile.
	sync.atomic_add_explicit(&msg.refs, 1, .Relaxed)
}

// live_msg_release drops a reference and frees the message with the last one.
@(private)
live_msg_release :: proc(msg: ^Live_Msg) {
	// Release publishes this holder's reads; the Acquire fence of the last one sees all of them.
	if sync.atomic_sub_explicit(&msg.refs, 1, .Release) != 1 {
		return
	}
	intrinsics.atomic_thread_fence(.Acquire)
	mem.free_with_size(msg, msg.size, msg.allocator)
}
