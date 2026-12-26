#+build linux

package platform

import "core:sys/linux"
import "core:testing"
import "onaz:platform/linux/wayland"

@(private)
make_wire_event :: proc(buf: []byte, object: u32, opcode: u16, put: proc(m: ^wayland.Message)) -> wayland.Event {
	m: wayland.Message
	wayland.message_begin(&m, object, opcode)
	if put != nil {
		put(&m)
	}
	_ = wayland.message_finish(&m)
	copy(buf, m.buf[:m.len])
	return wayland.Event{
		object = object,
		opcode = opcode,
		args = wayland.Arg_Reader{body = buf[8:m.len]},
	}
}

@(test)
test_presentation_clock_id_and_presented_decode :: proc(t: ^testing.T) {
	b: Linux_Backend
	b.presentation = 10
	b.windows[0].occupied = true
	buf: [64]byte

	// clock_id = CLOCK_MONOTONIC
	clk_ev := make_wire_event(buf[:], 10, WP_PRESENTATION_EVENT_CLOCK_ID, proc(m: ^wayland.Message) {
		wayland.put_uint(m, u32(linux.Clock_Id.MONOTONIC))
	})
	testing.expect(t, presentation_event(&b, &clk_ev), "clock_id decoded")
	testing.expect(t, b.pres_has_clock, "has_clock set")
	testing.expect_value(t, b.pres_clock_id, u32(linux.Clock_Id.MONOTONIC))

	// Allocate feedback slot and decode presented event.
	slot := pres_feedback_alloc(&b)
	testing.expect_value(t, slot, 0)
	b.pres_feedbacks[slot] = Pres_Feedback{id = 42, window_idx = 0}
	testing.expect_value(t, pres_feedback_find(&b, 42), 0)

	pres_ev := make_wire_event(buf[:], 42, WP_PRESENTATION_FEEDBACK_EVENT_PRESENTED, proc(m: ^wayland.Message) {
		wayland.put_uint(m, 0)          // tv_sec_hi
		wayland.put_uint(m, 123)        // tv_sec_lo
		wayland.put_uint(m, 456_789)    // tv_nsec
		wayland.put_uint(m, 6_944_444)  // refresh (144 Hz)
		wayland.put_uint(m, 1)          // seq_hi
		wayland.put_uint(m, 99)         // seq_lo
		wayland.put_uint(m, 0x07)       // flags
	})
	testing.expect(t, presentation_feedback_event(&b, slot, &pres_ev), "presented decoded")
	testing.expect_value(t, pres_feedback_find(&b, 42), -1) // slot freed
	w := &b.windows[0]
	testing.expect(t, w.timing.has_present, "has_present set")
	testing.expect_value(t, w.timing.last_present_ns, u64(123_000_456_789))
	testing.expect_value(t, w.timing.refresh_ns, u64(6_944_444))
	testing.expect_value(t, w.timing.present_seq, (u64(1) << 32) | 99)
	testing.expect_value(t, w.timing.present_flags, u32(0x07))
}

@(test)
test_presentation_discarded_and_slot_reuse :: proc(t: ^testing.T) {
	b: Linux_Backend
	b.windows[1].occupied = true
	buf: [64]byte

	// Fill all slots to confirm full-table graceful handling.
	for i in 0 ..< PRES_FEEDBACK_MAX {
		s := pres_feedback_alloc(&b)
		testing.expect_value(t, s, i)
		b.pres_feedbacks[s] = Pres_Feedback{id = u32(100 + i), window_idx = 1}
	}
	testing.expect_value(t, pres_feedback_alloc(&b), -1)

	// Discarded frees its slot and increments discarded_count.
	disc_ev := make_wire_event(buf[:], 103, WP_PRESENTATION_FEEDBACK_EVENT_DISCARDED, nil)
	testing.expect(t, presentation_feedback_event(&b, 3, &disc_ev), "discarded decoded")
	testing.expect_value(t, b.windows[1].timing.discarded_count, u64(1))
	testing.expect_value(t, pres_feedback_alloc(&b), 3) // slot 3 reused

	// Release remaining entries for window 1 cleanly.
	pres_release_window(&b, 1)
	for i in 0 ..< PRES_FEEDBACK_MAX {
		testing.expect_value(t, b.pres_feedbacks[i].id, u32(0))
	}
}

@(test)
test_presentation_raw_ns_overflow_guard :: proc(t: ^testing.T) {
	testing.expect_value(t, pres_raw_to_ns(0, 10, 500), u64(10_000_000_500))
	testing.expect_value(t, pres_raw_to_ns(0xFFFF_FFFF, 0xFFFF_FFFF, 999), max(u64))
}
