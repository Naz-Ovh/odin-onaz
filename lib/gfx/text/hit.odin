// Portable hit testing over a Paragraph_Layout: caret positions,
// byte offset for a point, selection rectangles, and logical
// cluster movement. Clusters are indivisible throughout: caret
// offsets snap to cluster boundaries, offset-for-point returns a
// cluster boundary, and a selection range snaps outward to whole
// clusters (a cluster overlapped by the range is selected whole).
//
// The core procs take the layout plus the clusters/advances that
// produced it. When those slices are empty, the copies stored in a
// layout_paragraph result are used, which is what the *_in_layout
// conveniences rely on. Runs are read in visual order with their
// resolved levels, so RTL runs map points right-to-left.
package text

// Caret_Affinity picks which side of a boundary a caret sits on
// when the logical neighbours are in different visual runs (or on
// different lines). Downstream (zero) sticks to the following
// cluster (its visual leading edge); Upstream sticks to the
// preceding cluster (its visual trailing edge). When both
// neighbours share a visual edge the affinities coincide.
Caret_Affinity :: enum u8 {
	Downstream,
	Upstream,
}

// Caret_Position is the caret rectangle for a byte offset: x/y is
// the top-left, height the line height, line the layout line, and
// offset the snapped cluster-boundary offset actually used.
Caret_Position :: struct {
	x, y, height: i32,
	line:         int,
	offset:       int,
}

// Selection_Rect is one highlighted segment on one line. A range
// produces one rect per (line, run) segment it covers; rects on
// the same line from neighbouring runs touch but are not merged.
Selection_Rect :: struct {
	x, y, width, height: i32,
	line:                int,
}

@(private)
hit_data :: proc(layout: Paragraph_Layout, clusters: []Cluster, advances: []i32) -> ([]Cluster, []i32, Text_Error) {
	cs := clusters
	if len(cs) == 0 {
		cs = layout.clusters[:]
	}
	adv := advances
	if len(adv) == 0 {
		adv = layout.advances[:]
	}
	if len(cs) > 0 && len(adv) != len(cs) {
		return nil, nil, .Bad_Advance
	}
	return cs, adv, nil
}

@(private)
hit_ascent :: proc(layout: Paragraph_Layout) -> i32 {
	if layout.ascent > 0 {
		return layout.ascent
	}
	if len(layout.lines) > 0 {
		return layout.lines[0].baseline_y
	}
	return 0
}

@(private)
hit_line_height :: proc(layout: Paragraph_Layout) -> i32 {
	if layout.line_height > 0 {
		return layout.line_height
	}
	if len(layout.lines) >= 2 {
		h := layout.lines[1].baseline_y - layout.lines[0].baseline_y
		if h > 0 {
			return h
		}
	}
	if len(layout.lines) > 0 && layout.height > 0 {
		return layout.height / i32(len(layout.lines))
	}
	if len(layout.lines) > 0 {
		return layout.lines[0].baseline_y
	}
	return 0
}

// hit_line_height_at is this line's own height when the layout
// carries per-line heights (styled layouts), else the layout-wide
// fallback from hit_line_height.
@(private)
hit_line_height_at :: proc(layout: Paragraph_Layout, li: int) -> i32 {
	if li >= 0 && li < len(layout.lines) && layout.lines[li].height > 0 {
		return layout.lines[li].height
	}
	return hit_line_height(layout)
}

// hit_line_ascent_at is this line's own ascent when set, else the
// layout-wide ascent from hit_ascent.
@(private)
hit_line_ascent_at :: proc(layout: Paragraph_Layout, li: int) -> i32 {
	if li >= 0 && li < len(layout.lines) && layout.lines[li].ascent > 0 {
		return layout.lines[li].ascent
	}
	return hit_ascent(layout)
}

// run_line_runs returns the runs of a layout line, validating the
// line's slice against layout.runs.
@(private)
run_line_runs :: proc(layout: Paragraph_Layout, li: int) -> ([]Positioned_Run, bool) {
	line := layout.lines[li]
	if line.first_run < 0 || line.run_count < 0 || line.first_run + line.run_count > len(layout.runs) {
		return nil, false
	}
	return layout.runs[line.first_run:line.first_run + line.run_count], true
}

