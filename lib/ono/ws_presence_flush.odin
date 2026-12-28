package ono

import "core:mem"
import "core:slice"
import "core:sync"
import "core:time"

// ws_presence_flight_acquire takes one reference of a presence flight.
@(private)
ws_presence_flight_acquire :: proc(flight: ^Ws_Presence_Flight) {
	if flight != nil {
		sync.atomic_add_explicit(&flight.refs, 1, .Relaxed)
	}
}

// ws_presence_flight_release drops one flight reference. Acq_Rel orders the last release after
// every loop that finished with the flight, as with the other publications.
@(private)
ws_presence_flight_release :: proc(data: rawptr) {
	flight := cast(^Ws_Presence_Flight)data
	if flight == nil {
		return
	}
	left := sync.atomic_add_explicit(&flight.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	change_frame := flight.change_frame
	list_frame := flight.list_frame
	count_frame := flight.count_frame
	info := flight.info
	pres := flight.pres
	allocator := flight.allocator
	block := flight._block
	ws_frame_release(change_frame)
	ws_frame_release(list_frame)
	ws_frame_release(count_frame)
	ws_presence_pres_release(pres)
	if info != nil {
		sync.atomic_add_explicit(&info.flights, -1, .Acq_Rel)
	}
	mem.free_bytes(block, allocator)
}

// ws_presence_flight_alloc makes one flush flight with one inline job per part in parts.
@(private, require_results)
ws_presence_flight_alloc :: proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info, seq: u64, mode: Ws_Presence_Mode, change_frame: ^Ws_Frame_Data, list_frame: ^Ws_Frame_Data, count_frame: ^Ws_Frame_Data, count: int, parts: []^Ws_Topic_Part) -> ^Ws_Presence_Flight {
	if info == nil || pres == nil || info.state == nil || len(parts) == 0 {
		return nil
	}
	state := info.state
	jobs_off := ws_align_up(size_of(Ws_Presence_Flight), align_of(Ws_Job))
	parts_off := jobs_off + len(parts) * size_of(Ws_Job)
	total := parts_off + len(parts) * size_of(^Ws_Topic_Part)
	block, aerr := mem.alloc_bytes(total, align_of(Ws_Presence_Flight), state.allocator)
	if aerr != nil || len(block) == 0 {
		return nil
	}
	base := uintptr(raw_data(block))
	flight := cast(^Ws_Presence_Flight)(base)
	jobs := ([^]Ws_Job)(base + uintptr(jobs_off))[:len(parts)]
	part_ptrs := ([^]^Ws_Topic_Part)(base + uintptr(parts_off))[:len(parts)]
	for i in 0 ..< len(parts) {
		part_ptrs[i] = parts[i]
	}
	ws_frame_acquire(change_frame)
	ws_frame_acquire(list_frame)
	ws_frame_acquire(count_frame)
	ws_presence_pres_acquire(pres)
	flight^ = Ws_Presence_Flight{
		refs = 1, allocator = state.allocator, info = info, pres = pres, seq = seq, mode = mode,
		change_frame = change_frame, list_frame = list_frame, count_frame = count_frame, count = count,
		jobs = jobs, parts = part_ptrs, _block = block,
	}
	job_bytes := ws_queue_frame_job_bytes(ws_presence_frame_bytes(change_frame, list_frame, count_frame))
	for i in 0 ..< len(parts) {
		jobs[i] = Ws_Job{
			kind = .Presence_Publish, inline = true, loop = parts[i].loop,
			bytes = job_bytes, pub = rawptr(flight),
		}
	}
	sync.atomic_add_explicit(&info.flights, 1, .Acq_Rel)
	return flight
}

// ws_presence_snapshot_done releases the record references of the snapshot scratch and clears it.
@(private)
ws_presence_snapshot_done :: proc(pres: ^Ws_Presence_Info) {
	if pres == nil {
		return
	}
	for rec in pres.snap_recs {
		ws_presence_record_release(rec)
	}
	for entry in pres.snap_entries {
		ws_presence_entry_release(entry)
	}
	for entry in pres.snap_changed {
		ws_presence_entry_release(entry)
	}
	clear(&pres.snap_recs)
	clear(&pres.snap_entries)
	clear(&pres.snap_changed)
	clear(&pres.snap_parts)
	clear(&pres.diff_joined)
	clear(&pres.diff_changed)
	clear(&pres.diff_left)
}

