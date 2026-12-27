package ws_server

// Flat pub/sub store and batched fan-out drain. One encoded frame is
// shared by every queued subscriber delivery; per-subscriber queues
// hold references and drain_pending writes each subscriber backlog
// as one corked batch at the loop post-hook boundary.

import "base:runtime"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// ---------------- pub/sub (flat store) ----------------

topic_index :: proc(srv: ^Server, name: string) -> int {
	for t, i in srv.topics {
		if t.name == name {
			return i
		}
	}
	return -1
}

ensure_topic :: proc(srv: ^Server, name: string) -> int {
	idx := topic_index(srv, name)
	if idx >= 0 {
		return idx
	}
	cloned, ok := clone_string(name, srv.allocator)
	if !ok {
		return -1
	}
	grown, aerr := make([]Topic, len(srv.topics) + 1, srv.allocator)
	if aerr != nil {
		free_string(cloned, srv.allocator)
		return -1
	}
	copy(grown, srv.topics)
	grown[len(srv.topics)] = Topic{name = cloned}
	delete(srv.topics, srv.allocator)
	srv.topics = grown
	return len(grown) - 1
}

topic_remove_sub :: proc(srv: ^Server, name: string, c: ^Conn) {
	idx := topic_index(srv, name)
	if idx < 0 {
		return
	}
	subs := &srv.topics[idx].subs
	for i in 0 ..< len(subs^) {
		if subs^[i] == c {
			subs^[i] = subs^[len(subs^) - 1]
			subs^ = subs^[:len(subs^) - 1]
			break
		}
	}
	if len(subs^) == 0 {
		free_string(srv.topics[idx].name, srv.allocator)
		delete(subs^, srv.allocator)
		last := len(srv.topics) - 1
		srv.topics[idx] = srv.topics[last]
		srv.topics = srv.topics[:last]
	}
}

// subscribe adds c to topic (idempotent) [high].
@(require_results)
subscribe :: proc(c: ^Conn, topic: string) -> Error {
	if c == nil || c.server == nil || c.cleaned {
		return .Closed
	}
	if c.ext != nil {
		for existing in c.ext.subs {
			if existing == topic {
				return .None
			}
		}
	}
	if !ensure_ext(c) {
		return .Out_Of_Memory
	}
	e := c.ext
	srv := c.server
	idx := ensure_topic(srv, topic)
	if idx < 0 {
		return .Out_Of_Memory
	}
	grown_subs, ok := buf_append_conn(srv.topics[idx].subs, c, srv.allocator)
	if !ok {
		return .Out_Of_Memory
	}
	srv.topics[idx].subs = grown_subs
	cloned, cok := clone_string(topic, conn_allocator(c))
	if !cok {
		return .Out_Of_Memory
	}
	need := len(e.subs) + 1
	grown_names, aerr := make([]string, need, conn_allocator(c))
	if aerr != nil {
		free_string(cloned, conn_allocator(c))
		return .Out_Of_Memory
	}
	copy(grown_names, e.subs)
	grown_names[len(e.subs)] = cloned
	delete(e.subs, conn_allocator(c))
	e.subs = grown_names
	return .None
}

// unsubscribe removes c from topic (idempotent) [high].
@(require_results)
unsubscribe :: proc(c: ^Conn, topic: string) -> Error {
	if c == nil || c.server == nil {
		return .Invalid
	}
	if c.ext == nil {
		return .None
	}
	e := c.ext
	found := false
	for i in 0 ..< len(e.subs) {
		if e.subs[i] == topic {
			free_string(e.subs[i], conn_allocator(c))
			e.subs[i] = e.subs[len(e.subs) - 1]
			e.subs = e.subs[:len(e.subs) - 1]
			found = true
			break
		}
	}
	if found {
		topic_remove_sub(c.server, topic, c)
	}
	return .None
}

// subscriber_count reports how many connections subscribe to topic.
subscriber_count :: proc(srv: ^Server, topic: string) -> int {
	if srv == nil {
		return 0
	}
	idx := topic_index(srv, topic)
	if idx < 0 {
		return 0
	}
	return len(srv.topics[idx].subs)
}

