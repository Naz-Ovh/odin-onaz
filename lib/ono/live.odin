package ono

import "core:sync"
import "onaz:net/http/server"
import "onaz:net/sse"

// Live streams: answers that stay open after the handler has returned. See README.md, "Live streams".

// DEFAULT_LIVE_HEARTBEAT_SECONDS is the gap between heartbeats of a quiet event stream.
DEFAULT_LIVE_HEARTBEAT_SECONDS :: 15

// DEFAULT_LIVE_MAX_WAITING is the number of bytes a slow client may leave unsent.
DEFAULT_LIVE_MAX_WAITING :: 64 * 1024

// Live_Id names one open stream. It stays safe to use after the client has left.
Live_Id :: struct {
	loop:       ^Live_Loop,
	slot:       u32,
	generation: u64,
}

// Live is the handle of one open stream. It may be copied and used from any thread while the app lives.
Live :: struct($State: typeid) {
	using id: Live_Id,
}

// Live_Result tells what happened to the bytes: taken, not taken because the client is too slow,
// or not taken because the stream has ended.
Live_Result :: enum {
	Sent,
	Full,
	Closed,
}

// Live_When_Full decides what a client that does not read costs: the new bytes, or the stream.
Live_When_Full :: enum u8 {
	Refuse,
	Close,
}

// Live_Options configures one stream opened by live_open. The zero value selects the defaults.
// Memory: data is passed to on_close; the caller keeps it alive until the stream closes.
Live_Options :: struct {
	heartbeat_seconds: int, // Event streams only, in seconds. 0 = 15; a negative value turns heartbeats off.
	max_waiting_bytes: int, // Unsent bytes a slow client may leave waiting, in bytes. 0 = 64 KiB.
	when_full:         Live_When_Full, // Refuse (0): new writes fail with .Full. Close: a full buffer ends the stream.
	max_seconds:       int, // Stream lifetime in seconds. 0 means no limit.
	on_close:          proc(live: Live_Id, data: rawptr), // Runs once when the stream ends, on its loop thread.
	data:              rawptr, // Passed to on_close. The caller owns it.
}

// live_open keeps a stream from stream_begin or sse_begin open after the handler returns. Then return streamed().
// Fails: false for a nil context, no open stream, a HEAD request, a stopping server, or in the test client.
// Memory: the returned Live handle stays safe after the client leaves. Writes continue with live_write/live_event.
// Thread: call it in the handler, on the request loop. Use: live, ok := ono.live_open(c)
// See: live_write, live_event, live_end, sse_begin, stream_begin
@(require_results)
live_open :: proc(c: ^Ctx($S), opts := Live_Options{}) -> (live: Live(S), ok: bool) {
	if c == nil {
		return {}, false
	}
	id := live_open_request(&c.request, opts) or_return
	return Live(S){id = id}, true
}

// live_open_request is live_open for any state type.
@(private, require_results)
live_open_request :: proc(r: ^Request, opts: Live_Options) -> (Live_Id, bool) {
	if !r.stream_active || r._loops == nil {
		return {}, false
	}
	ll := (cast(^Live_Loop)r._loops.live_loop)
	if ll == nil || ll != live_current || !live_accepting(ll) {
		return {}, false
	}
	h := r.raw_resp
	event_stream := r._stream_state.event_stream ||
	                server.response_live_has_header(h, "Content-Type", "text/event-stream")
	if event_stream {
		// It fails only when the head has already gone out, and then nothing can be added.
		_ = server.response_header(h, "X-Accel-Buffering", "no")
	}
	id, ok := live_slot_open(ll, h, opts, event_stream)
	if ok {
		r.stream_active = false // The end of the handler leaves the stream open.
	}
	return id, ok
}

// live_write sends data on an open stream. Bytes that cannot leave at once are copied for the loop.
// Fails: .Full when the waiting room is full and when_full is Refuse (or on allocation failure);
// .Closed when the stream ended. An empty write reports the stream state.
// Memory: data is copied when it must wait; on the loop thread idle it is sent in place.
// Thread: any thread. See: live_event, live_open, Live_Result
live_write :: proc(live: Live($S), data: []u8) -> Live_Result {
	ll := live.loop
	if ll == nil {
		return .Closed
	}
	if len(data) == 0 {
		return .Sent if live_alive(ll, live.id) else .Closed
	}
	if ll == live_current && !ll.busy {
		if res, done := live_write_now(ll, live.id, data); done {
			return res
		}
	}
	msg := live_msg_bytes(data, ll.allocator)
	if msg == nil {
		return .Full
	}
	defer live_msg_release(msg)
	return live_post_msg(ll, live.id, msg)
}

// live_event sends one server-sent event on an open stream.
// Fails: .Full when the waiting room is full (Refuse), allocation fails, or the encoder refuses the
// event (a line break in event or id, a CR in data); .Closed when the stream ended.
// Memory: ev texts are copied when the event must wait. Thread: any thread.
// See: live_write, live_open, sse_send
live_event :: proc(live: Live($S), ev: sse.Event) -> Live_Result {
	ll := live.loop
	if ll == nil {
		return .Closed
	}
	if ll == live_current && !ll.busy {
		if res, done := live_event_now(ll, live.id, ev); done {
			return res
		}
	}
	msg := live_msg_event(ev, ll.allocator)
	if msg == nil {
		return .Full
	}
	defer live_msg_release(msg)
	return live_post_msg(ll, live.id, msg)
}

// live_end ends an open stream after its waiting bytes. A client that does not read is dropped after 30 seconds.
// Fails: false when the stream has already ended. Thread: any thread. See: live_open, live_write
live_end :: proc(live: Live($S)) -> bool {
	return live_end_id(live.id)
}

// live_end_id is live_end for any state type.
@(private)
live_end_id :: proc(id: Live_Id) -> bool {
	ll := id.loop
	if ll == nil {
		return false
	}
	sync.mutex_lock(&ll.mu)
	slot := live_find_open_locked(ll, id)
	ok := slot != nil
	if ok {
		slot.closing = true
		ok = live_append_locked(ll, Live_Item{kind = .End, slot = id.slot, generation = id.generation})
	}
	sync.mutex_unlock(&ll.mu)
	live_run_own(ll)
	return ok
}
