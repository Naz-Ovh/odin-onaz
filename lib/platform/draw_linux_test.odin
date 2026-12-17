#+build linux
// Draw-in-place present bookkeeping (draw_linux.odin). The pool
// stale logic has to keep a partial redraw correct with two
// alternating buffers: a slot reports the damage of the frames
// presented since it was last drawn, a present records its damage
// on every other slot, and a cancelled or retired draw forces a
// full redraw instead of a stale frame.
package platform

import "core:testing"

@(test)
test_draw_in_place_stale_bookkeep :: proc(t: ^testing.T) {
	backing := make([]u32, 8 * 4 * FRAME_BUFFERS_PER_POOL)
	defer delete(backing)
	entry := pools_test_entry(backing)
	out: [POOL_STALE_MAX]Rect
	// A never-drawn slot must be fully redrawn.
	_, full := pool_stale_copy(&entry, 0, out[:])
	testing.expect(t, full, "fresh slot asks for a full redraw")
	// Frame 1 presents the whole surface from slot 0: slot 0 is up
	// to date, slot 1 is stale everywhere.
	pool_present_bookkeep_direct(&entry, 0, nil)
	testing.expect(t, !entry.stale_full[0] && entry.stale_n[0] == 0, "presented slot is clean")
	testing.expect(t, entry.stale_full[1], "the other slot is fully stale after a full present")
	testing.expect(t, entry.src_pixels == nil, "a draw-in-place present has no caller buffer identity")
	// Frame 2 presents a small change from slot 1.
	damage := []Rect{{1, 1, 2, 2}}
	pool_present_bookkeep_direct(&entry, 1, damage)
	testing.expect(t, !entry.stale_full[1] && entry.stale_n[1] == 0, "the presenting slot is clean again")
	n, full2 := pool_stale_copy(&entry, 0, out[:])
	testing.expect(t, !full2 && n == 1 && out[0] == Rect{1, 1, 2, 2}, "slot 0 must repaint frame 2's change")
	// Frame 3 repaints that rect plus its own and presents: the
	// change is recorded on slot 1, slot 0 goes clean.
	pool_present_bookkeep_direct(&entry, 0, []Rect{{1, 1, 2, 2}, {5, 3, 1, 1}})
	n2, full3 := pool_stale_copy(&entry, 1, out[:])
	testing.expect(t, !full3 && n2 == 2, "slot 1 must repaint both changed rects")
	testing.expect(t, !entry.stale_full[0] && entry.stale_n[0] == 0, "slot 0 is clean after its present")
	// Caller storage too small: full redraw, never a truncated list.
	small: [1]Rect
	_, full4 := pool_stale_copy(&entry, 1, small[:])
	testing.expect(t, full4, "short stale storage asks for a full redraw")
	_, full5 := pool_stale_copy(&entry, 1, nil)
	testing.expect(t, full5, "no stale storage asks for a full redraw")
	// Overflowing changes merge and then fall back to a full redraw
	// instead of losing a stale rect.
	entry.stale_full[0] = false
	entry.stale_n[0] = 0
	for i in 0..<POOL_STALE_MAX + 4 {
		stale_add(entry.stale[0][:], &entry.stale_n[0], &entry.stale_full[0], Rect{i32(i * 4), 0, 2, 2})
	}
	testing.expect(t, entry.stale_full[0], "stale overflow falls back to a full redraw")
}

@(test)
test_draw_in_place_slot_pixels_and_damage :: proc(t: ^testing.T) {
	backing := make([]u32, 8 * 4 * FRAME_BUFFERS_PER_POOL)
	defer delete(backing)
	for i in 0..<len(backing) {
		backing[i] = 0x11111111
	}
	entry := pools_test_entry(backing)
	count := 8 * 4
	for slot in 0..<FRAME_BUFFERS_PER_POOL {
		pixels := pool_slot_pixels(&entry, slot)
		testing.expect(t, len(pixels) == count, "each slot is one frame")
		testing.expect(t, &pixels[0] == &backing[slot * count], "slot pixels start at the slot's frame")
	}
	w: Linux_Window
	out: [POOL_COPY_RECTS_MAX]Rect
	// Empty damage means the whole surface changed, like present.
	_, full := draw_damage_union(&w, &entry, nil, out[:])
	testing.expect(t, full, "empty damage is a full present")
	// App damage plus the slot's stale rects, both clipped.
	w.draw_stale_n = 1
	w.draw_stale[0] = Rect{6, 2, 4, 4}
	n, full2 := draw_damage_union(&w, &entry, []Rect{{-2, -2, 4, 4}, {100, 100, 4, 4}}, out[:])
	testing.expect(t, !full2 && n == 2, "damage is clipped and unioned with the stale rect")
	testing.expect(t, out[0] == Rect{0, 0, 2, 2}, "clipped app damage")
	testing.expect(t, out[1] == Rect{6, 2, 2, 2}, "clipped stale rect")
	// Damage that clips away with no stale rects left still
	// presents something: the whole surface.
	w.draw_stale_n = 0
	_, full3 := draw_damage_union(&w, &entry, []Rect{{-8, -8, 4, 4}}, out[:])
	testing.expect(t, full3, "fully clipped damage falls back to the full surface")
}

