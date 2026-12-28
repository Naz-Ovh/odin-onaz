package ono

import "core:mem"
import "core:sync"
import wc "onaz:net/ws/codec"
import ws_server "onaz:net/ws/server"

// WS_QUEUE_MAX_BYTES bounds the queued jobs of one loop: each job counts WS_QUEUE_JOB_BYTES plus
// its copied payload, and a shared publication counts the whole frame on every loop that holds
// it, capped at this limit so the counted sum cannot overflow. A job is always accepted when the
// queue is empty, so one message over the limit still reaches the other loops; otherwise a job
// over the limit makes ws_post and ws_publish return false and does not wait in the queue.
WS_QUEUE_MAX_BYTES :: 4 * 1024 * 1024

// WS_QUEUE_JOB_BYTES is the fixed part that one queued job counts toward WS_QUEUE_MAX_BYTES.
@(private)
WS_QUEUE_JOB_BYTES :: 128

// ws_queue_frame_job_bytes is the counted bytes of one shared-frame job, saturated at max(int) so
// the fixed part plus a shared frame cannot overflow before ws_queue_job caps the count.
@(private)
ws_queue_frame_job_bytes :: #force_inline proc(frame_bytes: int) -> int {
	if frame_bytes > max(int) - WS_QUEUE_JOB_BYTES {
		return max(int)
	}
	return WS_QUEUE_JOB_BYTES + frame_bytes
}

// WS_COMP_SCRATCH_KEEP_BYTES is the largest shared compressor scratch that is kept between calls.
@(private)
WS_COMP_SCRATCH_KEEP_BYTES :: 64 * 1024

// WS_PUB_LOOP_SNAPSHOT is the stack room for the copy of the active loop list of one publish.
@(private)
WS_PUB_LOOP_SNAPSHOT :: 64

// ws_current_loop is the loop whose thread runs now, set during requests and ws callbacks. It
// lets ws_publish serve that loop's subscribers directly instead of posting work to it, and lets
// a loop queue work for itself without a wake syscall.
@(thread_local, private)
ws_current_loop: ^Ws_Loop

// Ws_Frame_Data is one immutable encoded frame shared by sends and publications. refs counts the
// handles and in-flight uses; the last release frees it.
@(private)
Ws_Frame_Data :: struct {
	refs:       int,
	allocator:  mem.Allocator,
	kind:       Ws_Kind,
	plain:      []u8,
	compressed: []u8,
}

// Ws_Publish is one publication in flight: the frame, its topic, the inline jobs of all loops
// and one reference count. Room publications carry the room and its sequence; the frame and jobs
// live in the same block as pub when the publication made the frame itself.
@(private)
Ws_Publish :: struct {
	refs:       int,
	allocator:  mem.Allocator,
	frame_data: ^Ws_Frame_Data,
	topic:      string,
	kind:       Ws_Kind,
	room:       ^Ws_Room_Info,
	seq:        u64,
	jobs:       []Ws_Job,
	owns_frame: bool, // The frame data and frames live in _block too.
	_block:     []u8,
}

@(private)
ws_frame_acquire :: proc(f: ^Ws_Frame_Data) {
	if f != nil {
		sync.atomic_add_explicit(&f.refs, 1, .Relaxed)
	}
}

