package ono

import "core:mem"
import "core:sync"
import njson "onaz:encoding/njson"
import "onaz:net/loop"
import ws_server "onaz:net/ws/server"

// Ws_Topic_Reset is the wire form of the reset control message of a ruled topic.
@(private)
Ws_Topic_Reset :: struct {
	event: string,
	topic: string,
	seq:   u64,
}

// Ws_Topic_Missed is the wire form of the missed control message of a ruled topic.
@(private)
Ws_Topic_Missed :: struct {
	event: string,
	topic: string,
	count: u64,
	seq:   u64,
}

// Ws_Topic_Skip_Ctx carries one publication to the skip choice of the engine. It lives only during the publish call.
@(private)
Ws_Topic_Skip_Ctx :: struct {
	info:   ^Ws_Topic_Info,
	part:   ^Ws_Topic_Part,
	seq:    u64,
	seq_at: u64, // Messages given up to this one in this incarnation.
	key:    string,
	frame:  ^Ws_Frame_Data,
	token:  u32,
}

// Ws_Topic_Flush_Result is the outcome of flushing the slow state of one member.
@(private)
Ws_Topic_Flush_Result :: enum u8 {
	Flushed,
	Still_Full,
	Gone,
}

// ws_topic_frame_new encodes payload as one plain shared text frame without compression.
@(private)
ws_topic_frame_new :: proc(state: ^Ws_App, payload: []u8) -> (^Ws_Frame_Data, bool) {
	if state == nil {
		return nil, false
	}
	plain, ok := ws_encode_plain(.Text, payload, state.allocator)
	if !ok {
		return nil, false
	}
	frame, ferr := new(Ws_Frame_Data, state.allocator)
	if ferr != nil || frame == nil {
		delete(plain, state.allocator)
		return nil, false
	}
	frame^ = Ws_Frame_Data{refs = 1, allocator = state.allocator, kind = .Text, plain = plain}
	return frame, true
}

// ws_topic_pub_alloc makes one ruled publication with one inline job per loop.
@(private)
ws_topic_pub_alloc :: proc(state: ^Ws_App, info: ^Ws_Topic_Info, seq: u64, key: string, frame: ^Ws_Frame_Data, loops: []^Ws_Loop) -> ^Ws_Topic_Pub {
	if state == nil || info == nil || frame == nil || len(loops) == 0 {
		return nil
	}
	jobs_off := ws_align_up(size_of(Ws_Topic_Pub), align_of(Ws_Job))
	key_off := jobs_off + len(loops) * size_of(Ws_Job)
	total := key_off + len(key)
	block, aerr := mem.alloc_bytes(total, align_of(Ws_Topic_Pub), state.allocator)
	if aerr != nil || len(block) == 0 {
		return nil
	}
	base := uintptr(raw_data(block))
	pub := cast(^Ws_Topic_Pub)(base)
	jobs := ([^]Ws_Job)(base + uintptr(jobs_off))[:len(loops)]
	key_bytes := block[key_off:key_off + len(key)]
	if len(key) > 0 {
		copy(key_bytes, transmute([]u8)key)
	}
	ws_frame_acquire(frame)
	pub^ = Ws_Topic_Pub{
		refs      = 1,
		allocator = state.allocator,
		frame     = frame,
		info      = info,
		seq       = seq,
		key       = string(key_bytes),
		jobs      = jobs,
		_block    = block,
	}
	frame_bytes := len(frame.plain) + len(frame.compressed)
	for i in 0 ..< len(loops) {
		jobs[i] = Ws_Job{
			kind      = .Topic_Publish,
			inline    = true,
			loop      = loops[i],
			bytes     = ws_queue_frame_job_bytes(frame_bytes),
			pub       = rawptr(pub),
		}
	}
	sync.atomic_add_explicit(&info.flights, 1, .Acq_Rel)
	return pub
}

// ws_topic_pub_acquire takes one reference of a ruled publication.
@(private)
ws_topic_pub_acquire :: proc(pub: ^Ws_Topic_Pub) {
	if pub != nil {
		sync.atomic_add_explicit(&pub.refs, 1, .Relaxed)
	}
}

