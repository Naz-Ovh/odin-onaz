// Bounded damage accumulation for partial redraw, for onaz:gfx/canvas.
//
// The surface is caller-owned (a pixel buffer in the backend); this
// package only tracks which rectangles are dirty. The caller supplies
// rect storage, so there is no allocation, no global state and no OS
// code here. Capacity is a hard bound: adds never grow storage.
//
// Coverage guarantee (conservative): the stored rects always cover
// every clipped pixel ever added since the last reset, and stored
// rects are pairwise pixel-disjoint, so painting each stored rect
// once never paints a pixel twice and never misses a dirty pixel.
// Overdraw beyond the exact dirty set comes only from two sources,
// both acceptable by design: overlapping rects merge to their
// bounding box (clean pixels inside the box are repainted), and the
// capacity fallback below (whole surface repainted). Touching rects
// merge only when their union is itself a rectangle, which adds no
// overdraw; corner touches and partial edge touches stay separate.
package canvas

// Rect is the shared half-open pixel rectangle from canvas.odin:
// [x, x+w) by [y, y+h); w <= 0 or h <= 0 describes an empty rect.

// Damage_Error is the complete failure vocabulary of this file.
Damage_Error :: enum {
	None,
	Bad_Input,
	Not_Initialized,
}

// Damage accumulates clipped dirty rects for one surface.
//
// The zero value is valid but unusable: damage_add reports
// Not_Initialized until damage_init binds caller storage and the
// surface size. rects is the caller storage itself (never grown);
// count entries at the front are live. full means capacity ran out
// and rects[0] is the whole surface: repaint everything.
Damage :: struct {
	rects:       []Rect,
	count:       int,
	width:       i32,
	height:      i32,
	full:        bool,
	initialized: bool,
}

// rect_clip intersects r with the surface [0,width) by [0,height).
// All edge math is i64, so x+w and y+h cannot overflow for any i32
// input (including x near MAX_I32 with a large w). An empty or
// fully-outside rect returns the zero rect and false. The result,
// when ok, always lies inside the surface.
rect_clip :: proc(r: Rect, width, height: i32) -> (Rect, bool) {
	if width <= 0 || height <= 0 || r.w <= 0 || r.h <= 0 {
		return {}, false
	}
	x0 := max(i64(0), i64(r.x))
	y0 := max(i64(0), i64(r.y))
	x1 := min(i64(width), i64(r.x) + i64(r.w))
	y1 := min(i64(height), i64(r.y) + i64(r.h))
	if x1 <= x0 || y1 <= y0 {
		return {}, false
	}
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}, true
}

@(private)
rects_overlap :: proc(a, b: Rect) -> bool {
	ox0 := max(i64(a.x), i64(b.x))
	oy0 := max(i64(a.y), i64(b.y))
	ox1 := min(i64(a.x) + i64(a.w), i64(b.x) + i64(b.w))
	oy1 := min(i64(a.y) + i64(a.h), i64(b.y) + i64(b.h))
	return ox1 > ox0 && oy1 > oy0
}

// rects_exact_touch_union reports whether a and b share a full edge
// (same y/h side by side, or same x/w stacked), so their union is a
// rectangle. Corner touches (a single shared point) and partial edge
// touches return false: merging those would repaint clean pixels.
@(private)
rects_exact_touch_union :: proc(a, b: Rect) -> bool {
	side_by_side := a.y == b.y && a.h == b.h &&
		(i64(a.x) + i64(a.w) == i64(b.x) || i64(b.x) + i64(b.w) == i64(a.x))
	stacked := a.x == b.x && a.w == b.w &&
		(i64(a.y) + i64(a.h) == i64(b.y) || i64(b.y) + i64(b.h) == i64(a.y))
	return side_by_side || stacked
}

// rect_bbox is the smallest rect containing both inputs. Callers
// only pass clipped (in-surface) rects, so the result is in-surface
// too and every cast back to i32 is exact.
@(private)
rect_bbox :: proc(a, b: Rect) -> Rect {
	x0 := min(i64(a.x), i64(b.x))
	y0 := min(i64(a.y), i64(b.y))
	x1 := max(i64(a.x) + i64(a.w), i64(b.x) + i64(b.w))
	y1 := max(i64(a.y) + i64(a.h), i64(b.y) + i64(b.h))
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
}

// damage_init binds caller storage and the surface size. Storage
// must be non-empty; width/height must be positive. Re-init of a
// live Damage is Bad_Input (discard it and storage wholesale to
// start over, as in onaz:platform); a failed init changes nothing.
@(require_results)
damage_init :: proc(d: ^Damage, storage: []Rect, width, height: i32) -> Damage_Error {
	if d == nil || len(storage) == 0 || width <= 0 || height <= 0 {
		return .Bad_Input
	}
	if d.initialized {
		return .Bad_Input
	}
	for &r in storage {
		r = {}
	}
	d.rects = storage
	d.count = 0
	d.width = width
	d.height = height
	d.full = false
	d.initialized = true
	return .None
}

// damage_reset drops all accumulated damage, keeping storage and
// surface size, so the Damage is ready for the next frame.
@(require_results)
damage_reset :: proc(d: ^Damage) -> Damage_Error {
	if d == nil {
		return .Bad_Input
	}
	if !d.initialized {
		return .Not_Initialized
	}
	d.count = 0
	d.full = false
	return .None
}

// damage_is_empty reports whether there is nothing to repaint.
// An uninitialized Damage counts as empty.
damage_is_empty :: proc(d: ^Damage) -> bool {
	return d == nil || !d.initialized || d.count == 0
}

// damage_full reports the capacity fallback: rects[0] is the whole
// surface and the caller must repaint everything.
damage_full :: proc(d: ^Damage) -> bool {
	return d != nil && d.initialized && d.full
}

// damage_rects is the live view of caller storage: clipped,
// in-surface, pairwise pixel-disjoint rects. Nil for an
// uninitialized Damage. Valid until the next add/reset.
damage_rects :: proc(d: ^Damage) -> []Rect {
	if d == nil || !d.initialized {
		return nil
	}
	return d.rects[:d.count]
}

// damage_add clips r to the surface and accumulates it.
//
// Empty or fully-outside rects are a None no-op. A rect that
// overlaps a stored rect merges into the pair's bounding box; a
// rect that shares a full edge with a stored rect merges exactly;
// merges repeat until the new rect touches nothing, so stored
// rects stay pairwise disjoint. If the merged rect would exceed
// storage capacity, damage falls back conservatively to the whole
// surface (full = true): overdraw, never a missed dirty pixel.
// Adding while full is a None no-op.
@(require_results)
damage_add :: proc(d: ^Damage, r: Rect) -> Damage_Error {
	if d == nil {
		return .Bad_Input
	}
	if !d.initialized {
		return .Not_Initialized
	}
	cur, ok := rect_clip(r, d.width, d.height)
	if !ok || d.full {
		return .None
	}
	merge: for {
		merged := false
		for i in 0 ..< d.count {
			existing := d.rects[i]
			if rects_overlap(existing, cur) || rects_exact_touch_union(existing, cur) {
				cur = rect_bbox(existing, cur)
				d.count -= 1
				d.rects[i] = d.rects[d.count]
				merged = true
				break
			}
		}
		if !merged {
			break merge
		}
	}
	if d.count < len(d.rects) {
		d.rects[d.count] = cur
		d.count += 1
		return .None
	}
	d.rects[0] = {0, 0, d.width, d.height}
	d.count = 1
	d.full = true
	return .None
}