// ws_frame_release drops one reference. It uses Acq_rel so the thread that frees the frame sees
// every read made by threads that released before it.
@(private)
ws_frame_release :: proc(f: ^Ws_Frame_Data) {
	if f == nil {
		return
	}
	left := sync.atomic_add_explicit(&f.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	allocator := f.allocator
	if len(f.plain) > 0 {
		delete(f.plain, allocator)
	}
	if len(f.compressed) > 0 {
		delete(f.compressed, allocator)
	}
	free(f, allocator)
}

// ws_encode_plain builds one unmasked server data frame with header and payload.
@(private)
ws_encode_plain :: proc(kind: Ws_Kind, data: []u8, allocator: mem.Allocator) -> ([]u8, bool) {
	hlen := wc.header_len_of(len(data), false)
	if len(data) > max(int) - hlen {
		return nil, false
	}
	frame, err := make([]u8, hlen + len(data), allocator)
	if err != nil {
		return nil, false
	}
	if !ws_encode_frame_into(frame, kind, data, false) {
		delete(frame, allocator)
		return nil, false
	}
	return frame, true
}

// ws_encode_frame_into writes one server frame header and payload into dst.
@(private)
ws_encode_frame_into :: proc(dst: []u8, kind: Ws_Kind, payload: []u8, compressed: bool) -> bool {
	opcode := wc.Opcode.Text if kind == .Text else wc.Opcode.Binary
	hlen := wc.header_len_of(len(payload), false)
	if len(dst) < hlen + len(payload) {
		return false
	}
	hn, herr := wc.encode_message_header(dst[:hlen], opcode, len(payload), true, compressed, {}, false)
	if herr != .None || hn != hlen {
		return false
	}
	if len(payload) > 0 {
		copy(dst[hlen:hlen + len(payload)], payload)
	}
	return true
}

// ws_frame_data_new encodes data once, plus the compressed form when shared deflate is wanted
// and at least one deflated connection exists.
@(private)
ws_frame_data_new :: proc(state: ^Ws_App, allocator: mem.Allocator, kind: Ws_Kind, data: []u8) -> (^Ws_Frame_Data, bool) {
	if kind == .Text && !wc.utf8_validate(data) {
		return nil, false
	}
	plain, plain_ok := ws_encode_plain(kind, data, allocator)
	if !plain_ok {
		return nil, false
	}
	f, ferr := new(Ws_Frame_Data, allocator)
	if ferr != nil || f == nil {
		delete(plain, allocator)
		return nil, false
	}
	f^ = Ws_Frame_Data{refs = 1, allocator = allocator, kind = kind, plain = plain}
	if state != nil && state.compress && len(data) > 0 && sync.atomic_load(&state.deflated_conns) > 0 {
		if comp, cok := ws_app_compressed_frame(state, kind, data, allocator); cok {
			f.compressed = comp
		}
	}
	return f, true
}

@(private)
ws_align_up :: #force_inline proc(n, alignment: int) -> int {
	return (n + alignment - 1) & ~(alignment - 1)
}

// ws_pub_loop_snapshot copies the active loops under the app lock. The callers work on the copy
// without holding the lock; control blocks stay alive until app_destroy.
@(private)
ws_pub_loop_snapshot :: proc(state: ^Ws_App, stack: []^Ws_Loop) -> (loops: []^Ws_Loop, owned: bool) {
	if state == nil {
		return nil, false
	}
	sync.mutex_lock(&state.mutex)
	n := len(state.active)
	if n == 0 {
		sync.mutex_unlock(&state.mutex)
		return nil, false
	}
	if n <= len(stack) {
		copy(stack[:n], state.active[:n])
		sync.mutex_unlock(&state.mutex)
		return stack[:n], false
	}
	grown, err := make([]^Ws_Loop, n, state.allocator)
	if err != nil {
		sync.mutex_unlock(&state.mutex)
		return nil, false
	}
	copy(grown, state.active[:n])
	sync.mutex_unlock(&state.mutex)
	return grown, true
}

