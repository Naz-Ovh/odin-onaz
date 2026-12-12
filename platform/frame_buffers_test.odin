package platform

import "core:testing"

@(private)
test_frames :: proc(t: ^testing.T, slot_count: int, per_pool: int) -> (Frame_Buffers, []Buffer_Slot) {
	storage := make([]Buffer_Slot, slot_count, context.temp_allocator)
	m: Frame_Buffers
	err := init(&m, storage, per_pool)
	testing.expect_value(t, err, Frame_Error.None)
	return m, storage
}

@(test)
test_zero_manager_is_safe :: proc(t: ^testing.T) {
	m: Frame_Buffers
	h, err := acquire(&m)
	testing.expect_value(t, err, Frame_Error.Not_Initialized)
	testing.expect_value(t, h, Buffer_Handle{})
	_, err = pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.Not_Initialized)
	testing.expect_value(t, submit(&m, {}), Frame_Error.Not_Initialized)
	testing.expect_value(t, cancel(&m, {}), Frame_Error.Not_Initialized)
	testing.expect_value(t, release(&m, {}), Frame_Error.Not_Initialized)
	testing.expect_value(t, retire_pool(&m, Pool_Id(1)), Frame_Error.Not_Initialized)
	testing.expect_value(t, pool_reclaim(&m, Pool_Id(1)), Frame_Error.Not_Initialized)
	testing.expect(t, !pool_reclaimable(&m, Pool_Id(1)), "zero manager has no reclaimable pool")
	_, err = buffer_handle(&m, Pool_Id(1), 0)
	testing.expect_value(t, err, Frame_Error.Not_Initialized)
}

@(test)
test_init_validation :: proc(t: ^testing.T) {
	storage2 := make([]Buffer_Slot, 2, context.temp_allocator)
	m: Frame_Buffers
	testing.expect_value(t, init(&m, storage2, 0), Frame_Error.Bad_Input)
	testing.expect_value(t, init(&m, storage2, -1), Frame_Error.Bad_Input)
	testing.expect_value(t, init(&m, nil, 2), Frame_Error.Bad_Input)
	testing.expect_value(t, init(&m, storage2, 3), Frame_Error.Bad_Input)
	testing.expect_value(t, init(&m, storage2, 2), Frame_Error.None)
	when size_of(int) == 8 {
		wide: Frame_Buffers
		testing.expect_value(t, init(&wide, storage2, int(0x1_0000_0000)), Frame_Error.Bad_Input)
	}
	_, err2 := pool_begin(&m)
	testing.expect_value(t, err2, Frame_Error.None)
	h, err := acquire(&m)
	testing.expect_value(t, err, Frame_Error.None)
	testing.expect_value(t, init(&m, storage2, 2), Frame_Error.Bad_Input)
	testing.expect_value(t, submit(&m, h), Frame_Error.None)
	testing.expect_value(t, release(&m, h), Frame_Error.None)
}

@(test)
test_basic_lifecycle_and_exhaustion :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 2, 2)
	_, err := acquire(&m)
	testing.expect_value(t, err, Frame_Error.No_Pool)
	pool, err2 := pool_begin(&m)
	testing.expect_value(t, err2, Frame_Error.None)
	testing.expect_value(t, pool_reclaimable(&m, pool), false)
	h1, err3 := acquire(&m)
	testing.expect_value(t, err3, Frame_Error.None)
	testing.expect_value(t, submit(&m, h1), Frame_Error.None)
	h2, err4 := acquire(&m)
	testing.expect_value(t, err4, Frame_Error.None)
	testing.expect(t, h2.slot != h1.slot, "second acquire takes the other slot")
	testing.expect_value(t, submit(&m, h2), Frame_Error.None)
	_, err = acquire(&m)
	testing.expect_value(t, err, Frame_Error.No_Free_Buffer)
	testing.expect_value(t, release(&m, h1), Frame_Error.None)
	h3, err5 := acquire(&m)
	testing.expect_value(t, err5, Frame_Error.None)
	testing.expect_value(t, h3.slot, h1.slot)
	testing.expect(t, h3.token != h1.token, "reused slot gets a fresh token")
	testing.expect_value(t, cancel(&m, h3), Frame_Error.None)
}

@(test)
test_one_drawing_at_a_time :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 4, 2)
	_, err := pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.None)
	h, err2 := acquire(&m)
	testing.expect_value(t, err2, Frame_Error.None)
	_, err = acquire(&m)
	testing.expect_value(t, err, Frame_Error.Frame_In_Progress)
	testing.expect_value(t, cancel(&m, h), Frame_Error.None)
	h2, err3 := acquire(&m)
	testing.expect_value(t, err3, Frame_Error.None)
	testing.expect_value(t, h2.slot, h.slot)
	testing.expect(t, h2.token > h.token, "token increases per acquire")
	testing.expect_value(t, submit(&m, h2), Frame_Error.None)
}

