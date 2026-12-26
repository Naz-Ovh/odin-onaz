#+build linux
// Wayland wp_presentation feedback tracking and CLOCK_MONOTONIC
// timestamp normalization for Linux windows. Uses a fixed
// per-backend feedback table so presenting allocates nothing.
package platform

import "core:sys/linux"
import "onaz:platform/linux/wayland"

PRES_FEEDBACK_MAX :: 16

// Pres_Feedback maps one in-flight wp_presentation_feedback
// object id to its owning window slot (id == 0 is a free slot).
Pres_Feedback :: struct {
	id:         u32,
	window_idx: int,
}

@(private, require_results)
timespec_to_ns :: proc "contextless" (ts: linux.Time_Spec) -> u64 {
	if ts.time_sec < 0 || ts.time_nsec < 0 {
		return 0
	}
	secs := u64(ts.time_sec)
	if secs > max(u64) / NS_PER_SEC {
		return max(u64)
	}
	return sat_add_u64(secs * NS_PER_SEC, u64(ts.time_nsec))
}

// mono_now_ns returns CLOCK_MONOTONIC in nanoseconds (0 on error).
@(private, require_results)
mono_now_ns :: proc "contextless" () -> u64 {
	ts, err := linux.clock_gettime(.MONOTONIC)
	if err != nil {
		return 0
	}
	return timespec_to_ns(ts)
}

// pres_raw_to_ns combines wp_presentation tv_sec_hi/lo and
// tv_nsec into nanoseconds without wrapping past max(u64).
@(private, require_results)
pres_raw_to_ns :: proc "contextless" (sec_hi, sec_lo, nsec: u32) -> u64 {
	secs := (u64(sec_hi) << 32) | u64(sec_lo)
	if secs > max(u64) / NS_PER_SEC {
		return max(u64)
	}
	return sat_add_u64(secs * NS_PER_SEC, u64(nsec))
}

// pres_clock_to_mono_ns converts a wp_presentation timestamp to
// CLOCK_MONOTONIC ns via clock_gettime delta when clock_id differs.
@(private, require_results)
pres_clock_to_mono_ns :: proc "contextless" (clock_id: u32, has_clock: bool, sec_hi, sec_lo, nsec: u32) -> u64 {
	raw_ns := pres_raw_to_ns(sec_hi, sec_lo, nsec)
	if !has_clock || clock_id == u32(linux.Clock_Id.MONOTONIC) {
		return raw_ns
	}
	mono_ts, merr := linux.clock_gettime(.MONOTONIC)
	src_ts, serr := linux.clock_gettime(linux.Clock_Id(clock_id))
	if merr != nil || serr != nil {
		return raw_ns
	}
	mono_ns := timespec_to_ns(mono_ts)
	src_ns := timespec_to_ns(src_ts)
	if mono_ns >= src_ns {
		return sat_add_u64(raw_ns, mono_ns - src_ns)
	}
	diff := src_ns - mono_ns
	if raw_ns > diff {
		return raw_ns - diff
	}
	return 0
}

@(private, require_results)
pres_feedback_find :: proc "contextless" (b: ^Linux_Backend, object: u32) -> int {
	if object == 0 {
		return -1
	}
	for i in 0 ..< PRES_FEEDBACK_MAX {
		if b.pres_feedbacks[i].id == object {
			return i
		}
	}
	return -1
}

@(private, require_results)
pres_feedback_alloc :: proc "contextless" (b: ^Linux_Backend) -> int {
	for i in 0 ..< PRES_FEEDBACK_MAX {
		if b.pres_feedbacks[i].id == 0 {
			return i
		}
	}
	return -1
}

@(private)
pres_feedback_free :: proc "contextless" (b: ^Linux_Backend, slot: int) {
	if slot < 0 || slot >= PRES_FEEDBACK_MAX {
		return
	}
	b.pres_feedbacks[slot] = {}
}