// ws_presence_set_sent_locked tells one entry the record it has now. The caller holds the mutex.
@(private)
ws_presence_set_sent_locked :: proc(entry: ^Ws_Presence_Entry) {
	rec := entry.record
	if rec == nil || entry.sent_rec == rec {
		return
	}
	ws_presence_record_acquire(rec)
	old := entry.sent_rec
	entry.sent_rec = rec
	ws_presence_record_release(old)
}

// ws_presence_snapshot_records collects the records and diffs of one snapshot. The caller holds
// the topic mutex; changed and left were already swapped into the snapshot lists.
@(private)
ws_presence_snapshot_records :: proc(pres: ^Ws_Presence_Info, mode: Ws_Presence_Mode, list_needed: bool) -> bool {
	good := true
	if mode == .Count {
		return true
	}
	for entry in pres.snap_changed {
		if entry == nil {
			continue
		}
		rec := entry.record
		if rec == nil || rec == entry.sent_rec {
			continue
		}
		if mode == .Change {
			if !list_needed {
				ws_presence_record_acquire(rec)
				if _, aerr := append(&pres.snap_recs, rec); aerr != nil {
					ws_presence_record_release(rec)
					good = false
					break
				}
			}
			target := &pres.diff_joined
			if entry.sent_rec != nil {
				target = &pres.diff_changed
			}
			if _, aerr := append(target, rec); aerr != nil {
				good = false
				break
			}
		}
		ws_presence_set_sent_locked(entry)
	}
	if good && list_needed {
		for entry in pres.entries {
			ws_presence_entry_acquire(entry)
			if _, aerr := append(&pres.snap_entries, entry); aerr != nil {
				ws_presence_entry_release(entry)
				good = false
				break
			}
			ws_presence_record_acquire(entry.record)
			if _, aerr := append(&pres.snap_recs, entry.record); aerr != nil {
				ws_presence_record_release(entry.record)
				good = false
				break
			}
			ws_presence_set_sent_locked(entry)
		}
	}
	if good && mode == .Change {
		slice.sort(pres.diff_left[:])
	}
	return good
}

// ws_presence_snapshot takes the state of one claimed flush under the topic mutex. It swaps the
// changed and left lists into the snapshot and advances the sent records right there, so changes
// during the encoding simply land in the new lists.
@(private)
ws_presence_snapshot :: proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info) -> (mode: Ws_Presence_Mode, list_needed: bool, send_count: bool, count: int, seq: u64, ok: bool, gone: bool) {
	rule := info.pattern.rule
	sync.mutex_lock(&info.mutex)
	defer sync.mutex_unlock(&info.mutex)
	if ws_presence_load(info) != pres || len(pres.entries) == 0 {
		pres.flushing = false
		pres.pending = false
		return .Change, false, false, 0, 0, false, true
	}
	ws_presence_snapshot_done(pres)
	taken_changed := pres.changed
	pres.changed = pres.snap_changed
	clear(&pres.changed)
	pres.snap_changed = taken_changed
	for entry in pres.snap_changed {
		if entry != nil {
			entry.changed_at = 0
		}
	}
	taken_left := pres.left
	pres.left = pres.diff_left
	clear(&pres.left)
	pres.diff_left = taken_left
	good := true
	for part in info.parts {
		if part.pres_n <= 0 {
			continue
		}
		if _, aerr := append(&pres.snap_parts, part); aerr != nil {
			good = false
			break
		}
	}
	count = len(pres.entries)
	over_now := rule.presence_max > 0 && count > rule.presence_max
	// Relaxed: loop threads adjust the count before they take this lock to arm or snapshot, and
	// the lock orders those adjustments before this read; a stale sum only picks list or change.
	need := sync.atomic_load_explicit(&pres.need_list, .Relaxed) > 0
	if over_now {
		mode = .Count
		send_count = pres.count_dirty
		if send_count {
			pres.count_dirty = false
		}
	} else if pres.resync || pres.over {
		mode = .List_All
		list_needed = true
		pres.resync = false
	} else {
		mode = .Change
		list_needed = need
	}
	pres.over = over_now
	if good {
		good = ws_presence_snapshot_records(pres, mode, list_needed)
	}
	if !good {
		return mode, list_needed, send_count, count, 0, false, false
	}
	pres.seq += 1
	seq = pres.seq
	pres.last_flush = time.tick_now()
	pres.last_valid = true
	return mode, list_needed, send_count, count, seq, true, false
}

