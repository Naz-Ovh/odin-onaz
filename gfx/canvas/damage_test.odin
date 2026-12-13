#+build !js
package canvas

import "core:testing"

@(private)
make_damage :: proc(t: ^testing.T, storage: []Rect, width, height: i32) -> Damage {
	d: Damage
	testing.expect_value(t, damage_init(&d, storage, width, height), Damage_Error.None)
	return d
}

// oracle_check is the independent reference: it marks dirty pixels by
// brute force from the raw inputs (never via rect_clip), then checks
// the damage rects cover every dirty pixel, paint no pixel twice,
// and stay inside the surface.
@(private)
oracle_check :: proc(t: ^testing.T, d: ^Damage, inputs: []Rect, width, height: i32) {
	counts := make([]int, int(width) * int(height), context.temp_allocator)
	for r in damage_rects(d) {
		in_bounds := r.w > 0 && r.h > 0 && r.x >= 0 && r.y >= 0 &&
			i64(r.x) + i64(r.w) <= i64(width) && i64(r.y) + i64(r.h) <= i64(height)
		testing.expect(t, in_bounds, "damage rect outside surface")
		for yy in int(r.y) ..< int(r.y) + int(r.h) {
			for xx in int(r.x) ..< int(r.x) + int(r.w) {
				counts[yy * int(width) + xx] += 1
			}
		}
	}
	for py in 0 ..< height {
		for px in 0 ..< width {
			dirty := false
			for r in inputs {
				if r.w > 0 && r.h > 0 &&
					i64(px) >= i64(r.x) && i64(px) < i64(r.x) + i64(r.w) &&
					i64(py) >= i64(r.y) && i64(py) < i64(r.y) + i64(r.h) {
					dirty = true
					break
				}
			}
			idx := int(py) * int(width) + int(px)
			testing.expect(t, counts[idx] <= 1, "pixel painted twice")
			if dirty {
				testing.expect(t, counts[idx] >= 1, "dirty pixel missed")
			}
		}
	}
}

@(private)
check_clip :: proc(t: ^testing.T, r: Rect, width, height: i32, want: Rect, want_ok: bool) {
	got, ok := rect_clip(r, width, height)
	testing.expect_value(t, ok, want_ok)
	testing.expect_value(t, got, want)
}

@(test)
test_rect_clip :: proc(t: ^testing.T) {
	check_clip(t, {1, 1, 2, 2}, 8, 6, {1, 1, 2, 2}, true)
	check_clip(t, {-2, -1, 4, 3}, 8, 6, {0, 0, 2, 2}, true)
	check_clip(t, {6, 4, 5, 5}, 8, 6, {6, 4, 2, 2}, true)
	check_clip(t, {0, 0, 100, 100}, 8, 6, {0, 0, 8, 6}, true)
	check_clip(t, {8, 0, 2, 2}, 8, 6, {}, false)
	check_clip(t, {-5, 0, 2, 2}, 8, 6, {}, false)
	check_clip(t, {0, 6, 2, 2}, 8, 6, {}, false)
	check_clip(t, {0, -5, 2, 2}, 8, 6, {}, false)
	check_clip(t, {1, 1, 0, 2}, 8, 6, {}, false)
	check_clip(t, {1, 1, 2, -1}, 8, 6, {}, false)
	check_clip(t, {1, 1, 2, 2}, 0, 6, {}, false)
	check_clip(t, {1, 1, 2, 2}, 8, -1, {}, false)
	// i64 edge math: x+w must not wrap when x is near MAX_I32.
	check_clip(t, {max(i32) - 5, 0, 10, 2}, max(i32), 6, {max(i32) - 5, 0, 5, 2}, true)
	check_clip(t, {0, max(i32) - 1, 2, 10}, 8, max(i32), {0, max(i32) - 1, 2, 1}, true)
	check_clip(t, {min(i32), min(i32), max(i32), max(i32)}, 8, 6, {}, false)
	check_clip(t, {0, 0, max(i32), max(i32)}, 8, 6, {0, 0, 8, 6}, true)
}