@(private)
run_in_range :: proc(cs: []Cluster, run: Positioned_Run) -> bool {
	return run.run.first_cluster >= 0 && run.run.cluster_count >= 0 &&
		run.run.first_cluster + run.run.cluster_count <= len(cs)
}

// visual_cluster_index maps a visual position inside a run to its
// logical cluster index (clusters run right-to-left in odd runs).
@(private)
visual_cluster_index :: proc(run: Positioned_Run, visual_i: int) -> int {
	pos := visual_i
	if run.level % 2 == 1 {
		pos = run.run.cluster_count - 1 - visual_i
	}
	return run.run.first_cluster + pos
}

// cluster_visual_interval returns the x interval of cluster ci
// inside its run, assuming ci belongs to run.
@(private)
cluster_visual_interval :: proc(advances: []i32, run: Positioned_Run, ci: int) -> (x, width: i32) {
	width = advances[ci]
	if run.level % 2 == 0 {
		for k := run.run.first_cluster; k < ci; k += 1 {
			x += advances[k]
		}
	} else {
		for k := ci + 1; k < run.run.first_cluster + run.run.cluster_count; k += 1 {
			x += advances[k]
		}
	}
	return run.x + x, width
}

@(private)
find_cluster_visual :: proc(
	layout: Paragraph_Layout,
	cs: []Cluster,
	advances: []i32,
	ci: int,
) -> (x, width: i32, line, level: int, ok: bool) {
	for r in layout.runs {
		if ci < r.run.first_cluster || ci >= r.run.first_cluster + r.run.cluster_count {
			continue
		}
		if !run_in_range(cs, r) {
			return 0, 0, 0, 0, false
		}
		x, width = cluster_visual_interval(advances, r, ci)
		return x, width, r.line, int(r.level), true
	}
	return 0, 0, 0, 0, false
}

@(private)
leading_edge :: proc(x, width: i32, level: int) -> i32 {
	return x + width if level % 2 == 1 else x
}

@(private)
trailing_edge :: proc(x, width: i32, level: int) -> i32 {
	return x if level % 2 == 1 else x + width
}

// logical_next_cluster_offset returns the smallest cluster end
// greater than offset: from a boundary it steps one cluster
// forward, from inside a cluster to that cluster's end. Offsets
// clamp to [0, total]. Empty clusters return 0.
logical_next_cluster_offset :: proc(clusters: []Cluster, offset: int) -> int {
	if len(clusters) == 0 {
		return 0
	}
	total := clusters[len(clusters) - 1].end
	off := offset
	if off < 0 {
		off = 0
	}
	for c in clusters {
		if c.end > off {
			return c.end
		}
	}
	return total
}

// logical_prev_cluster_offset returns the largest cluster start
// smaller than offset: from a boundary it steps one cluster back,
// from inside a cluster to that cluster's start.
logical_prev_cluster_offset :: proc(clusters: []Cluster, offset: int) -> int {
	result := 0
	if len(clusters) == 0 {
		return 0
	}
	off := offset
	if off > clusters[len(clusters) - 1].end {
		off = clusters[len(clusters) - 1].end
	}
	for c in clusters {
		if c.start < off {
			result = c.start
		}
	}
	return result
}

@(private)
snap_caret_offset :: proc(clusters: []Cluster, offset: int) -> int {
	if len(clusters) == 0 {
		return 0
	}
	total := clusters[len(clusters) - 1].end
	if offset < 0 {
		return 0
	}
	if offset > total {
		return total
	}
	for c in clusters {
		if offset > c.start && offset < c.end {
			// Nearest boundary; ties go downstream (cluster start).
			return c.start if offset-c.start <= c.end-offset else c.end
		}
	}
	return offset
}