@(test)
test_wrong_state_and_duplicate_events :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 2, 2)
	pool, _ := pool_begin(&m)
	h, _ := acquire(&m)
	testing.expect_value(t, release(&m, h), Frame_Error.Not_Held)
	testing.expect_value(t, cancel(&m, h), Frame_Error.None)
	h, _ = acquire(&m)
	testing.expect_value(t, submit(&m, h), Frame_Error.None)
	testing.expect_value(t, cancel(&m, h), Frame_Error.Not_Drawing)
	testing.expect_value(t, release(&m, h), Frame_Error.None)
	testing.expect_value(t, release(&m, h), Frame_Error.Not_Held)
	testing.expect_value(t, submit(&m, h), Frame_Error.Not_Drawing)
	cur, err := buffer_handle(&m, pool, h.slot)
	testing.expect_value(t, err, Frame_Error.None)
	testing.expect_value(t, cur, h)
}

@(test)
test_stale_and_bad_handles :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 2, 2)
	pool, _ := pool_begin(&m)
	testing.expect_value(t, submit(&m, {}), Frame_Error.Bad_Handle)
	testing.expect_value(t, cancel(&m, {}), Frame_Error.Bad_Handle)
	testing.expect_value(t, release(&m, {}), Frame_Error.Bad_Handle)
	h, _ := acquire(&m)
	forged := Buffer_Handle{pool = h.pool, slot = h.slot, token = h.token + 99}
	testing.expect_value(t, submit(&m, forged), Frame_Error.Stale_Handle)
	oob := Buffer_Handle{pool = h.pool, slot = 99, token = h.token}
	testing.expect_value(t, submit(&m, oob), Frame_Error.Bad_Handle)
	unknown := Buffer_Handle{pool = Pool_Id(777), slot = 0, token = 1}
	testing.expect_value(t, release(&m, unknown), Frame_Error.Stale_Handle)
	testing.expect_value(t, cancel(&m, h), Frame_Error.None)
	h2, _ := acquire(&m)
	testing.expect_value(t, h2.slot, h.slot)
	testing.expect_value(t, submit(&m, h), Frame_Error.Stale_Handle)
	testing.expect_value(t, cancel(&m, h), Frame_Error.Stale_Handle)
	testing.expect_value(t, submit(&m, h2), Frame_Error.None)
	_, err := buffer_handle(&m, pool, 99)
	testing.expect_value(t, err, Frame_Error.Bad_Handle)
	_, err = buffer_handle(&m, Pool_Id(777), 0)
	testing.expect_value(t, err, Frame_Error.Stale_Handle)
	_, err = buffer_handle(&m, 0, 0)
	testing.expect_value(t, err, Frame_Error.Bad_Handle)
}

@(test)
test_retire_reclaim_and_stale_pool :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 4, 2)
	pool, _ := pool_begin(&m)
	_, err := pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.Pool_Active)
	h, _ := acquire(&m)
	testing.expect_value(t, submit(&m, h), Frame_Error.None)
	testing.expect_value(t, retire_pool(&m, pool), Frame_Error.None)
	testing.expect_value(t, retire_pool(&m, pool), Frame_Error.Already_Retired)
	testing.expect_value(t, retire_pool(&m, 0), Frame_Error.Bad_Handle)
	testing.expect_value(t, retire_pool(&m, Pool_Id(777)), Frame_Error.Stale_Handle)
	testing.expect(t, !pool_reclaimable(&m, pool), "held slot blocks reclaim")
	testing.expect_value(t, pool_reclaim(&m, pool), Frame_Error.Not_Reclaimable)
	testing.expect_value(t, release(&m, h), Frame_Error.None)
	testing.expect(t, pool_reclaimable(&m, pool), "all free: backend may destroy")
	testing.expect_value(t, pool_reclaim(&m, pool), Frame_Error.None)
	testing.expect_value(t, pool_reclaim(&m, pool), Frame_Error.Stale_Handle)
	testing.expect_value(t, release(&m, h), Frame_Error.Stale_Handle)
	_, err = buffer_handle(&m, pool, 0)
	testing.expect_value(t, err, Frame_Error.Stale_Handle)
	next, err2 := pool_begin(&m)
	testing.expect_value(t, err2, Frame_Error.None)
	testing.expect(t, next > pool, "pool ids are monotonic, never reused")
}

@(test)
test_retire_during_draw_close_path :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 2, 2)
	pool, _ := pool_begin(&m)
	h, _ := acquire(&m)
	testing.expect_value(t, retire_pool(&m, pool), Frame_Error.None)
	testing.expect_value(t, submit(&m, h), Frame_Error.Pool_Retired)
	testing.expect(t, !pool_reclaimable(&m, pool), "drawing slot blocks reclaim")
	testing.expect_value(t, cancel(&m, h), Frame_Error.None)
	testing.expect(t, pool_reclaimable(&m, pool), "cancelled slot is reclaimable")
	_, err := acquire(&m)
	testing.expect_value(t, err, Frame_Error.No_Pool)
	testing.expect_value(t, pool_reclaim(&m, pool), Frame_Error.None)
}