// ws_pub_alloc_raw allocates one block with the publication, its embedded frame data, all inline
// loop jobs, the topic, the plain frame and the compressed frame. comp_payload is copied while
// the caller still holds the compressor lock.
@(private)
ws_pub_alloc_raw :: proc(
	state: ^Ws_App,
	topic: string,
	kind: Ws_Kind,
	data: []u8,
	plain_hn: int,
	comp_payload: []u8,
	comp_hn: int,
	loops: []^Ws_Loop,
	skip: rawptr,
	room: ^Ws_Room_Info,
) -> ^Ws_Publish {
	plain_len := plain_hn + len(data)
	comp_len := 0
	if len(comp_payload) > 0 {
		comp_len = comp_hn + len(comp_payload)
	}
	frame_off := ws_align_up(size_of(Ws_Publish), align_of(Ws_Frame_Data))
	cursor := frame_off + size_of(Ws_Frame_Data)
	jobs_off := ws_align_up(cursor, align_of(Ws_Job))
	cursor = jobs_off + len(loops) * size_of(Ws_Job)
	topic_off := cursor
	cursor += len(topic)
	plain_off := cursor
	cursor += plain_len
	comp_off := cursor
	cursor += comp_len
	block, aerr := mem.alloc_bytes(cursor, align_of(Ws_Publish), state.allocator)
	if aerr != nil || len(block) == 0 {
		return nil
	}
	base := uintptr(raw_data(block))
	pub := cast(^Ws_Publish)(base)
	frame_data := cast(^Ws_Frame_Data)(base + uintptr(frame_off))
	jobs := ([^]Ws_Job)(base + uintptr(jobs_off))[:len(loops)]
	topic_bytes := block[topic_off:topic_off + len(topic)]
	if len(topic) > 0 {
		copy(topic_bytes, transmute([]u8)topic)
	}
	plain_frame := block[plain_off:plain_off + plain_len]
	if !ws_encode_frame_into(plain_frame, kind, data, false) {
		mem.free_bytes(block, state.allocator)
		return nil
	}
	comp_frame: []u8
	if len(comp_payload) > 0 {
		comp_frame = block[comp_off:comp_off + comp_len]
		if !ws_encode_frame_into(comp_frame, kind, comp_payload, true) {
			mem.free_bytes(block, state.allocator)
			return nil
		}
	}
	frame_data^ = Ws_Frame_Data{
		refs       = 1,
		allocator  = state.allocator,
		kind       = kind,
		plain      = plain_frame,
		compressed = comp_frame,
	}
	pub^ = Ws_Publish{
		refs       = 1,
		allocator  = state.allocator,
		frame_data = frame_data,
		topic      = string(topic_bytes),
		kind       = kind,
		room       = room,
		jobs       = jobs,
		owns_frame = true,
		_block     = block,
	}
	frame_bytes := len(plain_frame) + len(comp_frame)
	for i in 0 ..< len(loops) {
		jobs[i] = Ws_Job{
			kind    = .Publish,
			inline  = true,
			loop    = loops[i],
			bytes   = ws_queue_frame_job_bytes(frame_bytes),
			pub     = rawptr(pub),
			skip    = skip,
		}
	}
	return pub
}

// ws_pub_prepare_raw validates, encodes and compresses data and puts the publication, the frame
// and the jobs of every active loop into one block. Room callers call it before locking the room.
@(private, require_results)
ws_pub_prepare_raw :: proc(
	state: ^Ws_App,
	topic: string,
	kind: Ws_Kind,
	data: []u8,
	validate: bool,
	skip: rawptr,
	room: ^Ws_Room_Info,
) -> ^Ws_Publish {
	if state == nil || !state.enabled {
		return nil
	}
	if kind == .Text && validate && !wc.utf8_validate(data) {
		return nil
	}
	plain_hn := wc.header_len_of(len(data), false)
	if len(data) > max(int) - plain_hn {
		return nil
	}
	stack_loops: [WS_PUB_LOOP_SNAPSHOT]^Ws_Loop
	loops, loops_owned := ws_pub_loop_snapshot(state, stack_loops[:])
	if len(loops) == 0 {
		if loops_owned {
			delete(loops, state.allocator)
		}
		return nil
	}
	pub: ^Ws_Publish
	if state.compress && len(data) > 0 && sync.atomic_load(&state.deflated_conns) > 0 {
		sync.mutex_lock(&state.codec_mu)
		defer sync.mutex_unlock(&state.codec_mu)
		defer ws_app_trim_comp_scratch_locked(state)
		if payload, cok := ws_app_compress_locked(state, data); cok && len(payload) > 0 {
			comp_hn := wc.header_len_of(len(payload), false)
			if len(payload) <= max(int) - comp_hn {
				pub = ws_pub_alloc_raw(state, topic, kind, data, plain_hn, payload, comp_hn, loops, skip, room)
			}
		}
		if pub == nil {
			pub = ws_pub_alloc_raw(state, topic, kind, data, plain_hn, nil, 0, loops, skip, room)
		}
	} else {
		pub = ws_pub_alloc_raw(state, topic, kind, data, plain_hn, nil, 0, loops, skip, room)
	}
	if loops_owned {
		delete(loops, state.allocator)
	}
	if pub != nil && room != nil {
		sync.atomic_add_explicit(&room.flights, 1, .Acq_Rel)
	}
	return pub
}