// caret_position maps a byte offset to its caret rectangle.
// Interior offsets snap to the nearest cluster boundary (ties
// downstream). Affinity decides the side at bidi line/run
// boundaries; an offset in a hard-break or soft-break gap sits at
// the end/start of the neighbouring line per affinity, and an
// offset on an empty line stays on that line.
@(require_results)
caret_position :: proc(
	layout: Paragraph_Layout,
	clusters: []Cluster,
	advances: []i32,
	offset: int,
	affinity: Caret_Affinity,
) -> (Caret_Position, Text_Error) {
	cs, adv, err := hit_data(layout, clusters, advances)
	if err != nil {
		return {}, err
	}
	if len(layout.lines) == 0 {
		return {}, .Bad_Range
	}
	if len(cs) == 0 && len(layout.runs) > 0 {
		return {}, .Bad_Span
	}
	snapped := snap_caret_offset(cs, offset)
	prev_ci, follow_ci := -1, -1
	for c, i in cs {
		if c.end == snapped {
			prev_ci = i
		}
		if c.start == snapped && follow_ci < 0 {
			follow_ci = i
		}
	}
	px, pw, pline, plevel, pok := i32(0), i32(0), -1, 0, false
	if prev_ci >= 0 {
		px, pw, pline, plevel, pok = find_cluster_visual(layout, cs, adv, prev_ci)
	}
	fx, fw, fline, flevel, fok := i32(0), i32(0), -1, 0, false
	if follow_ci >= 0 {
		fx, fw, fline, flevel, fok = find_cluster_visual(layout, cs, adv, follow_ci)
	}
	line_idx := -1
	for l, li in layout.lines {
		if l.start == l.end && snapped == l.start {
			line_idx = li
			break
		}
	}
	if line_idx < 0 && affinity == .Downstream && fok && snapped == cs[follow_ci].start {
		line_idx = fline
	}
	if line_idx < 0 && affinity == .Upstream && pok && snapped == cs[prev_ci].end {
		line_idx = pline
	}
	if line_idx < 0 {
		for l, li in layout.lines {
			if snapped >= l.start && snapped <= l.end {
				line_idx = li
				break
			}
		}
	}
	if line_idx < 0 {
		if affinity == .Downstream {
			line_idx = len(layout.lines) - 1
			for l, li in layout.lines {
				if snapped < l.start {
					line_idx = li
					break
				}
			}
		} else {
			line_idx = 0
			for l, li in layout.lines {
				if snapped >= l.start {
					line_idx = li
				}
			}
		}
	}
	line := layout.lines[line_idx]
	x := line.x
	if affinity == .Downstream && fok && fline == line_idx {
		x = leading_edge(fx, fw, flevel)
	} else if affinity == .Upstream && pok && pline == line_idx {
		x = trailing_edge(px, pw, plevel)
	} else if fok && fline == line_idx && snapped <= cs[follow_ci].start {
		x = leading_edge(fx, fw, flevel)
	} else if pok && pline == line_idx {
		x = trailing_edge(px, pw, plevel)
	}
	return Caret_Position {
		x = x,
		y = line.baseline_y - hit_line_ascent_at(layout, line_idx),
		height = hit_line_height_at(layout, line_idx),
		line = line_idx,
		offset = snapped,
	}, nil
}

// caret_position_in_layout is caret_position over the clusters and
// advances stored by layout_paragraph.
@(require_results)
caret_position_in_layout :: proc(
	layout: Paragraph_Layout,
	offset: int,
	affinity: Caret_Affinity,
) -> (Caret_Position, Text_Error) {
	return caret_position(layout, nil, nil, offset, affinity)
}

