package ono

import "core:sync"
import "onaz:net/loop"
import ws_server "onaz:net/ws/server"

// ws_loop_drop_job releases the publication of a queued job without freeing an inline job.
@(private)
ws_loop_drop_job :: proc(l: ^Ws_Loop, job: ^Ws_Job) {
	if job == nil {
		return
	}
	pub := job.pub
	if pub == nil {
		return
	}
	if !job.inline {
		job.pub = nil
	}
	switch job.kind {
	case .Publish:
		ws_pub_release(pub)
	case .Topic_Publish:
		ws_topic_pub_release(pub)
	case .User_Publish:
		ws_user_pub_release(pub)
	case .Presence_Publish:
		ws_presence_flight_release(pub)
	case .Space_Batch:
		ws_space_batch_release(pub)
	case .Space_Call:
		ws_space_call_drop(pub)
	case .Send_Text, .Send_Binary, .Close, .Close_All:
	}
}

// ws_jobs_free releases a detached chain of jobs. An inline job may free its own block, so the
// next pointer and the inline mark are read before the release.
@(private)
ws_jobs_free :: proc(l: ^Ws_Loop, head: ^Ws_Job) {
	for job := head; job != nil; {
		next := job.next
		inline := job.inline
		ws_loop_drop_job(l, job)
		if !inline {
			ws_job_free(l, job)
		}
		job = next
	}
}

// ws_worker_close_all asks one worker to send every client a close frame. Safe from any thread.
@(private)
ws_worker_close_all :: proc(w: ^Loop_Worker($S), code: u16, reason: string) {
	l := w.ws
	if l == nil {
		return
	}
	job := ws_job_make(l, .Close_All, transmute([]u8)reason, true)
	if job == nil {
		return
	}
	job.code = code
	sync.mutex_lock(&l.mutex)
	if !l.active || !ws_queue_job(l, job, false) {
		sync.mutex_unlock(&l.mutex)
		ws_job_free(l, job)
		return
	}
	sync.mutex_unlock(&l.mutex)
}

// ws_job_make allocates one job and copies data when copy_data is true.
@(private, require_results)
ws_job_make :: proc(l: ^Ws_Loop, kind: Ws_Job_Kind, data: []u8, copy_data: bool) -> ^Ws_Job {
	job, err := new(Ws_Job, l.allocator)
	if err != nil || job == nil {
		return nil
	}
	job^ = Ws_Job{kind = kind, bytes = WS_QUEUE_JOB_BYTES}
	if copy_data && len(data) > 0 {
		buf, berr := make([]u8, len(data), l.allocator)
		if berr != nil {
			free(job, l.allocator)
			return nil
		}
		copy(buf, data)
		job.buf = buf
		job.data = buf
		if len(data) > max(int) - job.bytes {
			job.bytes = max(int)
		} else {
			job.bytes += len(data)
		}
	}
	return job
}

// ws_job_free releases one job.
@(private)
ws_job_free :: proc(l: ^Ws_Loop, job: ^Ws_Job) {
	if job == nil {
		return
	}
	if len(job.buf) > 0 {
		delete(job.buf, l.allocator)
	}
	free(job, l.allocator)
}

// ws_queue_job appends job and posts the loop once when the queue turns non-empty from another
// thread. On the loop's own thread the post hook runs the queue before the loop sleeps, so no
// wake syscall is made. The caller holds l.mutex. It returns false when stopped or, unless the
// queue is empty, over WS_QUEUE_MAX_BYTES; the counted bytes of one job are capped at that limit
// so the queued sum cannot overflow, and a job that waits is the only memory a queue holds.
@(private)
ws_queue_job :: proc(l: ^Ws_Loop, job: ^Ws_Job, count_limit: bool) -> bool {
	if !l.active || job == nil {
		return false
	}
	counted := job.bytes
	if counted < 0 || counted > WS_QUEUE_MAX_BYTES {
		counted = WS_QUEUE_MAX_BYTES
	}
	if count_limit && l.queue_head != nil && counted > WS_QUEUE_MAX_BYTES - l.queue_bytes {
		return false
	}
	job.bytes = counted
	job.next = nil
	if l.queue_tail != nil {
		l.queue_tail.next = job
	} else {
		l.queue_head = job
	}
	l.queue_tail = job
	l.queue_bytes += job.bytes
	if l.queue_head == job && !l.post_pending && l != ws_current_loop {
		l.post = loop.Post{run = ws_job_post, data = rawptr(l)}
		err := loop.loop_post(l.lp, &l.post)
		if err == .Closed || err == .Invalid {
			l.queue_head, l.queue_tail = nil, nil
			l.queue_bytes -= job.bytes
			return false
		}
		l.post_pending = true
	}
	return true
}

