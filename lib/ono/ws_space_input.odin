package ono

import "core:mem"
import "core:sync"
import "onaz:net/loop"

// ws_space_test_jobs counts the batch jobs queued by the outbox flush, in test builds only.
@(private)
ws_space_test_jobs: i32

// ws_space_test_job_add counts one queued batch job for the core tests.
@(private)
ws_space_test_job_add :: proc() {
	sync.atomic_add(&ws_space_test_jobs, 1)
}

// ws_spaces_turn starts a new turn: failed handovers may be tried again from here.
@(private)
ws_spaces_turn :: proc(l: ^Ws_Loop) {
	spaces := ws_space_loop_load(l)
	if spaces == nil {
		return
	}
	for box in spaces.outboxes {
		box.blocked = false
	}
	spaces.leaves_blocked = false
}

// ws_spaces_flush_needed tells whether records or fallback leaves wait on this loop.
@(private)
ws_spaces_flush_needed :: #force_inline proc(l: ^Ws_Loop) -> bool {
	spaces := ws_space_loop_load(l)
	if spaces == nil {
		return false
	}
	if spaces.leaves_head != nil && !spaces.leaves_blocked {
		return true
	}
	for box in spaces.outboxes {
		if len(box.buf) > 0 && !box.blocked {
			return true
		}
	}
	return false
}

// ws_space_rec_words is the padded on-buffer size of one record, counted in words.
@(private)
ws_space_rec_words :: #force_inline proc(inline_len: int) -> int {
	return ws_align_up(size_of(Ws_Space_Record) + inline_len, align_of(Ws_Space_Record)) / size_of(u64)
}

// ws_space_frame_bytes counts the bytes one frame job carries.
@(private)
ws_space_frame_bytes :: #force_inline proc(frame: ^Ws_Frame_Data) -> int {
	if frame == nil {
		return 0
	}
	return len(frame.plain) + len(frame.compressed)
}

// ws_space_outbox_for returns the kept outbox of this loop for target, making it on first use.
@(private, require_results)
ws_space_outbox_for :: proc(l: ^Ws_Loop, target: ^Ws_Loop) -> ^Ws_Space_Outbox {
	spaces := ws_space_loop_ensure(l)
	if spaces == nil {
		return nil
	}
	for box in spaces.outboxes {
		if box.target == target {
			return box
		}
	}
	fresh, ferr := new(Ws_Space_Outbox, l.allocator)
	if ferr != nil || fresh == nil {
		return nil
	}
	fresh^ = Ws_Space_Outbox{
		target = target,
		buf    = make([dynamic]u64, 0, 0, l.allocator),
	}
	if _, aerr := append(&spaces.outboxes, fresh); aerr != nil {
		free(fresh, l.allocator)
		return nil
	}
	return fresh
}

// ws_space_append_record writes one record into the outbox of the current loop for target.
// It takes the record references on success. Leaves and closes pass the byte limit with force.
@(private, require_results)
ws_space_append_record :: proc(target: ^Ws_Loop, rec: Ws_Space_Record, inline: []u8, force: bool) -> bool {
	l := ws_current_loop
	if l == nil || target == nil {
		return false
	}
	box := ws_space_outbox_for(l, target)
	if box == nil {
		return false
	}
	counted := 128 + len(inline) + ws_space_frame_bytes(rec.frame)
	if target != l && !box.blocked && box.bytes >= WS_SPACE_OUTBOX_FLUSH_BYTES {
		_ = ws_space_outbox_handover(box)
	}
	if !force && box.bytes + counted > WS_SPACE_OUTBOX_MAX_BYTES {
		return false
	}
	words := ws_space_rec_words(len(inline))
	start := len(box.buf)
	if start + words > cap(box.buf) {
		// Start as large as the last batch, then double: one allocation for a steady turn.
		if rerr := reserve(&box.buf, max(start + words, 2 * cap(box.buf), box.last_words)); rerr != nil {
			return false
		}
	}
	if rerr := resize(&box.buf, start + words); rerr != nil {
		return false
	}
	dest := cast(^Ws_Space_Record)(uintptr(raw_data(box.buf)) + uintptr(start * size_of(u64)))
	dest^ = rec
	dest.pend_next = 0
	dest.len = u32(len(inline))
	if len(inline) > 0 {
		raw := cast([^]u8)raw_data(box.buf)
		copy(raw[start * size_of(u64) + size_of(Ws_Space_Record):start * size_of(u64) + size_of(Ws_Space_Record) + len(inline)], inline)
	}
	ws_space_acquire(rec.space)
	if rec.member != nil {
		ws_space_member_acquire(rec.member)
	}
	if rec.part != nil {
		ws_space_part_acquire(rec.part)
	}
	ws_frame_acquire(rec.frame)
	box.bytes += counted
	return true
}

// ws_space_rec_at returns the record header at off (in words) and its padded size in words.
@(private)
ws_space_rec_at :: #force_inline proc(buf: [dynamic]u64, off: int) -> (^Ws_Space_Record, int) {
	rec := cast(^Ws_Space_Record)(uintptr(raw_data(buf)) + uintptr(off * size_of(u64)))
	return rec, ws_space_rec_words(int(rec.len))
}

