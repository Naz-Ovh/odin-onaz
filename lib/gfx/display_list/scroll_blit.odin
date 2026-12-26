// Scroll-blit planning and pixel shifting for display_list.
// Detects eligible top-level scrolling layers whose background is
// unchanged and opaque, plans a blit plus minimal repaint rects,
// and copies pixel rects (between buffers or in-place).
package display_list

import "onaz:gfx/canvas"

// MAX_SCROLL_BLITS caps simultaneous scroll-blit layers per frame.
MAX_SCROLL_BLITS :: 8

// Scroll_Blit describes one pixel copy inside a scrolling layer.
Scroll_Blit :: struct {
	visible:  canvas.Rect,
	src_rect: canvas.Rect,
	dst_rect: canvas.Rect,
	dx, dy:   i32,
}

@(private)
Scroll_Pair :: struct {
	old_idx, new_idx: int,
	dx, dy:           i32,
	visible:          canvas.Rect,
	blit_rect:        canvas.Rect,
	keep_src:         canvas.Rect,
	keep_dst:         canvas.Rect,
}

// add_paint_rect appends r to d without merging disjoint/L-shaped rects
// into an inflated bounding box; only contained or zero-waste merges run.
@(private)
add_paint_rect :: proc(d: ^canvas.Damage, r: canvas.Rect, bad: ^bool) {
	cur, ok := canvas.rect_clip(r, d.width, d.height)
	if !ok || d.full {
		return
	}
	for i := 0; i < d.count; {
		ex := d.rects[i]
		if rect_contains(ex, cur) {
			return
		}
		if rect_contains(cur, ex) {
			d.count -= 1
			d.rects[i] = d.rects[d.count]
			continue
		}
		x_touch := ex.y == cur.y && ex.h == cur.h && (i64(ex.x)+i64(ex.w) == i64(cur.x) || i64(cur.x)+i64(cur.w) == i64(ex.x))
		y_touch := ex.x == cur.x && ex.w == cur.w && (i64(ex.y)+i64(ex.h) == i64(cur.y) || i64(cur.y)+i64(cur.h) == i64(ex.y))
		if x_touch || y_touch {
			x0, x1 := min(ex.x, cur.x), max(sat_add(ex.x, ex.w), sat_add(cur.x, cur.w))
			y0, y1 := min(ex.y, cur.y), max(sat_add(ex.y, ex.h), sat_add(cur.y, cur.h))
			cur = {x0, y0, sat_sub(x1, x0), sat_sub(y1, y0)}
			d.count -= 1
			d.rects[i] = d.rects[d.count]
			i = 0
			continue
		}
		i += 1
	}
	if d.count < len(d.rects) {
		d.rects[d.count] = cur
		d.count += 1
		return
	}
	d.full = true
	bad^ = true
}

@(private)
layer_key_unique :: proc(layers: []Layer_Info, key: u64) -> bool {
	seen := 0
	for l in layers {
		if l.key == key {
			seen += 1
			if seen > 1 {
				return false
			}
		}
	}
	return seen == 1
}

@(private)
find_layer_by_key :: proc(layers: []Layer_Info, key: u64) -> int {
	for l, i in layers {
		if l.key == key {
			return i
		}
	}
	return -1
}

@(private)
find_scroll_candidates :: proc(prev, cur: ^Frame, out: ^[MAX_SCROLL_BLITS]Scroll_Pair) -> int {
	count := 0
	prev_new_end, prev_old_end: u32
	for cl, ni in cur.layers {
		if cl.depth != 1 || rect_empty(cl.visible) || cl.cmd_end <= cl.cmd_start {
			continue
		}
		if !layer_key_unique(cur.layers[:], cl.key) || !layer_key_unique(prev.layers[:], cl.key) { continue }
		oi := find_layer_by_key(prev.layers[:], cl.key)
		if oi < 0 { continue }
		pl := prev.layers[oi]
		if pl.depth != 1 || pl.visible != cl.visible || pl.cmd_end <= pl.cmd_start { continue }
		dx64 := i64(cl.offset[0]) - i64(pl.offset[0])
		dy64 := i64(cl.offset[1]) - i64(pl.offset[1])
		if (dx64 == 0 && dy64 == 0) ||
		   dx64 <= -i64(cl.visible.w) || dx64 >= i64(cl.visible.w) ||
		   dy64 <= -i64(cl.visible.h) || dy64 >= i64(cl.visible.h) { continue }
		if cl.cmd_start < prev_new_end || pl.cmd_start < prev_old_end { continue }
		disjoint := true
		for j in 0 ..< count {
			if rects_intersect(out[j].visible, cl.visible) {
				disjoint = false
				break
			}
		}
		if !disjoint { continue }
		if count >= MAX_SCROLL_BLITS { return 0 }
		out[count] = {
			old_idx = oi, new_idx = ni, dx = i32(dx64), dy = i32(dy64),
			visible = cl.visible, blit_rect = cl.visible,
		}
		prev_new_end = cl.cmd_end
		prev_old_end = pl.cmd_end
		count += 1
	}
	return count
}