// ws_loop_detach_one_batch removes the jobs waiting now from the queue. The caller runs them.
@(private)
ws_loop_detach_one_batch :: proc(l: ^Ws_Loop) -> ^Ws_Job {
	sync.mutex_lock(&l.mutex)
	head := l.queue_head
	if head == nil {
		sync.mutex_unlock(&l.mutex)
		return nil
	}
	l.queue_head, l.queue_tail = nil, nil
	total := 0
	for job := head; job != nil; job = job.next {
		total += job.bytes
	}
	l.queue_bytes -= total
	if l.queue_bytes < 0 {
		l.queue_bytes = 0
	}
	sync.mutex_unlock(&l.mutex)
	return head
}

// ws_loop_run_batch runs a detached batch on the loop thread. An inline job may free its block.
@(private)
ws_loop_run_batch :: proc(l: ^Ws_Loop, head: ^Ws_Job) {
	for job := head; job != nil; {
		next := job.next
		inline := job.inline
		ws_job_run(l, job)
		if !inline {
			ws_job_free(l, job)
		}
		job = next
	}
}

// ws_job_post runs one queued batch of one loop. Jobs posted while it runs are posted again. The queue may
// be empty, because the post hook also works it off. Whether to post again is always decided under the
// lock that queues jobs: a job queued since then saw post_pending set and relies on this post.
@(private)
ws_job_post :: proc(lp: ^loop.Loop, p: ^loop.Post) {
	_ = lp
	l := cast(^Ws_Loop)p.data
	if head := ws_loop_detach_one_batch(l); head != nil {
		ws_loop_run_batch(l, head)
	}
	sync.mutex_lock(&l.mutex)
	if l.queue_head != nil && l.active {
		l.post = loop.Post{run = ws_job_post, data = rawptr(l)}
		err := loop.loop_post(l.lp, &l.post)
		if err == .Closed || err == .Invalid {
			l.post_pending = false
		} else {
			l.post_pending = true
		}
	} else {
		l.post_pending = false
	}
	sync.mutex_unlock(&l.mutex)
}

// ws_loop_post_hook runs local queued jobs before the WebSocket server flushes its deliveries.
// Work posted on the loop's own thread needs no wake syscall: it is worked off here before the
// loop sleeps. Work produced by callbacks during the flush is drained in the same turn too.
@(private)
ws_loop_post_hook :: proc(lp: ^loop.Loop, data: rawptr) {
	wl := ws_current_loop
	if wl == nil || wl.lp != lp {
		return
	}
	defer ws_loop_reap_dead(wl)
	ws_spaces_turn(wl)
	head := ws_loop_detach_one_batch(wl)
	if head != nil {
		ws_loop_run_batch(wl, head)
	}
	if wl.prev_post != nil {
		wl.prev_post(lp, data)
	}
	ws_loop_run_local(wl)
	// A flush sends, a send can close a connection, and its close callback may publish: such a job has no
	// post, and a job of another thread behind it makes none either, so it must run before the loop sleeps.
	for ws_topics_flush_needed(wl) || ws_spaces_flush_needed(wl) {
		if ws_topics_flush_needed(wl) {
			ws_topics_flush_loop(wl)
		}
		ws_spaces_flush_loop(wl)
		// A flush delivery can close a connection whose callback sends again on this loop.
		// Those space records wait for the next round of this loop, not for a later turn.
		if !ws_loop_run_local(wl) && !ws_spaces_flush_needed(wl) {
			break
		}
	}
}

// ws_loop_run_local works off the jobs that no post announced and tells whether there were any.
@(private)
ws_loop_run_local :: proc(wl: ^Ws_Loop) -> (ran: bool) {
	for {
		sync.mutex_lock(&wl.mutex)
		more := wl.queue_head != nil && !wl.post_pending && wl.active
		sync.mutex_unlock(&wl.mutex)
		if !more {
			return ran
		}
		head := ws_loop_detach_one_batch(wl)
		if head == nil {
			return ran
		}
		ran = true
		ws_loop_run_batch(wl, head)
		if wl.ws != nil {
			ws_server.server_drain_pending(wl.ws)
		}
	}
}

