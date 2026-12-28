package ono

import "core:sync"
import "core:time"
import "onaz:net/loop"

// ws_presence_claim_locked claims the one flush of pres when none runs. The caller holds the mutex.
@(private)
ws_presence_claim_locked :: proc(pres: ^Ws_Presence_Info) -> bool {
	if pres.flushing {
		pres.pending = true
		return false
	}
	pres.flushing = true
	pres.pending = false
	return true
}

// ws_presence_arm_timer puts the flush timer of pres on loop_ptr. It takes one topic holder and
// one presence reference for the armed time. Call it on that loop thread.
@(private)
ws_presence_arm_timer :: proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info, loop_ptr: ^Ws_Loop) {
	rule := info.pattern.rule
	sync.mutex_lock(&info.mutex)
	if ws_presence_load(info) != pres || len(pres.entries) == 0 || pres.timer_armed || pres.flushing {
		if pres.flushing && ws_presence_load(info) == pres {
			pres.pending = true
		}
		sync.mutex_unlock(&info.mutex)
		return
	}
	now := time.tick_now()
	remaining_ms: i64 = 1
	if pres.last_valid {
		elapsed := time.tick_diff(pres.last_flush, now)
		period := time.Duration(rule.presence_ms) * time.Millisecond
		if elapsed < period {
			rest := period - elapsed
			remaining_ms = i64((rest + time.Millisecond - 1) / time.Millisecond)
			if remaining_ms < 1 {
				remaining_ms = 1
			}
		}
	}
	pres.timer_armed = true
	pres.wake_loop = loop_ptr
	pres.timer = loop.Timer{run = ws_presence_timer_run, data = rawptr(pres)}
	ws_presence_pres_acquire(pres)
	pres.wake_next = loop_ptr.presence_armed
	loop_ptr.presence_armed = pres
	sync.mutex_unlock(&info.mutex)
	ws_presence_holder_take(info)
	// Valid arguments on the owner thread: the timer cannot fail and allocates nothing.
	_ = loop.timer_start(loop_ptr.lp, &pres.timer, remaining_ms)
}

// ws_presence_arm asks for one flush of a topic from loop_ptr, at once when the last flush is
// presence_ms old and by its timer at its end otherwise. Call it on a loop thread.
@(private)
ws_presence_arm :: proc(info: ^Ws_Topic_Info, loop_ptr: ^Ws_Loop) {
	if info == nil || loop_ptr == nil || loop_ptr.lp == nil {
		return
	}
	sync.mutex_lock(&info.mutex)
	pres := ws_presence_load(info)
	if pres == nil || len(pres.entries) == 0 {
		sync.mutex_unlock(&info.mutex)
		return
	}
	ws_presence_pres_acquire(pres)
	if pres.flushing {
		pres.pending = true
		sync.mutex_unlock(&info.mutex)
		ws_presence_pres_release(pres)
		return
	}
	if pres.timer_armed {
		sync.mutex_unlock(&info.mutex)
		ws_presence_pres_release(pres)
		return
	}
	rule := info.pattern.rule
	due := !pres.last_valid
	if pres.last_valid {
		period := time.Duration(rule.presence_ms) * time.Millisecond
		due = time.tick_since(pres.last_flush) >= period
	}
	if due {
		pres.flushing = true
		pres.pending = false
		sync.mutex_unlock(&info.mutex)
		ws_presence_flush_body(info, pres, loop_ptr)
		ws_presence_pres_release(pres)
		return
	}
	sync.mutex_unlock(&info.mutex)
	ws_presence_arm_timer(info, pres, loop_ptr)
	ws_presence_pres_release(pres)
}

// ws_presence_timer_run runs the armed flush on the loop that armed it.
@(private)
ws_presence_timer_run :: proc(lp: ^loop.Loop, t: ^loop.Timer) {
	_ = lp
	if t == nil {
		return
	}
	pres := cast(^Ws_Presence_Info)t.data
	if pres == nil {
		return
	}
	l := pres.wake_loop
	info := pres.info
	prev: ^Ws_Presence_Info
	for cur := l.presence_armed; cur != nil; cur = cur.wake_next {
		if cur == pres {
			if prev != nil {
				prev.wake_next = pres.wake_next
			} else {
				l.presence_armed = pres.wake_next
			}
			pres.wake_next = nil
			break
		}
		prev = cur
	}
	claim := false
	sync.mutex_lock(&info.mutex)
	if ws_presence_load(info) == pres {
		pres.timer_armed = false
		if len(pres.entries) > 0 {
			claim = ws_presence_claim_locked(pres)
		}
	}
	sync.mutex_unlock(&info.mutex)
	if claim {
		ws_presence_flush_body(info, pres, l)
	}
	ws_topic_holder_done(info)
	ws_presence_pres_release(pres)
}