@(test)
test_linux_draw_validation :: proc(t: ^testing.T) {
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	h := Window_Handle(0x0001_0001)
	_, aerr := window_acquire_draw(p, h, {})
	testing.expect(t, aerr == Error(Platform_Error.Bad_Handle), "acquire on a stale handle")
	_, nerr := window_acquire_draw(nil, h, {})
	testing.expect(t, nerr == Error(Platform_Error.Bad_Input), "acquire on a nil platform")
	_, oerr := window_acquire_draw(p, h, {stale = []Rect{{0, 0, -1, 0}}})
	testing.expect(t, oerr == Error(Platform_Error.Bad_Input), "negative stale storage wins over the stale handle")
	testing.expect(t, window_present_draw(p, h, nil) == Error(Platform_Error.Bad_Handle), "present_draw on a stale handle")
	testing.expect(t, window_cancel_draw(p, h) == Error(Platform_Error.Bad_Handle), "cancel_draw on a stale handle")
	testing.expect(t, window_present_draw(nil, h, nil) == Error(Platform_Error.Bad_Input), "present_draw on a nil platform")
}
@(test)
test_draw_present_damage_full_rules :: proc(t: ^testing.T) {
	backing := make([]u32, 8 * 4 * FRAME_BUFFERS_PER_POOL)
	defer delete(backing)
	entry := pools_test_entry(backing)
	w: Linux_Window
	out: [POOL_COPY_RECTS_MAX]Rect
	// A window that never presented has nothing on screen to keep:
	// the whole surface is damaged whatever the app reports.
	_, full := draw_present_damage(&w, &entry, []Rect{{1, 1, 2, 2}}, out[:])
	testing.expect(t, full, "the first present damages the whole surface")
	w.ever_presented = true
	n, full2 := draw_present_damage(&w, &entry, []Rect{{1, 1, 2, 2}}, out[:])
	testing.expect(t, !full2 && n == 1 && out[0] == Rect{1, 1, 2, 2}, "later presents damage what the app reports")
	// The acquire asked for a full redraw (a slot holding no part
	// of the last frame): the app repainted every pixel, so the
	// whole surface is damaged even if it reports one rect.
	w.draw_full = true
	_, full3 := draw_present_damage(&w, &entry, []Rect{{1, 1, 2, 2}}, out[:])
	testing.expect(t, full3, "a full-redraw acquire damages the whole surface")
}

@(test)
test_idle_frame_without_present_does_not_starve_next_frame :: proc(t: ^testing.T) {
	b := new(Linux_Backend, context.allocator)
	defer free(b, context.allocator)
	backing := make([]u32, 8 * 4 * FRAME_BUFFERS_PER_POOL)
	defer delete(backing)
	w := &b.windows[0]
	w.occupied = true
	w.handle = Window_Handle(1)
	w.configured = true
	w.ever_presented = true
	w.callback_ready = true
	w.frame_wanted = true
	w.current_idx = 0
	w.pools[0] = pools_test_entry(backing)
	w.pools[0].id = 1
	w.pools[0].slot_free[0] = true

	// First Frame delivered while ready; no duplicate queued in the same batch.
	testing.expect_value(t, synthesize_frames(b), 1)
	testing.expect(t, !w.frame_wanted, "frame_wanted cleared on queue")
	w.frame_wanted = true
	testing.expect_value(t, synthesize_frames(b), 0)
	_, popped := queue_pop(b)
	testing.expect(t, popped, "popped first Frame")

	// Idle/cancelled frame (no commit, no wl_surface.frame callback sent):
	// the next request must still deliver a Frame instead of deadlocking.
	testing.expect_value(t, synthesize_frames(b), 1)
	_, popped2 := queue_pop(b)
	testing.expect(t, popped2, "popped second Frame after idle frame")

	// Mid-draw acquire blocks another Frame until presented or cancelled.
	w.draw_active = true
	w.frame_wanted = true
	testing.expect_value(t, synthesize_frames(b), 0)
	w.draw_active = false

	// Actual commit (send_frame_and_commit) clears callback_ready until done.
	w.callback_ready = false
	w.frame_pending = true
	testing.expect_value(t, synthesize_frames(b), 0)

	// Compositor wl_callback.done restores callback_ready and unlocks Frame.
	w.callback_ready = true
	w.frame_pending = false
	testing.expect_value(t, synthesize_frames(b), 1)
}