// offset_for_point maps a device point to the nearest cluster
// boundary byte offset on its line. The result is never inside a
// cluster; ties keep the visual-left boundary. Points above the
// first line map to line 0, below the last to the last line, and
// past either visual end to that end's logical boundary (in an
// RTL line the left end is the logical line end).
@(require_results)
offset_for_point :: proc(
	layout: Paragraph_Layout,
	clusters: []Cluster,
	advances: []i32,
	x, y: i32,
) -> (int, Text_Error) {
	cs, adv, err := hit_data(layout, clusters, advances)
	if err != nil {
		return -1, err
	}
	if len(layout.lines) == 0 {
		return -1, .Bad_Range
	}
	// The last line that starts at or above y.
	line_idx := 0
	for l, li in layout.lines {
		if y < l.baseline_y-hit_line_ascent_at(layout, li) {
			break
		}
		line_idx = li
	}
	runs, ok := run_line_runs(layout, line_idx)
	if !ok {
		return -1, .Bad_Span
	}
	if len(runs) == 0 {
		return layout.lines[line_idx].start, nil
	}
	best := layout.lines[line_idx].start
	best_dist: i64 = -1
	for r in runs {
		if !run_in_range(cs, r) {
			return -1, .Bad_Span
		}
		cx := r.x
		for vi in 0 ..< r.run.cluster_count {
			ci := visual_cluster_index(r, vi)
			w := adv[ci]
			left_off := cs[ci].end if r.level % 2 == 1 else cs[ci].start
			right_off := cs[ci].start if r.level % 2 == 1 else cs[ci].end
			for cand_i in 0 ..< 2 {
				bx := cx if cand_i == 0 else cx + w
				boff := left_off if cand_i == 0 else right_off
				dist := i64(bx - x)
				if dist < 0 {
					dist = -dist
				}
				if best_dist < 0 || dist < best_dist {
					best_dist = dist
					best = boff
				}
			}
			cx += w
		}
	}
	return best, nil
}

// offset_for_point_in_layout is offset_for_point over the stored
// clusters/advances of a layout_paragraph result.
@(require_results)
offset_for_point_in_layout :: proc(layout: Paragraph_Layout, x, y: i32) -> (int, Text_Error) {
	return offset_for_point(layout, nil, nil, x, y)
}

@(private)
selection_pass :: proc(
	layout: Paragraph_Layout,
	cs: []Cluster,
	advances: []i32,
	start, end: int,
	out: []Selection_Rect,
	fill: bool,
) -> (int, Text_Error) {
	count := 0
	for line, li in layout.lines {
		height := hit_line_height_at(layout, li)
		ascent := hit_line_ascent_at(layout, li)
		runs, ok := run_line_runs(layout, li)
		if !ok {
			return 0, .Bad_Span
		}
		for r in runs {
			if !run_in_range(cs, r) {
				return 0, .Bad_Span
			}
			x0, x1 := i32(0), i32(0)
			found := false
			cx := r.x
			for vi in 0 ..< r.run.cluster_count {
				ci := visual_cluster_index(r, vi)
				w := advances[ci]
				if cs[ci].start < end && start < cs[ci].end {
					if !found || cx < x0 {
						x0 = cx
					}
					if !found || cx + w > x1 {
						x1 = cx + w
					}
					found = true
				}
				cx += w
			}
			if found {
				if fill {
					out[count] = Selection_Rect {
						x = x0,
						y = line.baseline_y - ascent,
						width = x1 - x0,
						height = height,
						line = li,
					}
				}
				count += 1
			}
		}
	}
	return count, nil
}

// selection_rects returns the rectangles covering the byte range
// [start,end), snapped outward to whole clusters, one per (line,
// run) segment. A reversed range is swapped and offsets clamp to
// the text; an empty range yields no rects. A short out returns
// the required count with Buffer_Too_Small and is untouched.
@(require_results)
selection_rects :: proc(
	layout: Paragraph_Layout,
	clusters: []Cluster,
	advances: []i32,
	start, end: int,
	out: []Selection_Rect,
) -> (int, Text_Error) {
	cs, adv, err := hit_data(layout, clusters, advances)
	if err != nil {
		return 0, err
	}
	if start < 0 || end < 0 {
		return 0, .Bad_Range
	}
	lo, hi := start, end
	if lo > hi {
		lo, hi = hi, lo
	}
	if len(cs) > 0 {
		total := cs[len(cs) - 1].end
		if lo > total {
			lo = total
		}
		if hi > total {
			hi = total
		}
	}
	if lo >= hi {
		return 0, nil
	}
	count, perr := selection_pass(layout, cs, adv, lo, hi, nil, false)
	if perr != nil {
		return 0, perr
	}
	if count > len(out) {
		return count, .Buffer_Too_Small
	}
	_, _ = selection_pass(layout, cs, adv, lo, hi, out, true)
	return count, nil
}