@(private)
shrink_for_stroke_rrect :: proc(rec: []u8, blit_rect: ^canvas.Rect) -> bool {
	kind := kind_of(rec)
	off := record_offset(rec)
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	rect := shift_rect(r_rect(&r), off)
	max_rad: i32
	if kind == .Stroke_RRect {
		max_rad = max(0, r_i32(&r))
	} else {
		tl, tr, br, bl := r_i32(&r), r_i32(&r), r_i32(&r), r_i32(&r)
		max_rad = max(0, max(max(tl, tr), max(br, bl)))
	}
	bw := r_i32(&r)
	if bw <= 0 {
		return false
	}
	py := max(bw, max_rad)
	inner := canvas.Rect{sat_add(rect.x, bw), sat_add(rect.y, py), sat_sub(rect.w, sat_add(bw, bw)), sat_sub(rect.h, sat_add(py, py))}
	blit_rect^ = canvas.intersect(blit_rect^, inner)
	return !rect_empty(blit_rect^)
}

@(private)
shrink_for_stroke_line :: proc(b: canvas.Rect, blit_rect: ^canvas.Rect) -> bool {
	br := blit_rect^
	bx0, by0 := br.x, br.y
	bx1, by1 := sat_add(br.x, br.w), sat_add(br.y, br.h)
	lx0, ly0 := b.x, b.y
	lx1, ly1 := sat_add(b.x, b.w), sat_add(b.y, b.h)
	if b.w >= b.h {
		if ly0 <= by0 && ly1 < by1 { by0 = max(by0, ly1) } else if ly1 >= by1 && ly0 > by0 { by1 = min(by1, ly0) } else { return false }
	} else {
		if lx0 <= bx0 && lx1 < bx1 { bx0 = max(bx0, lx1) } else if lx1 >= bx1 && lx0 > bx0 { bx1 = min(bx1, lx0) } else { return false }
	}
	blit_rect^ = {bx0, by0, sat_sub(bx1, bx0), sat_sub(by1, by0)}
	return !rect_empty(blit_rect^)
}

@(private)
check_layer_background :: proc(prev, cur: ^Frame, p: ^Scroll_Pair) -> bool {
	pl, cl := prev.layers[p.old_idx], cur.layers[p.new_idx]
	vis := p.visible
	blit_rect := vis
	found_cover := false
	pi, ci := int(pl.cmd_start) - 1, int(cl.cmd_start) - 1
	for {
		for pi >= 0 {
			pb, _ := command_bounds_clip(prev, pi)
			if rects_intersect(pb, vis) { break }
			pi -= 1
		}
		for ci >= 0 {
			cb, _ := command_bounds_clip(cur, ci)
			if rects_intersect(cb, vis) { break }
			ci -= 1
		}
		if pi < 0 && ci < 0 { break }
		if pi < 0 || ci < 0 || !commands_equal(prev, pi, cur, ci) { return false }
		if command_opaque_covers(cur, ci, vis) {
			found_cover = true
			break
		}
		cb, _ := command_bounds_clip(cur, ci)
		if rects_intersect(cb, blit_rect) {
			rec := frame_record(cur, ci)
			kind := kind_of(rec)
			if kind == .Stroke_RRect || kind == .Stroke_RRect_Corners {
				if !shrink_for_stroke_rrect(rec, &blit_rect) { return false }
			} else if kind == .Stroke_Line {
				if !shrink_for_stroke_line(cb, &blit_rect) { return false }
			} else {
				return false
			}
		}
		pi -= 1
		ci -= 1
	}
	if !found_cover {
		oi0, ni0 := int(pl.cmd_start), int(cl.cmd_start)
		if commands_equal_content(prev, oi0, cur, ni0) &&
		   command_opaque_covers(prev, oi0, vis) && command_opaque_covers(cur, ni0, vis) {
			found_cover = true
		}
	}
	if !found_cover || rect_empty(blit_rect) { return false }
	keep_dst := shift_rect_clip(blit_rect, {p.dx, p.dy}, blit_rect)
	if rect_empty(keep_dst) { return false }
	p.blit_rect = blit_rect
	p.keep_dst = keep_dst
	p.keep_src = {sat_sub(keep_dst.x, p.dx), sat_sub(keep_dst.y, p.dy), keep_dst.w, keep_dst.h}
	return true
}