// ws_topic_pub_release drops one reference of a ruled publication.
@(private)
ws_topic_pub_release :: proc(data: rawptr) {
	pub := cast(^Ws_Topic_Pub)data
	if pub == nil {
		return
	}
	left := sync.atomic_add_explicit(&pub.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	frame := pub.frame
	info := pub.info
	allocator := pub.allocator
	block := pub._block
	ws_frame_release(frame)
	if info != nil {
		sync.atomic_add_explicit(&info.flights, -1, .Acq_Rel)
	}
	mem.free_bytes(block, allocator)
}

// ws_topic_pub_dispatch queues the jobs of one ruled publication and collects refused loops.
@(private)
ws_topic_pub_dispatch :: proc(state: ^Ws_App, pub: ^Ws_Topic_Pub, refused_loops: ^[dynamic]^Ws_Loop) -> (accepted: bool, refused: bool) {
	if state == nil || pub == nil {
		return false, false
	}
	for i in 0 ..< len(pub.jobs) {
		job := &pub.jobs[i]
		l := job.loop
		if l == nil {
			continue
		}
		ws_topic_pub_acquire(pub)
		if ws_loop_enqueue_publish_job(l, job) {
			accepted = true
		} else {
			ws_topic_pub_release(rawptr(pub))
			refused = true
			if refused_loops != nil {
				if _, aerr := append(refused_loops, l); aerr != nil {
					// The refusal still counts; recording for this loop is skipped on memory failure.
				}
			}
		}
	}
	return accepted, refused
}

// ws_topic_pending_release_all releases one moved pending list after a flush attempt.
@(private)
ws_topic_pending_release_all :: proc(info: ^Ws_Topic_Info, items: [dynamic]Ws_Topic_Pending) {
	for pending_item in items {
		if pending_item.frame != nil {
			ws_frame_release(pending_item.frame)
		}
		if len(pending_item.key) > 0 && info != nil {
			delete(pending_item.key, info.allocator)
		}
	}
	delete(items)
}

// ws_topic_restore_pending records the unsent tail of one flushed pending list back to its member.
@(private)
ws_topic_restore_pending :: proc(member: ^Ws_Topic_Member, items: []Ws_Topic_Pending, from: int) {
	for i in from ..< len(items) {
		ws_topic_pending_insert(member, items[i].key, items[i].frame, items[i].seq)
	}
}

// ws_topic_waiting_limit returns the waiting limit that marks a ruled member slow.
@(private)
ws_topic_waiting_limit :: #force_inline proc(c: ^ws_server.Conn) -> int {
	if c != nil && c.bp_limit > 0 {
		return c.bp_limit
	}
	return WS_TOPIC_WAITING_DEFAULT_BYTES
}

// ws_topic_try_send sends one shared frame to one connection, or tells that it waits or is gone.
@(private)
ws_topic_try_send :: proc(c: ^ws_server.Conn, frame: ^Ws_Frame_Data) -> Ws_Topic_Send_Result {
	if c == nil || frame == nil || len(frame.plain) < 2 {
		return .Closed
	}
	ws_server.conn_drain_queued(c)
	if c.cleaned || c.state != .Open {
		return .Closed
	}
	if ws_server.buffered_amount(c) > ws_topic_waiting_limit(c) {
		return .Full
	}
	result, err := ws_server.send_frame(c, frame.plain)
	if err != .None {
		return .Closed
	}
	switch result {
	case .Sent:
		return .Sent
	case .Dropped:
		return .Full
	case .Closed:
		return .Closed
	}
	return .Closed
}

// ws_topic_send_control sends one reset or missed control message. count is used only for missed.
@(private)
ws_topic_send_control :: proc(state: ^Ws_App, topic: string, seq: u64, reset: bool, count: u64, c: ^ws_server.Conn) -> Ws_Topic_Send_Result {
	if state == nil || c == nil {
		return .Closed
	}
	var_bytes: []u8
	marshaled := false
	if reset {
		b, e := njson.marshal(Ws_Topic_Reset{event = "reset", topic = topic, seq = seq}, njson.MARSHAL_DEFAULT, state.allocator)
		var_bytes = b
		marshaled = e == .None
	} else {
		b, e := njson.marshal(Ws_Topic_Missed{event = "missed", topic = topic, count = count, seq = seq}, njson.MARSHAL_DEFAULT, state.allocator)
		var_bytes = b
		marshaled = e == .None
	}
	if !marshaled {
		return .Full
	}
	defer delete(var_bytes, state.allocator)
	frame, ok := ws_topic_frame_new(state, var_bytes)
	if !ok {
		return .Full
	}
	defer ws_frame_release(frame)
	return ws_topic_try_send(c, frame)
}

// ws_topic_skip_set caches the skip choice of a member for the current publication token.
@(private)
ws_topic_skip_set :: #force_inline proc(member: ^Ws_Topic_Member, skip: bool) -> bool {
	if skip {
		member.slow_word |= WS_TOPIC_MEMBER_LAST_SKIP
	} else {
		member.slow_word &~= WS_TOPIC_MEMBER_LAST_SKIP
	}
	return skip
}