// dirty_append registers c in the dirty-subscriber batch list,
// growing the backing array geometrically.
@(require_results)
dirty_append :: proc(srv: ^Server, c: ^Conn) -> bool {
	if srv.pub_dirty_len == len(srv.pub_dirty) {
		new_cap := max(64, len(srv.pub_dirty) * 2)
		grown, aerr := make([]^Conn, new_cap, srv.allocator)
		if aerr != nil {
			return false
		}
		copy(grown[:srv.pub_dirty_len], srv.pub_dirty[:srv.pub_dirty_len])
		delete(srv.pub_dirty, srv.allocator)
		srv.pub_dirty = grown
	}
	srv.pub_dirty[srv.pub_dirty_len] = c
	srv.pub_dirty_len += 1
	return true
}

// pub_queue_append adds one delivery reference to c's queue. The first one is stored in the
// extension; the array for the others grows geometrically.
@(require_results)
pub_queue_append :: proc(c: ^Conn, job: Pending_Publish, allocator: runtime.Allocator) -> bool {
	if !ensure_ext(c) {
		return false
	}
	e := c.ext
	if e.pub_queue_len == 0 {
		e.pub_first = job
		e.pub_queue_len = 1
		return true
	}
	at := e.pub_queue_len - 1
	if at == len(e.pub_queue) {
		new_cap := max(8, len(e.pub_queue) * 2)
		grown, aerr := make([]Pending_Publish, new_cap, allocator)
		if aerr != nil {
			return false
		}
		copy(grown, e.pub_queue)
		delete(e.pub_queue, allocator)
		e.pub_queue = grown
	}
	e.pub_queue[at] = job
	e.pub_queue_len += 1
	return true
}

// pending_frame_add_full registers one frame entry in the current publication batch.
@(require_results)
pending_frame_add_full :: proc(srv: ^Server, entry: Pending_Frame) -> bool {
	if srv.pending_frames_len == len(srv.pending_frames) {
		new_cap := max(64, len(srv.pending_frames) * 2)
		grown, aerr := make([]Pending_Frame, new_cap, srv.allocator)
		if aerr != nil {
			return false
		}
		copy(grown[:srv.pending_frames_len], srv.pending_frames[:srv.pending_frames_len])
		delete(srv.pending_frames, srv.allocator)
		srv.pending_frames = grown
	}
	srv.pending_frames[srv.pending_frames_len] = entry
	srv.pending_frames_len += 1
	return true
}

// pending_frame_add registers one owned shared frame in the current
// publication batch.
@(require_results)
pending_frame_add :: proc(srv: ^Server, frame: []u8) -> bool {
	return pending_frame_add_full(srv, Pending_Frame{frame = frame})
}

// pending_frame_drop frees an owned frame or calls the release hook of a shared one.
pending_frame_drop :: proc(srv: ^Server, entry: ^Pending_Frame) {
	if entry == nil {
		return
	}
	if entry.release != nil {
		entry.release(entry.release_data)
		entry^ = {}
		return
	}
	if len(entry.frame) > 0 {
		delete(entry.frame, srv.allocator)
	}
	if len(entry.compressed) > 0 {
		delete(entry.compressed, srv.allocator)
	}
	entry^ = {}
}

// make_published_frame builds and registers one shared encoded frame.
@(require_results)
make_published_frame :: proc(srv: ^Server, kind: Message_Kind, payload: []u8, rsv1: bool) -> ([]u8, bool) {
	opcode := wc.Opcode.Text if kind == .Text else wc.Opcode.Binary
	hlen := wc.header_len_of(len(payload), false)
	if len(payload) > max(int) - hlen {
		return nil, false
	}
	frame, aerr := make([]u8, hlen + len(payload), srv.allocator)
	if aerr != nil {
		return nil, false
	}
	hn, herr := wc.encode_message_header(frame[:], opcode, len(payload), true, rsv1, {}, false)
	if herr != .None || hn != hlen {
		delete(frame, srv.allocator)
		return nil, false
	}
	if len(payload) > 0 {
		copy(frame[hlen:], payload)
	}
	if !pending_frame_add(srv, frame) {
		delete(frame, srv.allocator)
		return nil, false
	}
	return frame, true
}

