#+build linux
// PF2 partial present copies: per-slot stale tracking makes
// the effective copy set exactly caller damage union the
// slot's stale rects, a fresh slot copies in full, and a new
// source buffer identity invalidates every slot.
package platform

import "core:testing"

pools_test_entry :: proc(backing: []u32) -> Pool_Entry {
	entry: Pool_Entry
	entry.pixels = rawptr(&backing[0])
	entry.pixel_width = 8
	entry.pixel_height = 4
	entry.pixel_bytes = uint(len(backing) * 4)
	entry.slot_free = {true, true}
	entry.src_pixels = nil
	entry.stale_full = {true, true}
	entry.stale_n = {}
	return entry
}

@(test)
test_pool_stale_bookkeep_and_effective :: proc(t: ^testing.T) {
	backing := make([]u32, 8 * 4 * FRAME_BUFFERS_PER_POOL)
	defer delete(backing)
	src := make([]u32, 8 * 4)
	defer delete(src)
	for i in 0..<len(src) {
		src[i] = 0xff000000 + u32(i)
	}
	buf := Pixel_Buffer{pixels = src, width = 8, height = 4, stride = 8}
	entry := pools_test_entry(backing)
	out: [POOL_COPY_RECTS_MAX]Rect
	// Fresh slots are fully stale: full copy.
	_, full := pool_effective_rects(&entry, 0, buf, []Rect{{1, 1, 2, 2}}, out[:])
	testing.expect(t, full, "fresh slot forces a full copy")
	// Frame 1 into slot 0 (full damage): slot 1 goes fully stale.
	copy_into_pool(&entry, 0, buf)
	pool_present_bookkeep(&entry, 0, buf, nil)
	testing.expect(t, !entry.stale_full[0] && entry.stale_full[1], "full present leaves the other slot fully stale")
	testing.expect(t, pool_src_matches(&entry, buf), "source identity recorded")
	// Frame 2 into slot 1 also needs a full copy.
	_, full = pool_effective_rects(&entry, 1, buf, []Rect{{1, 1, 2, 2}}, out[:])
	testing.expect(t, full, "never-filled slot forces a full copy")
	copy_into_pool(&entry, 1, buf)
	pool_present_bookkeep(&entry, 1, buf, []Rect{{1, 1, 2, 2}})
	testing.expect(t, entry.stale_n[0] == 1 && entry.stale[0][0] == Rect{1, 1, 2, 2}, "change recorded stale on slot 0")
	// Frame 3 into slot 0: copy frame-3 damage plus frame-2 stale.
	src[1 * 8 + 1] = 0xaaaaaaaa
	src[3 * 8 + 5] = 0xbbbbbbbb
	n, full3 := pool_effective_rects(&entry, 0, buf, []Rect{{5, 3, 1, 1}}, out[:])
	testing.expect(t, !full3 && n == 2, "effective rects are damage plus stale")
	copy_rect_into_pool(&entry, 0, buf, out[0]) // {5,3,1,1}
	copy_rect_into_pool(&entry, 0, buf, out[1]) // stale {1,1,2,2}
	pool_present_bookkeep(&entry, 0, buf, []Rect{{5, 3, 1, 1}})
	testing.expect(t, entry.stale_n[0] == 0 && !entry.stale_full[0], "presented slot is clean")
	testing.expect(t, entry.stale_n[1] == 1 && entry.stale[1][0] == Rect{5, 3, 1, 1}, "frame-3 change stale on slot 1")
	// Slot 0 now matches the source everywhere.
	dst := ([^]u32)(entry.pixels)[:8 * 4]
	same := true
	for i in 0..<len(src) {
		if dst[i] != src[i] {
			same = false
		}
	}
	testing.expect(t, same, "partial copies converge the slot to the source")
	// A different source buffer invalidates both slots.
	src2 := make([]u32, 8 * 4)
	defer delete(src2)
	buf2 := Pixel_Buffer{pixels = src2, width = 8, height = 4, stride = 8}
	_, full4 := pool_effective_rects(&entry, 0, buf2, []Rect{{0, 0, 1, 1}}, out[:])
	testing.expect(t, full4, "new source buffer forces a full copy")
	copy_into_pool(&entry, 0, buf2)
	pool_present_bookkeep(&entry, 0, buf2, []Rect{{0, 0, 1, 1}})
	testing.expect(t, entry.stale_full[1], "other slot fully stale after source switch")
	// Empty damage always means full.
	_, full5 := pool_effective_rects(&entry, 0, buf2, nil, out[:])
	testing.expect(t, full5, "empty damage forces a full copy")
}

@(test)
test_pool_stale_overflow_goes_full :: proc(t: ^testing.T) {
	list: [POOL_STALE_MAX]Rect
	n := 0
	full := false
	for i in 0..<POOL_STALE_MAX + 4 {
		stale_add(list[:], &n, &full, Rect{i32(i * 4), 0, 2, 2})
	}
	testing.expect(t, full, "stale overflow marks the slot fully stale")
	// Contained and overlapping rects merge instead of growing.
	list2: [POOL_STALE_MAX]Rect
	n2 := 0
	full2 := false
	stale_add(list2[:], &n2, &full2, Rect{0, 0, 6, 6})
	stale_add(list2[:], &n2, &full2, Rect{2, 2, 2, 2})
	testing.expect(t, n2 == 1 && !full2, "contained rect merges away")
	stale_add(list2[:], &n2, &full2, Rect{5, 0, 6, 6})
	testing.expect(t, n2 == 1 && list2[0] == Rect{0, 0, 11, 6} && !full2, "overlapping rects merge to the bbox")
}

@(test)
test_pool_copy_rect_only_touches_rect :: proc(t: ^testing.T) {
	backing := make([]u32, 8 * 4 * FRAME_BUFFERS_PER_POOL)
	defer delete(backing)
	src := make([]u32, 8 * 4)
	defer delete(src)
	for i in 0..<len(backing) {
		backing[i] = 0x11111111
	}
	for i in 0..<len(src) {
		src[i] = 0x22222222
	}
	// Strided source (stride 10 over an 8-wide buffer copy is
	// invalid by contract; use an exact-stride buffer here and
	// exercise row honouring via a wider stride allocation).
	wide := make([]u32, 10 * 4)
	defer delete(wide)
	for i in 0..<len(wide) {
		wide[i] = 0x33333333 + u32(i)
	}
	buf := Pixel_Buffer{pixels = wide, width = 8, height = 4, stride = 10}
	entry := pools_test_entry(backing)
	copy_rect_into_pool(&entry, 1, buf, Rect{2, 1, 3, 2})
	dst_all := ([^]u32)(entry.pixels)[:8 * 4 * FRAME_BUFFERS_PER_POOL]
	base := 8 * 4
	ok := dst_all[base + 1 * 8 + 2] == wide[1*10+2] && dst_all[base + 2*8 + 4] == wide[2*10+4]
	untouched := dst_all[0] == 0x11111111 && dst_all[base + 1*8 + 1] == 0x11111111 && dst_all[base + 3*8 + 2] == 0x11111111
	testing.expect(t, ok, "rect rows copied with source stride")
	testing.expect(t, untouched, "pixels outside the rect untouched")
	_ = src
}