// ws_presence_encode_frames encodes the frames of one flush outside the topic mutex.
@(private)
ws_presence_encode_frames :: proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info, mode: Ws_Presence_Mode, list_needed: bool, send_count: bool, count: int) -> (change_frame: ^Ws_Frame_Data, list_frame: ^Ws_Frame_Data, count_frame: ^Ws_Frame_Data, failed: bool, none: bool) {
	if mode == .Count {
		if !send_count {
			return nil, nil, nil, false, true
		}
		frame, fok := ws_presence_encode_count(info, count)
		return nil, nil, frame, !fok, false
	}
	if mode == .List_All {
		frame, fok := ws_presence_encode_list(info, pres.snap_recs[:])
		return nil, frame, nil, !fok, false
	}
	diff_empty := len(pres.diff_joined) == 0 && len(pres.diff_changed) == 0 && len(pres.diff_left) == 0
	if diff_empty && !list_needed {
		return nil, nil, nil, false, true
	}
	if list_needed {
		frame, fok := ws_presence_encode_list(info, pres.snap_recs[:])
		list_frame = frame
		failed = !fok
	}
	if !diff_empty {
		frame, fok := ws_presence_encode_change(info, pres.diff_joined[:], pres.diff_changed[:], pres.diff_left[:])
		change_frame = frame
		failed = failed || !fok
	}
	return change_frame, list_frame, nil, failed, false
}

// ws_presence_dispatch queues the jobs of one flush and asks for a resync when a loop refuses.
@(private)
ws_presence_dispatch :: proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info, flight: ^Ws_Presence_Flight) -> bool {
	refused_any := false
	for i in 0 ..< len(flight.jobs) {
		job := &flight.jobs[i]
		ws_presence_flight_acquire(flight)
		if ws_loop_enqueue_publish_job(job.loop, job) {
			continue
		}
		ws_presence_flight_release(job.pub)
		refused_any = true
		sync.mutex_lock(&info.mutex)
		if ws_presence_load(info) == pres {
			pres.resync = true
		}
		sync.mutex_unlock(&info.mutex)
	}
	return refused_any
}

// ws_presence_flush_finish ends one claimed flush. It tells whether to run the next flush at
// once, and arms the timer for it otherwise.
@(private)
ws_presence_flush_finish :: proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info, loop_ptr: ^Ws_Loop) -> bool {
	rule := info.pattern.rule
	sync.mutex_lock(&info.mutex)
	pres.flushing = false
	need := pres.pending || pres.resync
	pres.pending = false
	if !need {
		sync.mutex_unlock(&info.mutex)
		return false
	}
	period := time.Duration(rule.presence_ms) * time.Millisecond
	over := !pres.last_valid || time.tick_since(pres.last_flush) >= period
	if over {
		again := ws_presence_load(info) == pres && len(pres.entries) > 0 && ws_presence_claim_locked(pres)
		sync.mutex_unlock(&info.mutex)
		return again
	}
	sync.mutex_unlock(&info.mutex)
	ws_presence_arm_timer(info, pres, loop_ptr)
	return false
}