// publish_from queues one delivery per subscriber into that
// subscriber's own queue (registering it dirty on first use). The
// frame is encoded once into a shared owned buffer; with a shared
// compressor the deflate connections also share one compressed frame.
// The post-hook drain sends that frame per subscriber as one corked
// batch. Returns the queued delivery count.
publish_from :: proc(srv: ^Server, topic: string, kind: Message_Kind, data: []u8) -> int {
	if srv == nil {
		return 0
	}
	idx := topic_index(srv, topic)
	if idx < 0 {
		return 0
	}
	subs := srv.topics[idx].subs
	if len(subs) == 0 {
		return 0
	}
	// Invalid text used to be queued per subscriber and dropped at
	// send time; validate once here and report the same queued count.
	if kind == .Text && !wc.utf8_validate(data) {
		live := 0
		for sub in subs {
			if sub != nil && !sub.cleaned && !sub.dead {
				live += 1
			}
		}
		return live
	}
	// One pass over the subscribers: each frame is built when the first one needs it.
	frame, compressed: []u8
	share := len(data) > 0 && srv.opts.permessage_deflate && srv.opts.shared_compressor
	queued := 0
	for sub in subs {
		if sub == nil || sub.cleaned || sub.dead {
			continue
		}
		if frame == nil {
			made, ok := make_published_frame(srv, kind, data, false)
			if !ok {
				return 0
			}
			frame = made
		}
		chosen := frame
		if share && sub.deflate_on {
			if compressed == nil {
				if payload, cerr := wc.compress_permessage(data, srv.allocator); cerr == .None {
					compressed, _ = make_published_frame(srv, kind, payload, true)
					delete(payload, srv.allocator)
				}
				share = compressed != nil
			}
			if compressed != nil {
				chosen = compressed
			}
		}
		first := sub.ext == nil || sub.ext.pub_queue_len == 0
		if !pub_queue_append(sub, Pending_Publish{kind = kind, data = chosen}, srv.allocator) {
			continue
		}
		if first && !dirty_append(srv, sub) {
			sub.ext.pub_queue_len -= 1
			continue
		}
		queued += 1
	}
	return queued
}

// server_publish_shared queues deliveries of an already encoded frame that is shared with other
// servers. plain goes to plain subscribers and compressed, when non-empty, to deflated ones.
// Subscribers equal to skip are left out, and skip_extra (when set) can leave out more. When
// taken is true the server keeps one reference until its next drain or destroy, then calls
// release(release_data) once. With no eligible subscriber nothing is queued and taken is false.
@(require_results)
server_publish_shared :: proc(
	srv: ^Server,
	topic: string,
	kind: Message_Kind,
	plain: []u8,
	compressed: []u8,
	skip: ^Conn,
	release: proc(data: rawptr),
	release_data: rawptr,
	skip_extra: proc(data: rawptr, c: ^Conn) -> bool = nil,
	skip_extra_data: rawptr = nil,
) -> (queued: int, taken: bool) {
	if srv == nil || len(plain) < 2 {
		return 0, false
	}
	idx := topic_index(srv, topic)
	if idx < 0 {
		return 0, false
	}
	subs := srv.topics[idx].subs
	eligible := 0
	for sub in subs {
		if sub == nil || sub == skip || sub.cleaned || sub.dead {
			continue
		}
		if skip_extra != nil && skip_extra(skip_extra_data, sub) {
			continue
		}
		eligible += 1
	}
	if eligible == 0 {
		return 0, false
	}
	entry := Pending_Frame{frame = plain, compressed = compressed, release = release, release_data = release_data}
	if !pending_frame_add_full(srv, entry) {
		return 0, false
	}
	for sub in subs {
		if sub == nil || sub == skip || sub.cleaned || sub.dead {
			continue
		}
		if skip_extra != nil && skip_extra(skip_extra_data, sub) {
			continue
		}
		chosen := plain
		if sub.deflate_on && len(compressed) > 0 {
			chosen = compressed
		}
		first := sub.ext == nil || sub.ext.pub_queue_len == 0
		if !pub_queue_append(sub, Pending_Publish{kind = kind, data = chosen}, srv.allocator) {
			continue
		}
		if first && !dirty_append(srv, sub) {
			sub.ext.pub_queue_len -= 1
			continue
		}
		queued += 1
	}
	return queued, true
}

// remove_dirty unregisters c from the dirty-subscriber list.
remove_dirty :: proc(srv: ^Server, c: ^Conn) {
	for i in 0 ..< srv.pub_dirty_len {
		if srv.pub_dirty[i] == c {
			srv.pub_dirty[i] = srv.pub_dirty[srv.pub_dirty_len - 1]
			srv.pub_dirty_len -= 1
			return
		}
	}
}