// selection_rects_in_layout is selection_rects over the stored
// clusters/advances of a layout_paragraph result.
@(require_results)
selection_rects_in_layout :: proc(
	layout: Paragraph_Layout,
	start, end: int,
	out: []Selection_Rect,
) -> (int, Text_Error) {
	return selection_rects(layout, nil, nil, start, end, out)
}

// visual_next_offset moves the caret one visual cluster right:
// on the same line if a boundary lies right of the current caret,
// else to the next line's visual-left boundary. At the end of the
// last line it stays. Affinity picks the starting side.
visual_next_offset :: proc(
	layout: Paragraph_Layout,
	clusters: []Cluster,
	advances: []i32,
	offset: int,
	affinity: Caret_Affinity,
) -> (int, Text_Error) {
	cs, adv, err := hit_data(layout, clusters, advances)
	if err != nil {
		return offset, err
	}
	caret, cerr := caret_position(layout, cs, adv, offset, affinity)
	if cerr != nil {
		return offset, cerr
	}
	target_x := caret.x
	best_x: i32 = 0
	best := -1
	line_idx := caret.line
	runs, ok := run_line_runs(layout, line_idx)
	if !ok {
		return offset, .Bad_Span
	}
	for r in runs {
		if !run_in_range(cs, r) {
			return offset, .Bad_Span
		}
		cx := r.x
		for vi in 0 ..< r.run.cluster_count {
			ci := visual_cluster_index(r, vi)
			w := adv[ci]
			right_off := cs[ci].start if r.level % 2 == 1 else cs[ci].end
			bx := cx + w
			if bx > target_x && (best < 0 || bx < best_x) {
				best_x = bx
				best = right_off
			}
			cx += w
		}
	}
	if best >= 0 {
		return best, nil
	}
	if line_idx + 1 < len(layout.lines) {
		next := layout.lines[line_idx + 1]
		nruns, nok := run_line_runs(layout, line_idx + 1)
		if !nok {
			return offset, .Bad_Span
		}
		if len(nruns) == 0 {
			return next.start, nil
		}
		first := nruns[0]
		if !run_in_range(cs, first) {
			return offset, .Bad_Span
		}
		ci := visual_cluster_index(first, 0)
		if first.level % 2 == 1 {
			return cs[ci].end, nil
		}
		return cs[ci].start, nil
	}
	return caret.offset, nil
}

// visual_prev_offset moves the caret one visual cluster left,
// mirroring visual_next_offset.
visual_prev_offset :: proc(
	layout: Paragraph_Layout,
	clusters: []Cluster,
	advances: []i32,
	offset: int,
	affinity: Caret_Affinity,
) -> (int, Text_Error) {
	cs, adv, err := hit_data(layout, clusters, advances)
	if err != nil {
		return offset, err
	}
	caret, cerr := caret_position(layout, cs, adv, offset, affinity)
	if cerr != nil {
		return offset, cerr
	}
	target_x := caret.x
	best_x: i32 = 0
	best := -1
	line_idx := caret.line
	runs, ok := run_line_runs(layout, line_idx)
	if !ok {
		return offset, .Bad_Span
	}
	for r in runs {
		if !run_in_range(cs, r) {
			return offset, .Bad_Span
		}
		cx := r.x
		for vi in 0 ..< r.run.cluster_count {
			ci := visual_cluster_index(r, vi)
			w := adv[ci]
			left_off := cs[ci].end if r.level % 2 == 1 else cs[ci].start
			if cx < target_x && (best < 0 || cx > best_x) {
				best_x = cx
				best = left_off
			}
			cx += w
		}
	}
	if best >= 0 {
		return best, nil
	}
	if line_idx > 0 {
		prev := layout.lines[line_idx - 1]
		pruns, pok := run_line_runs(layout, line_idx - 1)
		if !pok {
			return offset, .Bad_Span
		}
		if len(pruns) == 0 {
			return prev.start, nil
		}
		last := pruns[len(pruns) - 1]
		if !run_in_range(cs, last) {
			return offset, .Bad_Span
		}
		ci := visual_cluster_index(last, last.run.cluster_count - 1)
		if last.level % 2 == 1 {
			return cs[ci].start, nil
		}
		return cs[ci].end, nil
	}
	return caret.offset, nil
}