// ws_space_record_drop_refs drops the references one record took.
@(private)
ws_space_record_drop_refs :: proc(rec: ^Ws_Space_Record) {
	if rec.member != nil {
		ws_space_member_release(rec.member)
	}
	if rec.part != nil {
		ws_space_part_release(rec.part)
	}
	ws_frame_release(rec.frame)
	ws_space_release(rec.space)
}

// ws_space_outbox_handover queues the buffer of box as one inline batch job for its target loop.
@(private)
ws_space_outbox_handover :: proc(box: ^Ws_Space_Outbox) -> bool {
	if len(box.buf) == 0 {
		return true
	}
	l := ws_current_loop
	words := min(len(box.buf), WS_SPACE_SPARE_MAX_BYTES / size_of(u64))
	batch, berr := new(Ws_Space_Batch, l.allocator)
	if berr != nil || batch == nil {
		box.blocked = true
		return false
	}
	batch^ = Ws_Space_Batch{
		allocator = l.allocator,
		source    = l,
		buf       = box.buf,
	}
	box.buf = make([dynamic]u64, 0, 0, l.allocator)
	job := &batch.job
	job^ = Ws_Job{kind = .Space_Batch, inline = true, pub = rawptr(batch), bytes = ws_queue_frame_job_bytes(box.bytes)}
	if ws_loop_enqueue_publish_job(box.target, job) {
		when ODIN_TEST {
			ws_space_test_job_add()
		}
		box.last_words = words
		box.bytes = 0
		box.blocked = false
		return true
	}
	box.buf = batch.buf
	free(batch, l.allocator)
	box.blocked = true
	return false
}

// ws_space_buffer_keep gives a finished batch buffer to the kept outbox for peer when it has no larger one.
@(private)
ws_space_buffer_keep :: proc(l: ^Ws_Loop, peer: ^Ws_Loop, buf: [dynamic]u64) {
	if cap(buf) * size_of(u64) > WS_SPACE_SPARE_MAX_BYTES {
		delete(buf)
		return
	}
	box := ws_space_outbox_for(l, peer)
	if box == nil || len(box.buf) > 0 || cap(box.buf) >= cap(buf) {
		delete(buf)
		return
	}
	delete(box.buf)
	fresh := buf
	clear(&fresh)
	box.buf = fresh
}

// ws_space_record_run runs one record on its target loop; the caller drops its references after.
@(private)
ws_space_record_run :: proc(rec: ^Ws_Space_Record, inline: []u8) {
	sp := rec.space
	switch rec.kind {
	case .Msg:
		alloc := ws_space_scratch_alloc(sp)
		if alloc.procedure == nil {
			_ = ws_space_close_member(sp, rec.member, 1011, "out of memory")
			return
		}
		sp.busy += 1
		ws_space_process_msg(sp, rec.member, rec.msg_kind, inline, alloc)
		sp.busy -= 1
		ws_space_drain(sp)
	case .Join:
		ws_space_run_join(sp, rec.member)
	case .Leave:
		ws_space_request_leave(sp, rec.member)
	case .Send_All:
		// Sent with its chain by ws_space_pend_flush.
	case .Send_One:
		ws_space_deliver_one(rec.member, rec.frame, rec.before, rec.skippable)
	case .Close_Member:
		ws_space_end_conn(rec.member, rec.code, string(inline))
	case .Close_Part:
		ws_space_end_part(rec.part, rec.code, string(inline), rec.before)
	}
}

// ws_space_pend_flush sends the waiting Send_All records of one part, then drops their references.
@(private)
ws_space_pend_flush :: proc(part: ^Ws_Space_Part, buf: [dynamic]u64) {
	if part == nil || part.pend_head == 0 {
		return
	}
	head := part.pend_head
	part.pend_head, part.pend_tail = 0, 0
	ws_space_deliver_group(part, buf, head)
	for off := head; off != 0; {
		rec, _ := ws_space_rec_at(buf, int(off - 1))
		off = rec.pend_next
		ws_space_record_drop_refs(rec)
	}
}