// ws_pub_alloc_frame allocates one block with the publication, the topic and the jobs of all
// active loops, and takes a reference to frame_data.
@(private, require_results)
ws_pub_alloc_frame :: proc(
	state: ^Ws_App,
	topic: string,
	frame_data: ^Ws_Frame_Data,
	loops: []^Ws_Loop,
) -> ^Ws_Publish {
	if state == nil || frame_data == nil || len(loops) == 0 {
		return nil
	}
	jobs_off := ws_align_up(size_of(Ws_Publish), align_of(Ws_Job))
	topic_off := jobs_off + len(loops) * size_of(Ws_Job)
	total := topic_off + len(topic)
	block, aerr := mem.alloc_bytes(total, align_of(Ws_Publish), state.allocator)
	if aerr != nil || len(block) == 0 {
		return nil
	}
	base := uintptr(raw_data(block))
	pub := cast(^Ws_Publish)(base)
	jobs := ([^]Ws_Job)(base + uintptr(jobs_off))[:len(loops)]
	topic_bytes := block[topic_off:topic_off + len(topic)]
	if len(topic) > 0 {
		copy(topic_bytes, transmute([]u8)topic)
	}
	ws_frame_acquire(frame_data)
	pub^ = Ws_Publish{
		refs       = 1,
		allocator  = state.allocator,
		frame_data = frame_data,
		topic      = string(topic_bytes),
		kind       = frame_data.kind,
		jobs       = jobs,
		owns_frame = false,
		_block     = block,
	}
	frame_bytes := len(frame_data.plain) + len(frame_data.compressed)
	for i in 0 ..< len(loops) {
		jobs[i] = Ws_Job{
			kind    = .Publish,
			inline  = true,
			loop    = loops[i],
			bytes   = ws_queue_frame_job_bytes(frame_bytes),
			pub     = rawptr(pub),
		}
	}
	return pub
}

@(private)
ws_pub_acquire :: proc(pub: ^Ws_Publish) {
	if pub != nil {
		sync.atomic_add_explicit(&pub.refs, 1, .Relaxed)
	}
}