// ws_topic_skip_extra decides one engine subscriber for one ruled publication and records a skipped slow member once.
// The engine asks twice per publication; the token makes the second answer a cache read with no second record.
// A member is slow when it already waits, or when the bytes waiting plus every queued publish byte pass the limit:
// the engine queues frames of all topics together and drops a queued frame once the waiting bytes at its drain pass
// the same limit, so counting the whole connection queue here keeps every queued frame delivered and every skipped
// frame accounted exactly once.
@(private)
ws_topic_skip_extra :: proc(data: rawptr, c: ^ws_server.Conn) -> bool {
	ctx := cast(^Ws_Topic_Skip_Ctx)data
	if ctx == nil || ctx.part == nil || c == nil || c.user_data == nil {
		return true
	}
	ws_view := cast(^Ws(u8))c.user_data
	member := ws_topic_member_find_in_conn(ws_view._topic_head, ctx.part)
	if member == nil {
		return true
	}
	if member.token == ctx.token {
		return member.slow_word & WS_TOPIC_MEMBER_LAST_SKIP != 0
	}
	member.token = ctx.token
	if ctx.seq_at <= u64(ctx.part.newest_join_at) && ctx.seq_at <= u64(member.joined_at) {
		return ws_topic_skip_set(member, true)
	}
	if c.state != .Open {
		return ws_topic_skip_set(member, true)
	}
	if member.slow_word & WS_TOPIC_MEMBER_CLOSE != 0 {
		return ws_topic_skip_set(member, true)
	}
	rule := ctx.info.pattern.rule.slow
	if ws_topic_member_has_slow_state(member) {
		if rule == .Close {
			ws_topic_member_close_mark(member)
		} else {
			ws_topic_pending_insert(member, ctx.key, ctx.frame, ctx.seq)
		}
		return ws_topic_skip_set(member, true)
	}
	limit := ws_topic_waiting_limit(c)
	buffered := ws_server.buffered_amount(c)
	queued := ws_server.queued_publish_bytes(c)
	if buffered + queued > limit {
		if rule == .Close {
			ws_topic_member_close_mark(member)
		} else {
			ws_topic_member_mark_slow(member)
			ws_topic_pending_insert(member, ctx.key, ctx.frame, ctx.seq)
		}
		return ws_topic_skip_set(member, true)
	}
	return ws_topic_skip_set(member, false)
}

// ws_topic_pub_run delivers one ruled publication on one loop through the shared engine path.
@(private)
ws_topic_pub_run :: proc(l: ^Ws_Loop, pub: ^Ws_Topic_Pub) {
	if l == nil || l.ws == nil || pub == nil || pub.info == nil || pub.frame == nil {
		return
	}
	info := pub.info
	apply_refused := false
	sync.mutex_lock(&info.mutex)
	part := ws_topic_part_find_locked(info, l)
	token: u32
	if part != nil {
		part.token += 1
		if part.token == 0 {
			part.token = 1
		}
		token = part.token
		for refused in part.refused {
			if refused.seq < pub.seq {
				apply_refused = true
				break
			}
			if info.pattern.rule.slow != .Newest {
				break
			}
		}
	}
	sync.mutex_unlock(&info.mutex)
	seq_at: u64
	if pub.seq >= info.base_seq {
		seq_at = pub.seq - info.base_seq + 1
	}
	min_limit := WS_TOPIC_WAITING_DEFAULT_BYTES
	if part != nil {
		min_limit = part.min_limit
		if min_limit <= 0 {
			min_limit = WS_TOPIC_WAITING_DEFAULT_BYTES
		}
		if ws_server.server_queued_bytes(l.ws) >= min_limit {
			ws_server.server_drain_pending(l.ws)
		}
		if apply_refused {
			ws_topic_apply_refused(part, pub.seq)
		}
	}
	frame_len := len(pub.frame.plain)
	fast := part != nil && seq_at > u64(part.newest_join_at) && part.slow_n == 0 && !part.slow_unmarked &&
		loop.waiting_sockets(l.lp) == 0 &&
		ws_server.subscriber_count(l.ws, info.name) == part.members_n &&
		u64(ws_server.server_queued_bytes(l.ws)) + u64(frame_len) <= u64(min_limit)
	ctx := Ws_Topic_Skip_Ctx{
		info   = info,
		part   = part,
		seq    = pub.seq,
		seq_at = seq_at,
		key    = pub.key,
		frame  = pub.frame,
		token  = token,
	}
	ws_topic_pub_acquire(pub)
	taken := false
	if fast {
		_, taken = ws_server.server_publish_shared(
			l.ws,
			info.name,
			.Text,
			pub.frame.plain,
			nil,
			nil,
			ws_topic_pub_release,
			rawptr(pub),
		)
	} else {
		_, taken = ws_server.server_publish_shared(
			l.ws,
			info.name,
			.Text,
			pub.frame.plain,
			nil,
			nil,
			ws_topic_pub_release,
			rawptr(pub),
			ws_topic_skip_extra,
			rawptr(&ctx),
		)
	}
	if !taken {
		ws_topic_pub_release(rawptr(pub))
	}
}


