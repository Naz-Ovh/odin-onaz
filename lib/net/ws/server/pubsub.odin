package ws_server

// Flat pub/sub store and batched fan-out drain. One encoded frame is
// shared by every queued subscriber delivery; per-subscriber queues
// hold references and drain_pending writes each subscriber backlog
// as one corked batch at the loop post-hook boundary.

import "base:runtime"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// ---------------- pub/sub (flat store) ----------------
// The topic hash table, the topic list and the subscription records
// live in lists.odin; subscribe/unsubscribe below are constant time.

// subscribe adds c to topic (idempotent) [high].
@(require_results)
subscribe :: proc(c: ^Conn, topic: string) -> Error {
	if c == nil || c.server == nil || c.cleaned {
		return .Closed
	}
	srv := c.server
	t := topic_find(srv, topic)
	if t != nil && conn_sub_find(c, t) != nil {
		return .None
	}
	if !ensure_ext(c) {
		return .Out_Of_Memory
	}
	made := false
	if t == nil {
		t = ensure_topic(srv, topic)
		if t == nil {
			return .Out_Of_Memory
		}
		made = true
	}
	a := srv.allocator
	sub, aerr := new(Sub, a)
	if aerr != nil || sub == nil {
		if made {
			topic_unlink(srv, t)
		}
		return .Out_Of_Memory
	}
	sub^ = Sub{topic = t, conn = c, conn_hash_slot = -1}
	// Every allocation happens before the record is linked on both
	// sides, so a failure leaves no half subscription behind.
	if !conn_sub_prepare(c, a) || !topic_sub_append(t, sub, a) {
		free(sub, a)
		if made {
			topic_unlink(srv, t)
		}
		return .Out_Of_Memory
	}
	if !conn_sub_append(c, sub, a) {
		topic_sub_remove(t, sub)
		free(sub, a)
		if made && t.subs_len == 0 {
			topic_unlink(srv, t)
		}
		return .Out_Of_Memory
	}
	conn_sub_insert(c, sub)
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
	srv := c.server
	t := topic_find(srv, topic)
	if t == nil {
		return .None
	}
	sub := conn_sub_find(c, t)
	if sub == nil {
		return .None
	}
	sub_unlink(srv, sub)
	return .None
}

// subscriber_count reports how many connections subscribe to topic.
subscriber_count :: proc(srv: ^Server, topic: string) -> int {
	if srv == nil {
		return 0
	}
	t := topic_find(srv, topic)
	if t == nil {
		return 0
	}
	return t.subs_len
}

// dirty_append registers c in the dirty-subscriber batch list,
// growing the backing array geometrically.
@(require_results)
dirty_append :: proc(srv: ^Server, c: ^Conn) -> bool {
	grown, ok := vec_reserve(srv.pub_dirty, srv.pub_dirty_len, 64, srv.allocator)
	if !ok {
		return false
	}
	srv.pub_dirty = grown
	c.dirty_pos = u32(srv.pub_dirty_len)
	srv.pub_dirty[srv.pub_dirty_len] = c
	srv.pub_dirty_len += 1
	return true
}

// pub_queue_add_bytes adds n to e's queued frame bytes, saturating at max(u32).
@(private)
pub_queue_add_bytes :: proc(e: ^Conn_Ext, n: int) {
	if e == nil || n <= 0 {
		return
	}
	total := u64(e.pub_queue_bytes) + u64(n)
	e.pub_queue_bytes = u32(min(total, u64(max(u32))))
}

// pub_queue_undo_append drops one rolled-back append from c's queue counts.
@(private)
pub_queue_undo_append :: proc(c: ^Conn, data_len: int) {
	if c == nil || c.ext == nil {
		return
	}
	e := c.ext
	if e.pub_queue_len > 0 {
		e.pub_queue_len -= 1
	}
	if data_len > 0 && u64(e.pub_queue_bytes) >= u64(data_len) {
		e.pub_queue_bytes -= u32(data_len)
	}
	if e.pub_queue_len == 0 {
		e.pub_queue_bytes = 0
	}
}

// server_add_queued_bytes adds n frame bytes to srv's since-drain count, saturating at max(int).
@(private)
server_add_queued_bytes :: proc(srv: ^Server, n: int) {
	if srv == nil || n <= 0 {
		return
	}
	srv.queued_bytes = min(srv.queued_bytes + u64(n), u64(max(int)))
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
		pub_queue_add_bytes(e, len(job.data))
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
	pub_queue_add_bytes(e, len(job.data))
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
	t := topic_find(srv, topic)
	if t == nil || t.subs_len == 0 {
		return 0
	}
	// Invalid text used to be queued per subscriber and dropped at
	// send time; validate once here and report the same queued count.
	if kind == .Text && !wc.utf8_validate(data) {
		live := 0
		for sub in t.members[:t.subs_len] {
			if sub != nil && !sub.cleaned && !sub.dead {
				live += 1
			}
		}
		return live
	}
	// One pass over the subscribers: each frame is built when the first one needs it.
	// No callback runs in this loop, so the member list cannot change under it.
	frame, compressed: []u8
	share := len(data) > 0 && srv.opts.permessage_deflate && srv.opts.shared_compressor
	queued := 0
	for sub in t.members[:t.subs_len] {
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
			pub_queue_undo_append(sub, len(chosen))
			continue
		}
		queued += 1
	}
	if queued > 0 {
		frame_bytes := len(frame)
		if len(compressed) > frame_bytes {
			frame_bytes = len(compressed)
		}
		server_add_queued_bytes(srv, frame_bytes)
	}
	return queued
}