// ws_presence_flush_body runs one claimed flush, looping while more is owed and the period is
// over. The caller claimed flushing and holds one presence reference.
@(private)
ws_presence_flush_body :: proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info, loop_ptr: ^Ws_Loop) {
	for {
		mode, list_needed, send_count, count, seq, ok, gone := ws_presence_snapshot(info, pres)
		if gone {
			ws_presence_snapshot_done(pres)
			return
		}
		if !ok {
			ws_presence_snapshot_done(pres)
			sync.mutex_lock(&info.mutex)
			pres.resync = true
			pres.last_flush = time.tick_now()
			pres.last_valid = true
			sync.mutex_unlock(&info.mutex)
			if !ws_presence_flush_finish(info, pres, loop_ptr) {
				return
			}
			continue
		}
		change_frame, list_frame, count_frame, failed, none := ws_presence_encode_frames(info, pres, mode, list_needed, send_count, count)
		if failed {
			ws_frame_release(change_frame)
			ws_frame_release(list_frame)
			ws_frame_release(count_frame)
			ws_presence_snapshot_done(pres)
			sync.mutex_lock(&info.mutex)
			pres.resync = true
			sync.mutex_unlock(&info.mutex)
			if !ws_presence_flush_finish(info, pres, loop_ptr) {
				return
			}
			continue
		}
		if none {
			ws_presence_snapshot_done(pres)
			if !ws_presence_flush_finish(info, pres, loop_ptr) {
				return
			}
			continue
		}
		flight := ws_presence_flight_alloc(info, pres, seq, mode, change_frame, list_frame, count_frame, count, pres.snap_parts[:])
		if flight == nil {
			ws_frame_release(change_frame)
			ws_frame_release(list_frame)
			ws_frame_release(count_frame)
			ws_presence_snapshot_done(pres)
			sync.mutex_lock(&info.mutex)
			pres.resync = true
			sync.mutex_unlock(&info.mutex)
			if !ws_presence_flush_finish(info, pres, loop_ptr) {
				return
			}
			continue
		}
		_ = ws_presence_dispatch(info, pres, flight)
		ws_presence_flight_release(rawptr(flight))
		ws_frame_release(change_frame)
		ws_frame_release(list_frame)
		ws_frame_release(count_frame)
		ws_presence_snapshot_done(pres)
		if !ws_presence_flush_finish(info, pres, loop_ptr) {
			return
		}
	}
}

// ws_presence_box_waiting makes one box wait for its drain after a refused send. Loop thread only.
@(private)
ws_presence_box_waiting :: proc(pres: ^Ws_Presence_Info, box: ^Ws_Presence_Box) {
	if box.state == .New || box.state == .Fresh {
		ws_presence_need_add(pres, -1)
	}
	box.state = .Waiting
}

// ws_presence_flight_run delivers one flush flight on its loop to the boxes of its part.
@(private)
ws_presence_flight_run :: proc(l: ^Ws_Loop, job: ^Ws_Job, flight: ^Ws_Presence_Flight) {
	if l == nil || flight == nil || flight.info == nil || flight.pres == nil || job == nil {
		return
	}
	part: ^Ws_Topic_Part
	for i in 0 ..< len(flight.jobs) {
		if &flight.jobs[i] == job {
			part = flight.parts[i]
			break
		}
	}
	if part == nil {
		return
	}
	info := flight.info
	pres := flight.pres
	part.pres_walk = part.pres_head
	for box := ws_presence_walk_next(part); box != nil; box = ws_presence_walk_next(part) {
		when ODIN_TEST {
			// Relaxed: the counter only proves the size of one delivery walk in tests.
			sync.atomic_add_explicit(&ws_presence_visited_n, 1, .Relaxed)
		}
		if box.entry.pres != pres {
			continue
		}
		if box.state == .Waiting {
			continue
		}
		entry := box.entry
		member := box.member
		frame: ^Ws_Frame_Data
		kind_list := false
		switch flight.mode {
		case .Count:
			frame = flight.count_frame
		case .List_All:
			frame = flight.list_frame
			kind_list = true
		case .Change:
			if box.state == .Current {
				frame = flight.change_frame
			} else {
				frame = flight.list_frame
				kind_list = true
			}
		}
		if frame == nil {
			continue
		}
		if kind_list && box.you_pending {
			yframe, yok := ws_presence_encode_you(info, entry.id)
			if !yok {
				continue
			}
			ysent := ws_topic_try_send(member.conn, yframe)
			ws_frame_release(yframe)
			if ws_topic_member_is_dead(member) {
				continue
			}
			if ysent == .Full {
				ws_presence_box_waiting(pres, box)
				continue
			}
			if ysent == .Closed {
				continue
			}
			box.you_pending = false
		}
		sent := ws_topic_try_send(member.conn, frame)
		if ws_topic_member_is_dead(member) {
			continue
		}
		if sent == .Sent {
			if kind_list && (box.state == .New || box.state == .Fresh) {
				box.state = .Current
				ws_presence_need_add(pres, -1)
			}
		} else if sent == .Full {
			ws_presence_box_waiting(pres, box)
		}
	}
}