// pres_release_window drops any pending feedback entries for idx.
@(private)
pres_release_window :: proc "contextless" (b: ^Linux_Backend, idx: int) {
	for i in 0 ..< PRES_FEEDBACK_MAX {
		if b.pres_feedbacks[i].id != 0 && b.pres_feedbacks[i].window_idx == idx {
			b.pres_feedbacks[i] = {}
		}
	}
}

@(private, require_results)
window_idx_of_ptr :: proc "contextless" (b: ^Linux_Backend, w: ^Linux_Window) -> int {
	for i in 0 ..< MAX_WINDOWS {
		if &b.windows[i] == w {
			return i
		}
	}
	return -1
}

// send_presentation_feedback requests one-shot presentation
// feedback for w's pending commit. Returns true when skipped
// (no wp_presentation global or table full) so present never fails.
@(private, require_results)
send_presentation_feedback :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	if b.presentation == 0 || w.surface == 0 || !b.conn.open {
		return true
	}
	slot := pres_feedback_alloc(b)
	if slot < 0 {
		return true
	}
	widx := window_idx_of_ptr(b, w)
	if widx < 0 {
		return true
	}
	id, err := wayland.new_id(&b.conn)
	if err != nil {
		return false
	}
	// wp_presentation.feedback takes (surface: object, callback: new_id).
	m: wayland.Message
	wayland.message_begin(&m, b.presentation, WP_PRESENTATION_REQUEST_FEEDBACK)
	wayland.put_object(&m, w.surface)
	wayland.put_new_id(&m, id)
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	b.pres_feedbacks[slot] = Pres_Feedback{id = id, window_idx = widx}
	return true
}

@(private)
pres_record_presented :: proc "contextless" (w: ^Linux_Window, t_ns: u64, refresh: u32, seq_hi, seq_lo, flags: u32) {
	w.timing.last_present_ns = t_ns
	w.timing.refresh_ns = u64(refresh)
	w.timing.present_seq = (u64(seq_hi) << 32) | u64(seq_lo)
	w.timing.present_flags = flags
	w.timing.has_present = true
}

// presentation_event handles wp_presentation events (clock_id).
@(private, require_results)
presentation_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case WP_PRESENTATION_EVENT_CLOCK_ID:
		clk_id, ok := arg_uint(ev)
		if !ok {
			return false
		}
		b.pres_clock_id = clk_id
		b.pres_has_clock = true
		return true
	case:
		return true
	}
}

// presentation_feedback_event decodes sync_output, presented and
// discarded events and frees the feedback slot on completion.
@(private, require_results)
presentation_feedback_event :: proc(b: ^Linux_Backend, slot: int, ev: ^wayland.Event) -> bool {
	if slot < 0 || slot >= PRES_FEEDBACK_MAX {
		return true
	}
	widx := b.pres_feedbacks[slot].window_idx
	switch ev.opcode {
	case WP_PRESENTATION_FEEDBACK_EVENT_SYNC_OUTPUT:
		_, ok := arg_object(ev)
		return ok
	case WP_PRESENTATION_FEEDBACK_EVENT_PRESENTED:
		sec_hi, ok1 := arg_uint(ev)
		sec_lo, ok2 := arg_uint(ev)
		nsec, ok3 := arg_uint(ev)
		refresh, ok4 := arg_uint(ev)
		seq_hi, ok5 := arg_uint(ev)
		seq_lo, ok6 := arg_uint(ev)
		flags, ok7 := arg_uint(ev)
		pres_feedback_free(b, slot)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 || !ok7 {
			return false
		}
		if widx >= 0 && widx < MAX_WINDOWS && b.windows[widx].occupied {
			t_ns := pres_clock_to_mono_ns(b.pres_clock_id, b.pres_has_clock, sec_hi, sec_lo, nsec)
			pres_record_presented(&b.windows[widx], t_ns, refresh, seq_hi, seq_lo, flags)
		}
		return true
	case WP_PRESENTATION_FEEDBACK_EVENT_DISCARDED:
		pres_feedback_free(b, slot)
		if widx >= 0 && widx < MAX_WINDOWS && b.windows[widx].occupied {
			b.windows[widx].timing.discarded_count += 1
		}
		return true
	case:
		return true
	}
}