@(test)
test_storage_exhaustion_recovers :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 4, 2)
	pa, _ := pool_begin(&m)
	ha1, _ := acquire(&m)
	testing.expect_value(t, submit(&m, ha1), Frame_Error.None)
	ha2, _ := acquire(&m)
	testing.expect_value(t, submit(&m, ha2), Frame_Error.None)
	testing.expect_value(t, retire_pool(&m, pa), Frame_Error.None)
	pb, _ := pool_begin(&m)
	hb1, _ := acquire(&m)
	testing.expect_value(t, submit(&m, hb1), Frame_Error.None)
	hb2, _ := acquire(&m)
	testing.expect_value(t, submit(&m, hb2), Frame_Error.None)
	testing.expect_value(t, retire_pool(&m, pb), Frame_Error.None)
	_, err := pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.Storage_Exhausted)
	testing.expect_value(t, release(&m, ha1), Frame_Error.None)
	testing.expect(t, !pool_reclaimable(&m, pa), "second held slot still blocks")
	_, err = pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.Storage_Exhausted)
	testing.expect_value(t, release(&m, ha2), Frame_Error.None)
	testing.expect(t, pool_reclaimable(&m, pa), "releasing the last held slot frees the pool")
	testing.expect_value(t, pool_reclaim(&m, pa), Frame_Error.None)
	pc, err2 := pool_begin(&m)
	testing.expect_value(t, err2, Frame_Error.None)
	testing.expect(t, pc > pb, "recovered pool id still monotonic")
}

@(test)
test_counter_overflow_refuses_to_wrap :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 4, 2)
	m.next_pool = 0xFFFF_FFFF
	pool, err := pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.None)
	testing.expect_value(t, pool, Pool_Id(0xFFFF_FFFF))
	testing.expect_value(t, retire_pool(&m, pool), Frame_Error.None)
	_, err = pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.Id_Exhausted)

	m2, _ := test_frames(t, 2, 2)
	_, _ = pool_begin(&m2)
	h1, _ := acquire(&m2)
	testing.expect_value(t, submit(&m2, h1), Frame_Error.None)
	m2.next_token = 0xFFFF_FFFF_FFFF_FFFF
	h2, err2 := acquire(&m2)
	testing.expect_value(t, err2, Frame_Error.None)
	testing.expect_value(t, h2.token, u64(0xFFFF_FFFF_FFFF_FFFF))
	testing.expect_value(t, submit(&m2, h2), Frame_Error.None)
	testing.expect_value(t, release(&m2, h1), Frame_Error.None)
	_, err = acquire(&m2)
	testing.expect_value(t, err, Frame_Error.Id_Exhausted)
}

@(test)
test_independent_managers :: proc(t: ^testing.T) {
	a, _ := test_frames(t, 2, 2)
	b, _ := test_frames(t, 2, 2)
	pa, _ := pool_begin(&a)
	pb, _ := pool_begin(&b)
	testing.expect_value(t, pa, pb)
	ha, _ := acquire(&a)
	hb, _ := acquire(&b)
	testing.expect_value(t, submit(&a, ha), Frame_Error.None)
	testing.expect_value(t, submit(&b, hb), Frame_Error.None)
	testing.expect_value(t, release(&a, ha), Frame_Error.None)
	testing.expect_value(t, release(&b, hb), Frame_Error.None)
}

@(private)
Queued_Release :: struct {
	handle: Buffer_Handle,
}

// Regression: a compositor release event queued twice (captured handle
// retained in each queued event) must not free the NEXT submission
// when the delayed duplicate is finally dispatched after slot reuse.
// The backend owns raw event identity by capturing handles at queue
// time; buffer_handle re-resolution at dispatch would fetch the new
// token and wrongly succeed.
@(test)
test_queued_duplicate_release_after_reuse :: proc(t: ^testing.T) {
	m, _ := test_frames(t, 2, 2)
	pool, err := pool_begin(&m)
	testing.expect_value(t, err, Frame_Error.None)
	h1, err2 := acquire(&m)
	testing.expect_value(t, err2, Frame_Error.None)
	testing.expect_value(t, submit(&m, h1), Frame_Error.None)
	first := Queued_Release{handle = h1}
	delayed_duplicate := Queued_Release{handle = h1}
	testing.expect_value(t, release(&m, first.handle), Frame_Error.None)
	h2, err3 := acquire(&m)
	testing.expect_value(t, err3, Frame_Error.None)
	testing.expect_value(t, h2.slot, h1.slot)
	testing.expect(t, h2.token != h1.token, "reused slot, fresh token")
	testing.expect_value(t, submit(&m, h2), Frame_Error.None)
	testing.expect_value(t, retire_pool(&m, pool), Frame_Error.None)
	testing.expect(t, !pool_reclaimable(&m, pool), "new submission held")
	testing.expect_value(t, release(&m, delayed_duplicate.handle), Frame_Error.Stale_Handle)
	testing.expect(t, !pool_reclaimable(&m, pool), "actual submission still held after stale duplicate")
	testing.expect_value(t, release(&m, h2), Frame_Error.None)
	testing.expect(t, pool_reclaimable(&m, pool), "drained after real release")
}

@(test)
test_slot_layout_compact :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Buffer_Slot) <= 24, "slot fields grouped to minimize padding")
	when size_of(rawptr) == 8 {
		testing.expect_value(t, size_of(Buffer_Slot), 24)
	}
}