// ws_space_records_run runs every record of a word buffer. All Send_All records of one part wait in
// a chain, so each member gets its frames of this batch in one write, also with records of other
// spaces in between. A send to one member or a close first sends the chain of that part. The other
// records run callbacks, and those only append to an outbox: they need no order with a chain.
@(private)
ws_space_records_run :: proc(buf: [dynamic]u64) {
	bytes := (cast([^]u8)raw_data(buf))[:len(buf) * size_of(u64)]
	waiting: ^Ws_Space_Part // Parts with a chain in this batch, each with one reference.
	for off := 0; off < len(buf); {
		rec, words := ws_space_rec_at(buf, off)
		here := i32(off + 1) // Fits: an outbox holds about WS_SPACE_OUTBOX_MAX_BYTES.
		data := off * size_of(u64) + size_of(Ws_Space_Record)
		off += words
		switch rec.kind {
		case .Send_All:
			part := rec.part
			if part.pend_tail != 0 {
				tail, _ := ws_space_rec_at(buf, int(part.pend_tail - 1))
				tail.pend_next = here
			} else {
				part.pend_head = here
			}
			part.pend_tail = here
			if !part.pend_linked {
				part.pend_linked = true
				ws_space_part_acquire(part)
				part.pend_link = waiting
				waiting = part
			}
			continue
		case .Send_One, .Close_Member:
			ws_space_pend_flush(rec.member.part, buf)
		case .Close_Part:
			ws_space_pend_flush(rec.part, buf)
		case .Msg, .Join, .Leave:
		}
		ws_space_record_run(rec, bytes[data:data + int(rec.len)])
		ws_space_record_drop_refs(rec)
	}
	for waiting != nil {
		part := waiting
		waiting = part.pend_link
		part.pend_link, part.pend_linked = nil, false
		ws_space_pend_flush(part, buf)
		ws_space_part_release(part)
	}
}

// ws_space_batch_run runs one handed-over batch on the target loop and keeps its buffer.
@(private)
ws_space_batch_run :: proc(l: ^Ws_Loop, batch: ^Ws_Space_Batch) {
	ws_space_records_run(batch.buf)
	ws_space_buffer_keep(l, batch.source, batch.buf)
	free(batch, batch.allocator)
}

// ws_space_outbox_run runs the records this loop collected for itself and keeps the buffer. New
// records of the callbacks go to a fresh buffer and wait for the next round of the post hook.
@(private)
ws_space_outbox_run :: proc(l: ^Ws_Loop, box: ^Ws_Space_Outbox) {
	if len(box.buf) == 0 {
		return
	}
	running := box.buf
	box.buf = make([dynamic]u64, 0, 0, l.allocator)
	box.bytes = 0
	box.last_words = min(len(running), WS_SPACE_SPARE_MAX_BYTES / size_of(u64))
	ws_space_records_run(running)
	if len(box.buf) > 0 {
		delete(running)
		return
	}
	delete(box.buf)
	clear(&running)
	box.buf = running
}

// ws_space_batch_release drops one handed-over batch at loop stop.
@(private)
ws_space_batch_release :: proc(data: rawptr) {
	batch := cast(^Ws_Space_Batch)data
	for off := 0; off < len(batch.buf); {
		rec, words := ws_space_rec_at(batch.buf, off)
		ws_space_record_drop_refs(rec)
		off += words
	}
	delete(batch.buf)
	free(batch, batch.allocator)
}

// ws_space_outbox_drop drops the records of an outbox at loop reset and frees the kept box.
@(private)
ws_space_outbox_drop :: proc(box: ^Ws_Space_Outbox, alloc: mem.Allocator) {
	for off := 0; off < len(box.buf); {
		rec, words := ws_space_rec_at(box.buf, off)
		ws_space_record_drop_refs(rec)
		off += words
	}
	delete(box.buf)
	free(box, alloc)
}

// ws_space_retry_fire wakes a loop with blocked handovers and tries the flush again.
@(private)
ws_space_retry_fire :: proc(_lp: ^loop.Loop, t: ^loop.Timer) {
	l := cast(^Ws_Loop)t.data
	ws_spaces_turn(l)
	ws_spaces_flush_loop(l)
}

// ws_spaces_flush_loop runs the fallback leaves and the outbox of this loop itself, then hands
// every other outbox over.
@(private)
ws_spaces_flush_loop :: proc(l: ^Ws_Loop) {
	spaces := ws_space_loop_load(l)
	if spaces == nil {
		return
	}
	for spaces.leaves_head != nil {
		m := spaces.leaves_head
		rec := Ws_Space_Record{kind = .Leave, space = m.space, member = m}
		if !ws_space_append_record(m.space.owner, rec, nil, true) {
			spaces.leaves_blocked = true
			break
		}
		spaces.leaves_head = m.leave_next
		if spaces.leaves_head == nil {
			spaces.leaves_tail = nil
		}
		m.leave_next = nil
		ws_space_member_release(m)
	}
	blocked_any := spaces.leaves_blocked
	// By index: a callback of the own outbox can add a new outbox and so move this array.
	for i := 0; i < len(spaces.outboxes); i += 1 {
		box := spaces.outboxes[i]
		if len(box.buf) == 0 {
			continue
		}
		if box.target == l {
			ws_space_outbox_run(l, box)
			continue
		}
		if box.blocked {
			blocked_any = true
			continue
		}
		if !ws_space_outbox_handover(box) {
			blocked_any = true
		}
	}
	if blocked_any {
		// A loop without events has no next turn: one 5 ms timer wakes it to retry.
		spaces.retry_timer.run = ws_space_retry_fire
		spaces.retry_timer.data = rawptr(l)
		_ = loop.timer_start(l.lp, &spaces.retry_timer, 5)
	}
}
