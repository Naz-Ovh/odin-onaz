// Tests for Scaled_Image_Cache and 1:1 rounded/unrounded fast paths.
#+build !js
#+private
package canvas

import "core:mem"
import "core:testing"

@(test)
test_scaled_cache_matches_uncached :: proc(t: ^testing.T) {
	state: u32 = 0x13579bdf
	cache: Scaled_Image_Cache
	scaled_cache_init(&cache)
	defer scaled_cache_destroy(&cache)
	for iter in 0 ..< 40 {
		w := i32(span_rng_next(&state) % 48) + 8
		h := i32(span_rng_next(&state) % 48) + 8
		stride := w + i32(span_rng_next(&state) % 5)
		pa := make([]u32, int(stride) * int(h))
		defer delete(pa)
		pb := make([]u32, len(pa))
		defer delete(pb)
		for i in 0 ..< len(pa) {
			p := span_rng_next(&state)
			pa[i], pb[i] = p, p
		}
		ca := canvas_make(pa, w, h, stride)
		cb := canvas_make(pb, w, h, stride)
		clip := Rect{
			i32(span_rng_next(&state) % 12) - 3,
			i32(span_rng_next(&state) % 12) - 3,
			w + 4,
			h + 4,
		}
		set_clip(&ca, clip)
		set_clip(&cb, clip)
		sw := i32(span_rng_next(&state) % 24) + 2
		sh := i32(span_rng_next(&state) % 24) + 2
		sstride := sw + i32(span_rng_next(&state) % 4)
		src := make([]u32, int(sstride) * int(sh))
		defer delete(src)
		blit_ref_fill_src(src, &state, iter % 3)
		dst := Rect{
			i32(span_rng_next(&state) % 12) - 3,
			i32(span_rng_next(&state) % 12) - 3,
			i32(span_rng_next(&state) % 36) + 4,
			i32(span_rng_next(&state) % 36) + 4,
		}
		src_rect := Rect{
			i32(span_rng_next(&state) % 4) - 1,
			i32(span_rng_next(&state) % 4) - 1,
			sw + 2,
			sh + 2,
		}
		mode := Sample_Mode.Bilinear if iter & 1 == 0 else .Nearest
		if iter % 7 == 0 {
			canvas_set_global_alpha(&ca, 140)
			canvas_set_global_alpha(&cb, 140)
			canvas_set_blend_mode(&ca, .Screen)
			canvas_set_blend_mode(&cb, .Screen)
		}
		if iter % 2 == 0 {
			blit_scaled_cached(&cache, &ca, dst, u64(iter + 1), 1, src, sw, sh, sstride, src_rect, mode)
			blit_scaled(&cb, dst, src, sw, sh, sstride, src_rect, mode)
		} else {
			radii := Corner_Radii{
				i32(span_rng_next(&state) % 12) - 1,
				i32(span_rng_next(&state) % 12) - 1,
				i32(span_rng_next(&state) % 12) - 1,
				i32(span_rng_next(&state) % 12) - 1,
			}
			if iter % 5 == 0 {
				radii = corners_all(28)
			}
			blit_scaled_rounded_cached(&cache, &ca, dst, radii, u64(iter + 1), 1, src, sw, sh, sstride, src_rect, mode)
			blit_scaled_rounded(&cb, dst, radii, src, sw, sh, sstride, src_rect, mode)
		}
		span_check_same(t, pa, pb, "scaled cache matches uncached")
	}
}