// ws_job_run does one queued job on the loop thread.
@(private)
ws_job_run :: proc(l: ^Ws_Loop, job: ^Ws_Job) {
	switch job.kind {
	case .Publish:
		pub := cast(^Ws_Publish)job.pub
		skip := job.skip
		if pub != nil && !ws_publish_here(l, pub, skip) {
			ws_pub_release(job.pub)
		}
	case .Topic_Publish:
		tpub := cast(^Ws_Topic_Pub)job.pub
		if tpub != nil {
			ws_topic_pub_run(l, tpub)
			ws_topic_pub_release(job.pub)
		}
	case .User_Publish:
		upub := cast(^Ws_User_Pub)job.pub
		if upub != nil {
			ws_user_pub_run(l, upub)
			ws_user_pub_release(job.pub)
		}
	case .Presence_Publish:
		pflight := cast(^Ws_Presence_Flight)job.pub
		if pflight != nil {
			ws_presence_flight_run(l, job, pflight)
			ws_presence_flight_release(job.pub)
		}
	case .Space_Batch:
		batch := cast(^Ws_Space_Batch)job.pub
		if batch != nil {
			ws_space_batch_run(l, batch)
		}
	case .Space_Call:
		call := cast(^Ws_Space_Call)job.pub
		if call != nil {
			ws_space_call_run(l, call)
		}
	case .Close_All:
		ws_server.close_all(l.ws, job.code, string(job.data))
	case .Send_Text, .Send_Binary, .Close:
		conn := ws_job_conn(l, job)
		if conn == nil {
			return
		}
		if job.kind != .Close && !ws_topics_before_send(cast(^Ws(u8))conn.user_data) {
			return
		}
		switch job.kind {
		case .Send_Text:
			_, _ = ws_server.send_text(conn, string(job.data))
		case .Send_Binary:
			_, _ = ws_server.send_binary(conn, job.data)
		case .Close:
			_ = ws_server.end(conn, job.code, string(job.data))
		case .Publish, .Topic_Publish, .User_Publish, .Presence_Publish, .Close_All, .Space_Batch, .Space_Call:
		}
	}
}

// ws_loop_enqueue_publish_job queues one inline publication job for a loop. The caller took its
// reference; on failure the caller releases that reference.
@(private)
ws_loop_enqueue_publish_job :: proc(l: ^Ws_Loop, job: ^Ws_Job) -> bool {
	if l == nil || job == nil {
		return false
	}
	sync.mutex_lock(&l.mutex)
	if !l.active || !ws_queue_job(l, job, true) {
		sync.mutex_unlock(&l.mutex)
		return false
	}
	sync.mutex_unlock(&l.mutex)
	return true
}

// ws_post_job queues a send or close for a connection handle from any thread. It takes only the
// lock of that loop, so it is safe while other loops run or stop.
@(private)
ws_post_job :: proc(handle: Ws_Handle($S), kind: Ws_Job_Kind, data: []u8, code: u16, reason: string) -> bool {
	l := handle._loop
	if l == nil || handle._slot < 0 {
		return false
	}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	if !l.active || int(handle._slot) >= len(l.slots) {
		return false
	}
	slot := &l.slots[handle._slot]
	if !slot.active || slot.generation != handle._generation {
		return false
	}
	payload := data
	if kind == .Close {
		payload = transmute([]u8)reason
	}
	job := ws_job_make(l, kind, payload, kind != .Close || len(reason) > 0)
	if job == nil {
		return false
	}
	job.slot = handle._slot
	job.generation = handle._generation
	job.code = code
	if !ws_queue_job(l, job, true) {
		ws_job_free(l, job)
		return false
	}
	return true
}

// ws_job_conn returns the live connection of a send job, or nil when its slot is gone or reused.
@(private)
ws_job_conn :: proc(l: ^Ws_Loop, job: ^Ws_Job) -> ^ws_server.Conn {
	if job.slot < 0 {
		return nil
	}
	sync.mutex_lock(&l.mutex)
	conn: ^ws_server.Conn
	if int(job.slot) < len(l.slots) {
		slot := &l.slots[job.slot]
		if slot.active && slot.generation == job.generation {
			conn = slot.conn
		}
	}
	sync.mutex_unlock(&l.mutex)
	return conn
}