// add_rect_diff adds outer \ inner (at most 4 disjoint strips) to d.
@(private)
add_rect_diff :: proc(d: ^canvas.Damage, outer, inner: canvas.Rect, bad: ^bool) {
	if rect_empty(outer) {
		return
	}
	inter := canvas.intersect(outer, inner)
	if rect_empty(inter) {
		add_paint_rect(d, outer, bad)
		return
	}
	ox1, oy1 := sat_add(outer.x, outer.w), sat_add(outer.y, outer.h)
	ix1, iy1 := sat_add(inter.x, inter.w), sat_add(inter.y, inter.h)
	if inter.y > outer.y { add_paint_rect(d, {outer.x, outer.y, outer.w, inter.y - outer.y}, bad) }
	if iy1 < oy1 { add_paint_rect(d, {outer.x, iy1, outer.w, oy1 - iy1}, bad) }
	if inter.x > outer.x { add_paint_rect(d, {outer.x, inter.y, inter.x - outer.x, inter.h}, bad) }
	if ix1 < ox1 { add_paint_rect(d, {ix1, inter.y, ox1 - ix1, inter.h}, bad) }
}

@(private)
diff_range_to_damage :: proc(
	l: ^List,
	old: ^Frame, old_start, old_end: int,
	new: ^Frame, new_start, new_end: int,
	$IGNORE_OFFSET: bool,
	shift_old: [2]i32,
	shift_clip: canvas.Rect,
	pd, d_pres: ^canvas.Damage,
	pbad, bad_pres: ^bool,
) -> bool {
	prefix := 0
	limit := min(old_end - old_start, new_end - new_start)
	for prefix < limit && (commands_equal_content(old, old_start + prefix, new, new_start + prefix) when IGNORE_OFFSET else commands_equal(old, old_start + prefix, new, new_start + prefix)) {
		prefix += 1
	}
	oe, ne := old_end, new_end
	for oe > old_start + prefix && ne > new_start + prefix &&
	    (commands_equal_content(old, oe - 1, new, ne - 1) when IGNORE_OFFSET else commands_equal(old, oe - 1, new, ne - 1)) {
		oe -= 1
		ne -= 1
	}
	os, ns := old_start + prefix, new_start + prefix
	if oe > os && ne > ns {
		return match_middle_ex(l, old, os, oe, new, ns, ne,
			IGNORE_OFFSET, shift_old, shift_clip, pd, d_pres, pbad, bad_pres, true)
	}
	for oi in os ..< oe {
		b, _ := command_bounds_clip(old, oi)
		when IGNORE_OFFSET {
			b = shift_rect_clip(b, shift_old, shift_clip)
		}
		add_paint_rect(pd, b, pbad)
		if d_pres != nil { add_damage_rect(d_pres, b, bad_pres) }
	}
	for ni in ns ..< ne {
		b, _ := command_bounds_clip(new, ni)
		add_paint_rect(pd, b, pbad)
		if d_pres != nil { add_damage_rect(d_pres, b, bad_pres) }
	}
	return true
}

@(private)
plan_layer_overlays :: proc(prev, cur: ^Frame, p: ^Scroll_Pair, pd: ^canvas.Damage, pbad: ^bool) {
	pl, cl := prev.layers[p.old_idx], cur.layers[p.new_idx]
	delta := [2]i32{p.dx, p.dy}
	for oi in int(pl.cmd_end) ..< frame_count(prev) {
		b, _ := command_bounds_clip(prev, oi)
		if rects_intersect(b, p.visible) {
			add_paint_rect(pd, canvas.intersect(b, p.visible), pbad)
			add_paint_rect(pd, shift_rect_clip(canvas.intersect(b, p.keep_src), delta, p.keep_dst), pbad)
		}
	}
	for ni in int(cl.cmd_end) ..< frame_count(cur) {
		b, _ := command_bounds_clip(cur, ni)
		if rects_intersect(b, p.visible) {
			add_paint_rect(pd, canvas.intersect(b, p.visible), pbad)
		}
	}
}

@(private)
damage_unblitted_layers :: proc(
	prev, cur: ^Frame,
	valid: []Scroll_Pair,
	pd, d: ^canvas.Damage,
	pbad, bad_damage: ^bool,
) {
	for cl in cur.layers {
		blitted := false
		for p in valid {
			if cur.layers[p.new_idx].key == cl.key {
				blitted = true
				break
			}
		}
		if blitted {
			continue
		}
		for pl in prev.layers {
			if cl.key == pl.key && cl.offset != pl.offset {
				add_damage_rect(d, pl.visible, bad_damage)
				add_damage_rect(d, cl.visible, bad_damage)
				add_paint_rect(pd, pl.visible, pbad)
				add_paint_rect(pd, cl.visible, pbad)
				break
			}
		}
	}
}