@(test)
test_scaled_cache_shared_rounded_and_version :: proc(t: ^testing.T) {
	src := [4]u32{0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff}
	dst_a: [64]u32
	dst_b: [64]u32
	ca := canvas_make(dst_a[:], 8, 8, 8)
	cb := canvas_make(dst_b[:], 8, 8, 8)
	cache: Scaled_Image_Cache
	scaled_cache_init(&cache)
	defer scaled_cache_destroy(&cache)
	blit_scaled_cached(&cache, &ca, {0, 0, 8, 8}, 42, 1, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	blit_scaled_rounded_cached(&cache, &cb, {0, 0, 8, 8}, corners_all(3), 42, 1, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	testing.expect_value(t, cache.count, 1)
	// Bump version after mutating source pixels; must miss and draw new pixels.
	src = {0xff112233, 0xff445566, 0xff778899, 0xffaabbcc}
	clear(&ca, 0)
	clear(&cb, 0)
	blit_scaled_cached(&cache, &ca, {0, 0, 8, 8}, 42, 2, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	blit_scaled(&cb, {0, 0, 8, 8}, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	testing.expect_value(t, cache.count, 2)
	span_check_same(t, dst_a[:], dst_b[:], "scaled cache version bump")
	// Verify zero allocations on cache hits.
	original := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, original)
	context.allocator = mem.tracking_allocator(&track)
	blit_scaled_cached(&cache, &ca, {0, 0, 8, 8}, 42, 2, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	blit_scaled_rounded_cached(&cache, &cb, {0, 0, 8, 8}, corners_all(2), 42, 2, src[:], 2, 2, 2, {0, 0, 2, 2}, .Bilinear)
	context.allocator = original
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
}

@(test)
test_scaled_cache_eviction_bytes_and_entries :: proc(t: ^testing.T) {
	src := [4]u32{0xffff0000, 0xff00ff00, 0xff0000ff, 0xffffffff}
	pixels: [64]u32
	c := canvas_make(pixels[:], 8, 8, 8)
	// Budget fits exactly 2 entries of 4x4 (64 bytes each).
	byte_cache: Scaled_Image_Cache
	scaled_cache_init(&byte_cache, 128)
	defer scaled_cache_destroy(&byte_cache)
	blit_scaled_cached(&byte_cache, &c, {0, 0, 4, 4}, 1, 1, src[:], 2, 2, 2, {0, 0, 2, 2}, .Nearest)
	blit_scaled_cached(&byte_cache, &c, {0, 0, 4, 4}, 2, 1, src[:], 2, 2, 2, {0, 0, 2, 2}, .Nearest)
	testing.expect_value(t, byte_cache.count, 2)
	testing.expect_value(t, byte_cache.used_bytes, 128)
	// Touch entry 1 so entry 2 becomes LRU and gets evicted by entry 3.
	blit_scaled_cached(&byte_cache, &c, {0, 0, 4, 4}, 1, 1, src[:], 2, 2, 2, {0, 0, 2, 2}, .Nearest)
	blit_scaled_cached(&byte_cache, &c, {0, 0, 4, 4}, 3, 1, src[:], 2, 2, 2, {0, 0, 2, 2}, .Nearest)
	testing.expect_value(t, byte_cache.count, 2)
	testing.expect_value(t, byte_cache.used_bytes, 128)
	found_1 := false
	found_2 := false
	found_3 := false
	for entry in byte_cache.entries {
		if !entry.valid {
			continue
		}
		if entry.key.src_id == 1 { found_1 = true }
		if entry.key.src_id == 2 { found_2 = true }
		if entry.key.src_id == 3 { found_3 = true }
	}
	testing.expect(t, found_1 && !found_2 && found_3, "expected LRU entry 2 evicted")
	// Entry count cap: SCALED_CACHE_MAX_ENTRIES.
	cap_cache: Scaled_Image_Cache
	scaled_cache_init(&cap_cache, 1024 * 1024)
	defer scaled_cache_destroy(&cap_cache)
	for id in u64(1) ..= SCALED_CACHE_MAX_ENTRIES + 12 {
		blit_scaled_cached(&cap_cache, &c, {0, 0, 4, 4}, id, 1, src[:], 2, 2, 2, {0, 0, 2, 2}, .Nearest)
	}
	testing.expect_value(t, cap_cache.count, SCALED_CACHE_MAX_ENTRIES)
	// Clear frees entries and resets usage while preserving config.
	scaled_cache_clear(&cap_cache)
	testing.expect_value(t, cap_cache.count, 0)
	testing.expect_value(t, cap_cache.used_bytes, 0)
	testing.expect_value(t, cap_cache.max_bytes, 1024 * 1024)
}

@(test)
test_blit_scaled_1to1_and_cache_edge_cases :: proc(t: ^testing.T) {
	state: u32 = 0xfeedface
	// 1:1 rounded blit (uses corner_fill_row) matches reference bit-for-bit.
	w, h: i32 = 40, 40
	pa := make([]u32, int(w * h))
	defer delete(pa)
	pb := make([]u32, len(pa))
	defer delete(pb)
	src := make([]u32, int(w * h))
	defer delete(src)
	for i in 0 ..< len(pa) {
		p := span_rng_next(&state)
		pa[i], pb[i] = p, p
	}
	blit_ref_fill_src(src, &state, 2)
	ca := canvas_make(pa, w, h, w)
	cb := canvas_make(pb, w, h, w)
	for rad in ([4]i32{4, 12, 24, 28}) {
		for mode in ([2]Sample_Mode{.Nearest, .Bilinear}) {
			blit_scaled_rounded(&ca, {3, 4, 32, 30}, corners_all(rad), src, w, h, w, {2, 1, 32, 30}, mode)
			blit_ref_impl(&cb, {3, 4, 32, 30}, corners_all(rad), true, src, w, h, w, {2, 1, 32, 30}, mode)
			span_check_same(t, pa, pb, "1:1 rounded fast path")
		}
	}
	// 1:1 blit bypasses cache allocation.
	cache: Scaled_Image_Cache
	scaled_cache_init(&cache)
	defer scaled_cache_destroy(&cache)
	blit_scaled_cached(&cache, &ca, {0, 0, w, h}, 99, 1, src, w, h, w, {0, 0, w, h}, .Bilinear)
	testing.expect_value(t, cache.count, 0)
	// Nil/zero cache falls back cleanly.
	blit_scaled_cached(nil, &ca, {0, 0, 20, 20}, 1, 1, src, w, h, w, {0, 0, 10, 10}, .Bilinear)
	zero_cache: Scaled_Image_Cache
	blit_scaled_cached(&zero_cache, &ca, {0, 0, 20, 20}, 1, 1, src, w, h, w, {0, 0, 10, 10}, .Bilinear)
	// Overlap bypass preserves exact legacy propagation.
	ba: [256]u32
	bb: [256]u32
	for i in 0 ..< len(ba) {
		ba[i] = span_rng_next(&state)
		bb[i] = ba[i]
	}
	oa := canvas_make(ba[:], 16, 16, 16)
	ob := canvas_make(bb[:], 16, 16, 16)
	blit_scaled_cached(&cache, &oa, {0, 0, 12, 8}, 7, 1, ba[4:][:128], 16, 8, 16, {0, 0, 8, 4}, .Bilinear)
	blit_ref_impl(&ob, {0, 0, 12, 8}, {}, false, bb[4:][:128], 16, 8, 16, {0, 0, 8, 4}, .Bilinear)
	span_check_same(t, ba[:], bb[:], "scaled cache overlap bypass")
}
