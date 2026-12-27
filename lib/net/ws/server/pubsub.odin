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

// pub_queue_append appends one delivery reference to c's queue,
// growing the backing array geometrically (len(c.pub_queue) is its
// allocated capacity; pub_queue_len is the live count).
@(require_results)
pub_queue_append :: proc(c: ^Conn, job: Pending_Publish, allocator: runtime.Allocator) -> bool {
	if !ensure_ext(c) {
		return false
	}
	e := c.ext
	if e.pub_queue_len == len(e.pub_queue) {
		new_cap := max(16, len(e.pub_queue) * 2)
		grown, aerr := make([]Pending_Publish, new_cap, allocator)
		if aerr != nil {
			return false
		}
		copy(grown[:e.pub_queue_len], e.pub_queue[:e.pub_queue_len])
		delete(e.pub_queue, allocator)
		e.pub_queue = grown
	}
	e.pub_queue[e.pub_queue_len] = job
	e.pub_queue_len += 1
	return true
}

// pending_frame_add registers one owned shared frame in the current
// publication batch.
@(require_results)
pending_frame_add :: proc(srv: ^Server, frame: []u8) -> bool {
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
	srv.pending_frames[srv.pending_frames_len] = Pending_Frame{frame = frame}
	srv.pending_frames_len += 1
	return true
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
	live := 0
	deflate_live := 0
	for sub in subs {
		if sub != nil && !sub.cleaned && !sub.dead {
			live += 1
			if sub.deflate_on {
				deflate_live += 1
			}
		}
	}
	if live == 0 {
		return 0
	}
	// Invalid text used to be queued per subscriber and dropped at
	// send time; validate once here and report the same queued count.
	if kind == .Text && !wc.utf8_validate(data) {
		return live
	}
	frame, frame_ok := make_published_frame(srv, kind, data, false)
	if !frame_ok {
		return 0
	}
	compressed: []u8
	if deflate_live > 0 && len(data) > 0 && srv.opts.permessage_deflate && srv.opts.shared_compressor {
		if payload, cerr := wc.compress_permessage(data, srv.allocator); cerr == .None {
			compressed, _ = make_published_frame(srv, kind, payload, true)
			delete(payload, srv.allocator)
		}
	}
	queued := 0
	for sub in subs {
		if sub == nil || sub.cleaned || sub.dead {
			continue
		}
		chosen := frame
		if compressed != nil && sub.deflate_on {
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
	return queued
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

// drain_pending sends every subscriber's queued publications as
// one corked batch per subscriber. Runs only from the server post
// hook, so a burst of publishes inside one iteration is delivered
// together at its boundary: cork, write all shared frames, one flush
// (plus any cork-overflow flushes for very large backlogs) per
// subscriber. The batch lists are detached first so a publish from a
// close callback during the drain starts a fresh batch.
drain_pending :: proc(srv: ^Server) {
	dirty_len := srv.pub_dirty_len
	dirty := srv.pub_dirty
	srv.pub_dirty = nil
	srv.pub_dirty_len = 0
	frame_len := srv.pending_frames_len
	frames := srv.pending_frames
	srv.pending_frames = nil
	srv.pending_frames_len = 0
	for i in 0 ..< dirty_len {
		c := dirty[i]
		if c == nil {
			continue
		}
		if c.ext == nil {
			continue
		}
		e := c.ext
		backing := e.pub_queue
		qlen := e.pub_queue_len
		e.pub_queue = nil
		e.pub_queue_len = 0
		if qlen > 0 && backing != nil && !c.cleaned && !c.dead {
			corked := loop.cork(srv.loop_ptr, c.sock) == .None
			queue := backing[:qlen]
			for job in queue {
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
	if dirty != nil {
		delete(dirty, srv.allocator)
	}
	if frames != nil {
		for i in 0 ..< frame_len {
			delete(frames[i].frame, srv.allocator)
		}
		delete(frames, srv.allocator)
	}
}