// ws_pub_release drops one publication reference. Acq_rel orders the last release after every
// loop that finished with the frame. The release callback of the WebSocket server calls it.
@(private)
ws_pub_release :: proc(data: rawptr) {
	pub := cast(^Ws_Publish)data
	if pub == nil {
		return
	}
	left := sync.atomic_add_explicit(&pub.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	frame_data := pub.frame_data
	owns_frame := pub.owns_frame
	allocator := pub.allocator
	block := pub._block
	room := pub.room
	if !owns_frame {
		ws_frame_release(frame_data)
	}
	if room != nil {
		sync.atomic_add_explicit(&room.flights, -1, .Acq_Rel)
	}
	mem.free_bytes(block, allocator)
}

// ws_pub_room_skip tells whether a room subscriber already received the history entry of pub
// while it joined: its joined_seq covers the message, so the queued delivery is a duplicate.
@(private)
ws_pub_room_skip :: proc(data: rawptr, c: ^ws_server.Conn) -> bool {
	pub := cast(^Ws_Publish)data
	if pub == nil || pub.room == nil || pub.seq == 0 || c == nil || c.user_data == nil {
		return false
	}
	ws := cast(^Ws(u8))c.user_data
	member := cast(^Ws_Room_Member)ws._aux
	return member != nil && member.room == pub.room && member.joined_seq >= pub.seq
}

// ws_publish_here hands a publication to the server of the current loop.
@(private)
ws_publish_here :: proc(l: ^Ws_Loop, pub: ^Ws_Publish, skip: rawptr) -> bool {
	if l == nil || l.ws == nil || pub == nil || pub.frame_data == nil {
		return false
	}
	srv_skip := cast(^ws_server.Conn)skip
	extra: proc(data: rawptr, c: ^ws_server.Conn) -> bool
	extra_data := rawptr(nil)
	if pub.room != nil && pub.seq != 0 && pub.seq <= sync.atomic_load_explicit(&pub.room.last_join_seq, .Acquire) {
		extra = ws_pub_room_skip
		extra_data = rawptr(pub)
	}
	_, taken := ws_server.server_publish_shared(
		l.ws,
		pub.topic,
		pub.kind,
		pub.frame_data.plain,
		pub.frame_data.compressed,
		srv_skip,
		ws_pub_release,
		rawptr(pub),
		extra,
		extra_data,
	)
	return taken
}

// ws_pub_dispatch queues one prepared publication onto its inline jobs. It returns accepted
// whether at least one loop took it and refused whether any active loop refused its job (the
// queue was full or the loop stopped); a refused loop increments the app refusal counter.
@(private)
ws_pub_dispatch :: proc(state: ^Ws_App, pub: ^Ws_Publish) -> (accepted: bool, refused: bool) {
	if state == nil || pub == nil {
		return false, false
	}
	for i in 0 ..< len(pub.jobs) {
		job := &pub.jobs[i]
		l := job.loop
		if l == nil {
			continue
		}
		if l == ws_current_loop && pub.room == nil {
			if l.active {
				ws_pub_acquire(pub)
				if ws_publish_here(l, pub, job.skip) {
					accepted = true
				} else {
					ws_pub_release(rawptr(pub))
				}
			}
			continue
		}
		ws_pub_acquire(pub)
		if ws_loop_enqueue_publish_job(l, job) {
			accepted = true
		} else {
			ws_pub_release(rawptr(pub))
			refused = true
			sync.atomic_add(&state.publish_refusals, 1)
		}
	}
	return accepted, refused
}

// ws_pub_dispatch_finish releases the initial reference after dispatch and reports whether
// every active loop took the publication. A publish returns false when any active loop refused.
@(private)
ws_pub_dispatch_finish :: proc(state: ^Ws_App, pub: ^Ws_Publish) -> bool {
	accepted, refused := ws_pub_dispatch(state, pub)
	ws_pub_release(rawptr(pub))
	return accepted && !refused
}

// ws_publish_raw builds one publication and publishes it to all active loops. Returns false if
// there are no loops, the data is invalid, or any active loop refused the job.
@(private)
ws_publish_raw :: proc(state: ^Ws_App, topic: string, kind: Ws_Kind, data: []u8, skip: rawptr) -> bool {
	pub := ws_pub_prepare_raw(state, topic, kind, data, true, skip, nil)
	if pub == nil {
		return false
	}
	return ws_pub_dispatch_finish(state, pub)
}

// ws_publish sends text to every subscriber of topic on all loops; a loop with a full queue refuses and its subscribers miss it, counted only by ws_publish_refusals.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler; a connection sender is included, unlike ws_publish_from.
ws_publish :: proc(from: $P, topic: string, data: string) -> bool {
	return ws_publish_raw(ws_state(from), topic, .Text, transmute([]u8)data, nil)
}

// ws_publish_binary sends binary to every subscriber of topic on all loops; a loop with a full queue refuses and its subscribers miss it, counted only by ws_publish_refusals.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
ws_publish_binary :: proc(from: $P, topic: string, data: []u8) -> bool {
	return ws_publish_raw(ws_state(from), topic, .Binary, data, nil)
}

// ws_publish_from sends text to all subscribers of topic except the sender; a loop with a full queue refuses and its subscribers miss it, counted only by ws_publish_refusals.
ws_publish_from :: proc(ws: ^Ws($S), topic: string, data: string) -> bool {
	if ws == nil || ws._closed || ws._loop == nil || ws._conn == nil {
		return false
	}
	return ws_publish_raw(ws._loop.app, topic, .Text, transmute([]u8)data, rawptr(ws._conn))
}

// ws_publish_binary_from sends binary to all subscribers of topic except the sender; a loop with a full queue refuses and its subscribers miss it, counted only by ws_publish_refusals.
ws_publish_binary_from :: proc(ws: ^Ws($S), topic: string, data: []u8) -> bool {
	if ws == nil || ws._closed || ws._loop == nil || ws._conn == nil {
		return false
	}
	return ws_publish_raw(ws._loop.app, topic, .Binary, data, rawptr(ws._conn))
}