// publish_snapshot_begin copies the members of t into a snapshot list.
// The reused server buffer serves the outermost publish; a nested one
// (a skip callback that publishes again) gets a temporary array.
@(require_results)
publish_snapshot_begin :: proc(srv: ^Server, t: ^Topic) -> (snap: []^Conn, owned: []^Conn) {
	if srv.pub_snapshot_depth == 0 {
		for len(srv.pub_snapshot) < t.subs_len {
			grown, ok := vec_reserve(srv.pub_snapshot, len(srv.pub_snapshot), 64, srv.allocator)
			if !ok {
				return nil, nil
			}
			srv.pub_snapshot = grown
		}
		copy(srv.pub_snapshot, t.members[:t.subs_len])
		srv.pub_snapshot_depth = 1
		return srv.pub_snapshot[:t.subs_len], nil
	}
	temp, aerr := make([]^Conn, t.subs_len, srv.allocator)
	if aerr != nil {
		return nil, nil
	}
	copy(temp, t.members[:t.subs_len])
	return temp, temp
}

// publish_snapshot_end finishes a snapshot from publish_snapshot_begin.
publish_snapshot_end :: proc(srv: ^Server, owned: []^Conn) {
	if owned != nil {
		delete(owned, srv.allocator)
	} else {
		srv.pub_snapshot_depth = 0
	}
}

// server_publish_shared queues deliveries of an already encoded frame that is shared with other
// servers. plain goes to plain subscribers and compressed, when non-empty, to deflated ones.
// Subscribers equal to skip are left out, and skip_extra (when set) can leave out more. When
// taken is true the server keeps one reference until its next drain or destroy, then calls
// release(release_data) once. With no eligible subscriber nothing is queued and taken is false.
// The members are snapshotted first: skip_extra may unsubscribe or close
// members, or end the topic, and the snapshot keeps both passes safe.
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
	t := topic_find(srv, topic)
	if t == nil || t.subs_len == 0 {
		return 0, false
	}
	// Without a callback nothing can change the members during the publish.
	snap := t.members[:t.subs_len]
	owned: []^Conn
	if skip_extra != nil {
		snap, owned = publish_snapshot_begin(srv, t)
		if snap == nil {
			return 0, false
		}
	}
	defer if skip_extra != nil {
		publish_snapshot_end(srv, owned)
	}
	eligible := 0
	for sub in snap {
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
	for sub in snap {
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
			pub_queue_undo_append(sub, len(chosen))
			continue
		}
		queued += 1
	}
	if queued > 0 {
		frame_bytes := len(plain)
		if len(compressed) > frame_bytes {
			frame_bytes = len(compressed)
		}
		server_add_queued_bytes(srv, frame_bytes)
	}
	return queued, true
}

// remove_dirty unregisters c from the dirty-subscriber list by its stored place.
// A place left over from a drained batch is harmless: the entry must be c itself.
remove_dirty :: proc(srv: ^Server, c: ^Conn) {
	pos := c.dirty_pos
	if pos == NO_POS {
		return
	}
	c.dirty_pos = NO_POS
	i := int(pos)
	if i >= srv.pub_dirty_len || srv.pub_dirty[i] != c {
		return
	}
	last := srv.pub_dirty[srv.pub_dirty_len - 1]
	srv.pub_dirty[i] = last
	last.dirty_pos = pos
	srv.pub_dirty[srv.pub_dirty_len - 1] = nil
	srv.pub_dirty_len -= 1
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

// queued_publish_bytes returns the frame bytes queued for c since its last drain.
queued_publish_bytes :: proc(c: ^Conn) -> int {
	if c == nil || c.ext == nil {
		return 0
	}
	return int(c.ext.pub_queue_bytes)
}

// server_queued_bytes returns the frame bytes added since the last drain; an upper bound for any one connection.
server_queued_bytes :: proc(srv: ^Server) -> int {
	if srv == nil {
		return 0
	}
	return int(min(srv.queued_bytes, u64(max(int))))
}

// conn_drain_queued delivers the publications queued for c now, so that a direct message after them
// neither overtakes them nor fills the socket before them. The connection may be closed afterwards.
conn_drain_queued :: proc(c: ^Conn) {
	if c == nil || c.ext == nil || c.ext.pub_queue_len == 0 || c.server == nil || c.server.destroyed {
		return
	}
	remove_dirty(c.server, c)
	drain_conn(c.server, c)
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
	srv.queued_bytes = 0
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
	e.pub_queue_bytes = 0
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
