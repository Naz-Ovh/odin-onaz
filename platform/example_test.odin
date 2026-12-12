package platform

import "core:testing"

// Runnable example: a fake backend wired exactly like a real one.
// The backend owns OS buffer ids and pixel storage (here plain u32s);
// the manager only tracks (pool, slot, token) ownership. Retain each
// submitted handle (submitted_a/submitted_b below): when a compositor
// release event arrives the backend captures that handle into its
// queued event AT INGEST TIME, and dispatch presents the captured
// handle. It must never re-resolve via buffer_handle at dispatch
// time — that returns the slot's latest token, which after reuse
// belongs to a newer submission. Raw event identity is the backend's
// responsibility; see test_queued_duplicate_release_after_reuse.
@(private)
Fake_Release_Event :: struct {
	os_id:  u32,
	handle: Buffer_Handle,
}

@(test)
example_fake_backend_lifecycle :: proc(t: ^testing.T) {
	storage := make([]Buffer_Slot, 4, context.temp_allocator)
	m: Frame_Buffers
	testing.expect_value(t, init(&m, storage, 2), Frame_Error.None)

	pool_a, e_begin_a := pool_begin(&m)
	testing.expect_value(t, e_begin_a, Frame_Error.None)
	os_a := [2]u32{101, 102}
	submitted_a: [2]Buffer_Handle
	destroyed := 0

	h1, e_acq1 := acquire(&m)
	testing.expect_value(t, e_acq1, Frame_Error.None)
	_ = os_a[h1.slot]
	submitted_a[h1.slot] = h1
	testing.expect_value(t, submit(&m, h1), Frame_Error.None)
	h2, e_acq2 := acquire(&m)
	testing.expect_value(t, e_acq2, Frame_Error.None)
	submitted_a[h2.slot] = h2
	testing.expect_value(t, submit(&m, h2), Frame_Error.None)

	slot101, found101 := fake_slot_for(&os_a, 101)
	testing.expect(t, found101, "os buffer 101 maps to a slot")
	ev101 := Fake_Release_Event{os_id = 101, handle = submitted_a[slot101]}
	testing.expect_value(t, ev101.handle, h1)
	testing.expect_value(t, release(&m, ev101.handle), Frame_Error.None)

	testing.expect_value(t, retire_pool(&m, pool_a), Frame_Error.None)
	if pool_reclaimable(&m, pool_a) {
		destroyed += 1
	}
	testing.expect_value(t, destroyed, 0)

	pool_b, e_begin_b := pool_begin(&m)
	testing.expect_value(t, e_begin_b, Frame_Error.None)
	os_b := [2]u32{201, 202}
	submitted_b: [2]Buffer_Handle
	hb, e_acqb := acquire(&m)
	testing.expect_value(t, e_acqb, Frame_Error.None)
	_ = os_b[hb.slot]
	submitted_b[hb.slot] = hb
	testing.expect_value(t, submit(&m, hb), Frame_Error.None)

	slot102, found102 := fake_slot_for(&os_a, 102)
	testing.expect(t, found102, "os buffer 102 maps to a slot")
	ev102 := Fake_Release_Event{os_id = 102, handle = submitted_a[slot102]}
	testing.expect_value(t, ev102.handle, h2)
	testing.expect_value(t, release(&m, ev102.handle), Frame_Error.None)
	if pool_reclaimable(&m, pool_a) {
		destroyed += 1
	}
	testing.expect_value(t, destroyed, 1)
	testing.expect_value(t, pool_reclaim(&m, pool_a), Frame_Error.None)

	hb2, e_acqb2 := acquire(&m)
	testing.expect_value(t, e_acqb2, Frame_Error.None)
	submitted_b[hb2.slot] = hb2
	testing.expect_value(t, retire_pool(&m, pool_b), Frame_Error.None)
	testing.expect_value(t, submit(&m, hb2), Frame_Error.Pool_Retired)
	testing.expect_value(t, cancel(&m, hb2), Frame_Error.None)
	testing.expect_value(t, release(&m, submitted_b[hb.slot]), Frame_Error.None)
	testing.expect(t, pool_reclaimable(&m, pool_b), "closed pool fully reclaimable")
	testing.expect_value(t, pool_reclaim(&m, pool_b), Frame_Error.None)
}

@(private)
fake_slot_for :: proc(ids: ^[2]u32, os_id: u32) -> (u32, bool) {
	for id, i in ids {
		if id == os_id {
			return u32(i), true
		}
	}
	return 0, false
}