@(test)
test_init_and_zero_damage :: proc(t: ^testing.T) {
	d: Damage
	testing.expect_value(t, damage_add(&d, {0, 0, 1, 1}), Damage_Error.Not_Initialized)
	testing.expect_value(t, damage_reset(&d), Damage_Error.Not_Initialized)
	testing.expect(t, damage_is_empty(&d), "zero damage is empty")
	testing.expect(t, !damage_full(&d), "zero damage is not full")
	testing.expect_value(t, len(damage_rects(&d)), 0)
	testing.expect_value(t, damage_add(nil, {0, 0, 1, 1}), Damage_Error.Bad_Input)
	testing.expect_value(t, damage_reset(nil), Damage_Error.Bad_Input)

	storage := make([]Rect, 2, context.temp_allocator)
	bad: Damage
	testing.expect_value(t, damage_init(&bad, storage, 0, 6), Damage_Error.Bad_Input)
	testing.expect_value(t, damage_init(&bad, storage, 8, -1), Damage_Error.Bad_Input)
	testing.expect_value(t, damage_init(&bad, nil, 8, 6), Damage_Error.Bad_Input)
	testing.expect_value(t, damage_init(nil, storage, 8, 6), Damage_Error.Bad_Input)
	testing.expect_value(t, damage_add(&bad, {0, 0, 1, 1}), Damage_Error.Not_Initialized)

	live := make_damage(t, storage, 8, 6)
	testing.expect_value(t, damage_add(&live, {1, 1, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_init(&live, storage, 8, 6), Damage_Error.Bad_Input)
	testing.expect_value(t, len(damage_rects(&live)), 1)
}

@(test)
test_add_clips_and_ignores_empty :: proc(t: ^testing.T) {
	storage := make([]Rect, 4, context.temp_allocator)
	d := make_damage(t, storage, 8, 6)
	testing.expect_value(t, damage_add(&d, {100, 100, 3, 3}), Damage_Error.None)
	testing.expect_value(t, damage_add(&d, {1, 1, 0, 3}), Damage_Error.None)
	testing.expect_value(t, damage_add(&d, {1, 1, -2, 3}), Damage_Error.None)
	testing.expect(t, damage_is_empty(&d), "empty adds store nothing")
	testing.expect_value(t, damage_add(&d, {-2, -2, 5, 5}), Damage_Error.None)
	rects := damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0], Rect{0, 0, 3, 3})
	oracle_check(t, &d, []Rect{{100, 100, 3, 3}, {1, 1, 0, 3}, {1, 1, -2, 3}, {-2, -2, 5, 5}}, 8, 6)
}

@(test)
test_overlap_merges_to_bounding_box :: proc(t: ^testing.T) {
	storage := make([]Rect, 4, context.temp_allocator)
	d := make_damage(t, storage, 16, 16)
	testing.expect_value(t, damage_add(&d, {0, 0, 4, 4}), Damage_Error.None)
	testing.expect_value(t, damage_add(&d, {2, 2, 4, 4}), Damage_Error.None)
	rects := damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0], Rect{0, 0, 6, 6})
	// Re-adding a contained rect changes nothing (no duplicate paint).
	testing.expect_value(t, damage_add(&d, {1, 1, 2, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&d)), 1)
	oracle_check(t, &d, []Rect{{0, 0, 4, 4}, {2, 2, 4, 4}, {1, 1, 2, 2}}, 16, 16)
}