// publish queues a Text delivery to every subscriber of topic
// (including c when subscribed), batched to the next loop
// iteration boundary. Returns the queued delivery count [high].
publish :: proc(c: ^Conn, topic: string, msg: string) -> int {
	if c == nil || c.server == nil {
		return 0
	}
	return publish_from(c.server, topic, .Text, transmute([]u8)msg)
}

// publish_binary is publish for Binary messages [high].
publish_binary :: proc(c: ^Conn, topic: string, msg: []u8) -> int {
	if c == nil || c.server == nil {
		return 0
	}
	return publish_from(c.server, topic, .Binary, msg)
}

// server_publish queues a Text delivery from the server itself.
server_publish :: proc(srv: ^Server, topic: string, msg: string) -> int {
	if srv == nil {
		return 0
	}
	return publish_from(srv, topic, .Text, transmute([]u8)msg)
}

// server_publish_binary queues a Binary delivery from the server.
server_publish_binary :: proc(srv: ^Server, topic: string, msg: []u8) -> int {
	if srv == nil {
		return 0
	}
	return publish_from(srv, topic, .Binary, msg)
}

// server_drain_pending delivers every queued publication now. It runs only on the loop thread,
// after the server post hook already ran, for a publication queued by a local callback.
server_drain_pending :: proc(srv: ^Server) {
	if srv == nil || srv.destroyed {
		return
	}
	drain_pending(srv)
}

// drain_pending sends every subscriber's queued publications. Runs only from the server post
// hook, so a burst of publishes inside one iteration is delivered together at its boundary:
// one delivery is written straight from the shared frame, more are corked into one write (plus
// any cork-overflow flushes). The batch lists are detached first so a publish from a close
// callback during the drain starts a fresh batch.
drain_pending :: proc(srv: ^Server) {
	dirty_len := srv.pub_dirty_len
	frame_len := srv.pending_frames_len
	if dirty_len == 0 && frame_len == 0 {
		return
	}
	dirty := srv.pub_dirty
	srv.pub_dirty = srv.spare_dirty
	srv.spare_dirty = nil
	srv.pub_dirty_len = 0
	frames := srv.pending_frames
	srv.pending_frames = srv.spare_frames
	srv.spare_frames = nil
	srv.pending_frames_len = 0
	for i in 0 ..< dirty_len {
		c := dirty[i]
		if c == nil || c.ext == nil {
			continue
		}
		drain_conn(srv, c)
	}
	for i in 0 ..< frame_len {
		pending_frame_drop(srv, &frames[i])
	}
	keep_arrays(srv, dirty, frames)
}

// keep_arrays gives the arrays of a drained batch to the next one. A callback that published
// during the drain has arrays of its own, so one pair is freed then.
keep_arrays :: proc(srv: ^Server, dirty: []^Conn, frames: []Pending_Frame) {
	if srv.spare_dirty == nil {
		srv.spare_dirty = dirty
	} else {
		delete(dirty, srv.allocator)
	}
	if srv.spare_frames == nil {
		srv.spare_frames = frames
	} else {
		delete(frames, srv.allocator)
	}
}

// drain_conn sends the queue of one subscriber and empties it.
drain_conn :: proc(srv: ^Server, c: ^Conn) {
	e := c.ext
	first := e.pub_first
	backing := e.pub_queue
	qlen := e.pub_queue_len
	e.pub_queue = nil
	e.pub_queue_len = 0
	if qlen > 0 && !c.cleaned && !c.dead {
		// A single frame needs no cork: it goes to the socket without a copy.
		corked := qlen > 1 && loop.cork(srv.loop_ptr, c.sock) == .None
		if !c.close_sent && c.state == .Open {
			send_pub_frame(c, first)
		}
		for job in backing[:max(0, qlen - 1)] {
			if !c.cleaned && !c.dead && !c.close_sent && c.state == .Open {
				send_pub_frame(c, job)
			}
		}
		if corked && !c.cleaned {
			_ = loop.uncork(srv.loop_ptr, c.sock)
		}
	}
	if backing != nil {
		delete(backing, srv.allocator)
	}
}