// blit_worthwhile skips large (>= 8 MiB) blits for sparse layers where
// a non-temporal clear + direct redraw uses less DRAM bandwidth.
@(private)
blit_worthwhile :: proc(cur: ^Frame, cl: Layer_Info, keep_dst: canvas.Rect) -> bool {
	blit_area := i64(keep_dst.w) * i64(keep_dst.h)
	if blit_area * 4 < 8 * 1024 * 1024 {
		return true
	}
	covered: i64
	for ni in int(cl.cmd_start) ..< int(cl.cmd_end) {
		rec := frame_record(cur, ni)
		if len(rec) < 17 {
			continue
		}
		b, _ := command_bounds_clip(cur, ni)
		if rect_empty(b) {
			continue
		}
		kind := kind_of(rec)
		if kind == .Clear || (kind == .Fill_Rect && command_opaque_covers(cur, ni, cl.visible)) {
			continue
		}
		if kind == .Text {
			est_w := min(b.w, i32(min(record_data_len(rec), u32(max(i32) / 16))) * 16)
			covered += i64(est_w) * i64(b.h)
		} else {
			covered += i64(b.w) * i64(b.h)
		}
		if covered * 3 >= blit_area {
			return true
		}
	}
	return false
}

@(private)
plan_scroll_blits :: #force_no_inline proc(l: ^List, d: ^canvas.Damage, bad_damage: ^bool) -> (used: bool, oom: bool) {
	l.has_blit_plan = false
	l.blit_count = 0
	prev, cur := &l.previous, &l.current
	cands: [MAX_SCROLL_BLITS]Scroll_Pair
	n_cands := find_scroll_candidates(prev, cur, &cands)
	if n_cands == 0 {
		return false, false
	}
	valid: [MAX_SCROLL_BLITS]Scroll_Pair
	n_valid := 0
	for i in 0 ..< n_cands {
		p := cands[i]
		if blit_worthwhile(cur, cur.layers[p.new_idx], p.visible) &&
		   check_layer_background(prev, cur, &p) {
			valid[n_valid] = p
			n_valid += 1
		}
	}
	if n_valid == 0 { return false, false }
	if len(l.paint_rects_buf) < 64 {
		if err := resize(&l.paint_rects_buf, 64); err != nil { return false, false }
	}
	l.paint_damage = {}
	if canvas.damage_init(&l.paint_damage, l.paint_rects_buf[:], cur.width, cur.height) != .None { return false, false }
	pd := &l.paint_damage
	pbad := false
	old_cur, new_cur := 0, 0
	for i in 0 ..< n_valid {
		p := &valid[i]
		pl, cl := prev.layers[p.old_idx], cur.layers[p.new_idx]
		if !diff_range_to_damage(l, prev, old_cur, int(pl.cmd_start), cur, new_cur, int(cl.cmd_start),
			false, {}, {}, pd, d, &pbad, bad_damage) {
			return false, true
		}
		add_rect_diff(pd, p.visible, p.keep_dst, &pbad)
		if !diff_range_to_damage(l, prev, int(pl.cmd_start), int(pl.cmd_end), cur, int(cl.cmd_start), int(cl.cmd_end),
			true, {p.dx, p.dy}, p.keep_dst, pd, nil, &pbad, nil) {
			return false, true
		}
		plan_layer_overlays(prev, cur, p, pd, &pbad)
		old_cur, new_cur = int(pl.cmd_end), int(cl.cmd_end)
	}
	if !diff_range_to_damage(l, prev, old_cur, frame_count(prev), cur, new_cur, frame_count(cur),
		false, {}, {}, pd, d, &pbad, bad_damage) {
		return false, true
	}
	damage_unblitted_layers(prev, cur, valid[:n_valid], pd, d, &pbad, bad_damage)
	if pbad || pd.full || bad_damage^ {
		return false, false
	}
	for i in 0 ..< n_valid {
		p := valid[i]
		add_damage_rect(d, p.visible, bad_damage)
		l.blits[i] = {visible = p.visible, src_rect = p.keep_src, dst_rect = p.keep_dst, dx = p.dx, dy = p.dy}
	}
	if bad_damage^ {
		return false, false
	}
	l.blit_count = n_valid
	l.has_blit_plan = true
	return true, false
}