@(test)
test_exact_touch_merges_corner_and_partial_do_not :: proc(t: ^testing.T) {
	storage := make([]Rect, 4, context.temp_allocator)

	side := make_damage(t, storage, 16, 16)
	testing.expect_value(t, damage_add(&side, {0, 0, 2, 3}), Damage_Error.None)
	testing.expect_value(t, damage_add(&side, {2, 0, 3, 3}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&side)), 1)
	testing.expect_value(t, damage_rects(&side)[0], Rect{0, 0, 5, 3})

	stacked := make_damage(t, storage, 16, 16)
	testing.expect_value(t, damage_add(&stacked, {0, 0, 3, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&stacked, {0, 2, 3, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&stacked)), 1)
	testing.expect_value(t, damage_rects(&stacked)[0], Rect{0, 0, 3, 4})

	corner := make_damage(t, storage, 16, 16)
	testing.expect_value(t, damage_add(&corner, {0, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&corner, {2, 2, 2, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&corner)), 2)
	oracle_check(t, &corner, []Rect{{0, 0, 2, 2}, {2, 2, 2, 2}}, 16, 16)

	partial := make_damage(t, storage, 16, 16)
	testing.expect_value(t, damage_add(&partial, {0, 0, 2, 4}), Damage_Error.None)
	testing.expect_value(t, damage_add(&partial, {2, 1, 2, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&partial)), 2)
	oracle_check(t, &partial, []Rect{{0, 0, 2, 4}, {2, 1, 2, 2}}, 16, 16)
}

@(test)
test_transitive_merges :: proc(t: ^testing.T) {
	storage := make([]Rect, 4, context.temp_allocator)

	bridge := make_damage(t, storage, 16, 16)
	testing.expect_value(t, damage_add(&bridge, {0, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&bridge, {4, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&bridge)), 2)
	testing.expect_value(t, damage_add(&bridge, {1, 0, 4, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&bridge)), 1)
	testing.expect_value(t, damage_rects(&bridge)[0], Rect{0, 0, 6, 2})

	exact := make_damage(t, storage, 16, 16)
	testing.expect_value(t, damage_add(&exact, {0, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&exact, {4, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&exact, {2, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&exact)), 1)
	testing.expect_value(t, damage_rects(&exact)[0], Rect{0, 0, 6, 2})
}

@(test)
test_capacity_fallback_is_full_surface :: proc(t: ^testing.T) {
	storage := make([]Rect, 2, context.temp_allocator)
	d := make_damage(t, storage, 10, 10)
	testing.expect_value(t, damage_add(&d, {0, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&d, {4, 4, 2, 2}), Damage_Error.None)
	testing.expect(t, !damage_full(&d), "exactly at capacity is not full")
	testing.expect_value(t, damage_add(&d, {8, 0, 1, 1}), Damage_Error.None)
	testing.expect(t, damage_full(&d), "overflow falls back to full surface")
	rects := damage_rects(&d)
	testing.expect_value(t, len(rects), 1)
	testing.expect_value(t, rects[0], Rect{0, 0, 10, 10})
	testing.expect_value(t, damage_add(&d, {1, 1, 1, 1}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&d)), 1)
	oracle_check(t, &d, []Rect{{0, 0, 2, 2}, {4, 4, 2, 2}, {8, 0, 1, 1}, {1, 1, 1, 1}}, 10, 10)

	testing.expect_value(t, damage_reset(&d), Damage_Error.None)
	testing.expect(t, damage_is_empty(&d), "reset clears fallback")
	testing.expect(t, !damage_full(&d), "reset clears full")
	testing.expect_value(t, damage_add(&d, {3, 3, 2, 2}), Damage_Error.None)
	testing.expect_value(t, len(damage_rects(&d)), 1)
}

@(test)
test_merge_at_capacity_never_falls_back :: proc(t: ^testing.T) {
	storage := make([]Rect, 1, context.temp_allocator)

	overlap := make_damage(t, storage, 10, 10)
	testing.expect_value(t, damage_add(&overlap, {0, 0, 3, 3}), Damage_Error.None)
	testing.expect_value(t, damage_add(&overlap, {2, 0, 3, 3}), Damage_Error.None)
	testing.expect(t, !damage_full(&overlap), "overlap merge fits capacity 1")
	testing.expect_value(t, damage_rects(&overlap)[0], Rect{0, 0, 5, 3})

	exact := make_damage(t, storage, 10, 10)
	testing.expect_value(t, damage_add(&exact, {0, 0, 3, 3}), Damage_Error.None)
	testing.expect_value(t, damage_add(&exact, {3, 0, 2, 3}), Damage_Error.None)
	testing.expect(t, !damage_full(&exact), "exact-touch merge fits capacity 1")
	testing.expect_value(t, damage_rects(&exact)[0], Rect{0, 0, 5, 3})

	disjoint := make_damage(t, storage, 10, 10)
	testing.expect_value(t, damage_add(&disjoint, {0, 0, 2, 2}), Damage_Error.None)
	testing.expect_value(t, damage_add(&disjoint, {5, 5, 2, 2}), Damage_Error.None)
	testing.expect(t, damage_full(&disjoint), "second disjoint rect overflows capacity 1")
}

@(private)
lcg_next :: proc(state: ^u32) -> u32 {
	state^ = state^ * 1664525 + 1013904223
	return state^ >> 8
}

@(private)
lcg_range :: proc(state: ^u32, lo, span: i32) -> i32 {
	return lo + i32(lcg_next(state) % u32(span))
}

// Deterministic pseudo-random sequences checked against the oracle
// after every batch, at several capacities including the fallback.
@(test)
test_oracle_deterministic_sequences :: proc(t: ^testing.T) {
	caps := []int{1, 2, 3, 8}
	for cap in caps {
		storage := make([]Rect, cap, context.temp_allocator)
		d := make_damage(t, storage, 13, 11)
		state: u32 = 0x1234_5678 + u32(cap) * 977
		inputs: [48]Rect
		for i in 0 ..< len(inputs) {
			inputs[i] = {
				lcg_range(&state, -4, 20),
				lcg_range(&state, -4, 18),
				lcg_range(&state, -2, 10),
				lcg_range(&state, -2, 10),
			}
			testing.expect_value(t, damage_add(&d, inputs[i]), Damage_Error.None)
			if (i + 1) % 16 == 0 {
				oracle_check(t, &d, inputs[:i + 1], 13, 11)
			}
		}
		oracle_check(t, &d, inputs[:], 13, 11)
	}
}
