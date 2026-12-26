package text

import "core:testing"

// hit_layout_ builds an owning Paragraph_Layout from a portable
// layout_into run so the *_in_layout conveniences (stored
// clusters/advances) are exercised. Delete with
// delete_paragraph_layout.
@(private)
hit_layout_ :: proc(
	text: string,
	clusters: []Cluster,
	advances: []i32,
	opts: Paragraph_Opts,
	lines_buf: []Line,
	runs_buf: []Positioned_Run,
) -> Paragraph_Layout {
	lc, rc, err := layout_into(text, clusters, advances, fake_metrics(), opts, lines_buf, runs_buf)
	if err != nil {
		return {}
	}
	lay: Paragraph_Layout
	lay.lines = make([dynamic]Line, lc, lc)
	copy(lay.lines[:], lines_buf[:lc])
	lay.runs = make([dynamic]Positioned_Run, rc, rc)
	copy(lay.runs[:], runs_buf[:rc])
	lay.clusters = make([dynamic]Cluster, len(clusters), len(clusters))
	copy(lay.clusters[:], clusters)
	lay.advances = make([dynamic]i32, len(advances), len(advances))
	copy(lay.advances[:], advances)
	lay.width = opts.max_width
	lay.height = i32(lc) * 10
	lay.line_height = 10
	lay.ascent = 8
	return lay
}

@(private)
expect_caret :: proc(t: ^testing.T, lay: Paragraph_Layout, offset: int, affinity: Caret_Affinity, want_x, want_y: i32, want_line: int) {
	caret, err := caret_position_in_layout(lay, offset, affinity)
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, caret.x, want_x)
	testing.expect_value(t, caret.y, want_y)
	testing.expect_value(t, caret.height, i32(10))
	testing.expect_value(t, caret.line, want_line)
	testing.expect_value(t, caret.offset, offset)
}

@(test)
test_hit_ltr_caret_point_selection :: proc(t: ^testing.T) {
	text := "abcd"
	cs: [8]Cluster
	ad: [8]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lbuf: [2]Line
	rbuf: [4]Positioned_Run
	lay := hit_layout_(text, clusters, advances, {}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay)
	expect_caret(t, lay, 0, .Downstream, 0, 0, 0)
	expect_caret(t, lay, 2, .Downstream, 20, 0, 0)
	expect_caret(t, lay, 4, .Downstream, 40, 0, 0)
	testing.expect_value(t, logical_next_cluster_offset(clusters, 0), 1)
	testing.expect_value(t, logical_next_cluster_offset(clusters, 2), 3)
	testing.expect_value(t, logical_prev_cluster_offset(clusters, 2), 1)
	testing.expect_value(t, logical_prev_cluster_offset(clusters, 0), 0)
	testing.expect_value(t, logical_next_cluster_offset(clusters, 99), 4)
	off, err := offset_for_point_in_layout(lay, 26, 5)
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, off, 3)
	off, _ = offset_for_point_in_layout(lay, -50, 5)
	testing.expect_value(t, off, 0)
	off, _ = offset_for_point_in_layout(lay, 999, 5)
	testing.expect_value(t, off, 4)
	rects: [2]Selection_Rect
	n, serr := selection_rects_in_layout(lay, 1, 3, rects[:])
	testing.expect_value(t, serr, Text_Error.None)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, rects[0].x, i32(10))
	testing.expect_value(t, rects[0].width, i32(20))
	testing.expect_value(t, rects[0].height, i32(10))
	// Reversed range swaps; empty range has no rects.
	n, _ = selection_rects_in_layout(lay, 3, 1, rects[:])
	testing.expect_value(t, n, 1)
	n, _ = selection_rects_in_layout(lay, 2, 2, rects[:])
	testing.expect_value(t, n, 0)
}

@(test)
test_hit_rtl_caret_point_selection :: proc(t: ^testing.T) {
	text := "ابج"
	cs: [8]Cluster
	ad: [8]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lbuf: [2]Line
	rbuf: [4]Positioned_Run
	lay := hit_layout_(text, clusters, advances, {}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay)
	// Logical start is the visual right edge; logical end the left.
	expect_caret(t, lay, 0, .Downstream, 30, 0, 0)
	expect_caret(t, lay, len(text), .Downstream, 0, 0, 0)
	// Boundary between letters 1 and 2 sits at x=20 either affinity.
	expect_caret(t, lay, 2, .Downstream, 20, 0, 0)
	expect_caret(t, lay, 2, .Upstream, 20, 0, 0)
	off, err := offset_for_point_in_layout(lay, 5, 5)
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, off, len(text))
	off, _ = offset_for_point_in_layout(lay, 100, 5)
	testing.expect_value(t, off, 0)
	off, _ = offset_for_point_in_layout(lay, 25, 5)
	testing.expect_value(t, off, 2)
	// First logical letter is the rightmost segment.
	rects: [2]Selection_Rect
	first_end := len("ا")
	n, serr := selection_rects_in_layout(lay, 0, first_end, rects[:])
	testing.expect_value(t, serr, Text_Error.None)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, rects[0].x, i32(20))
	testing.expect_value(t, rects[0].width, i32(10))
	// Visual movement: from logical start, left steps one cluster.
	nxt, verr := visual_prev_offset(lay, nil, nil, 0, .Downstream)
	testing.expect_value(t, verr, Text_Error.None)
	testing.expect_value(t, nxt, 2)
	prv, verr2 := visual_next_offset(lay, nil, nil, 2, .Downstream)
	testing.expect_value(t, verr2, Text_Error.None)
	testing.expect_value(t, prv, 0)
}

@(test)
test_hit_mixed_bidi_affinity :: proc(t: ^testing.T) {
	text := "abc ابج def"
	cs: [16]Cluster
	ad: [16]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lbuf: [2]Line
	rbuf: [6]Positioned_Run
	lay := hit_layout_(text, clusters, advances, {}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay)
	a_start := len("abc ")
	a_end := len("abc ابج")
	// At the LTR|RTL boundary the two affinities are far apart:
	// downstream sticks to the first Arabic letter's leading
	// (right) edge at x=70, upstream to the space's trailing
	// edge at 40. (No digits here, so the space after Arabic
	// resolved L and belongs to the following LTR run.)
	expect_caret(t, lay, a_start, .Downstream, 70, 0, 0)
	expect_caret(t, lay, a_start, .Upstream, 40, 0, 0)
	// At the RTL|LTR boundary (offset after the last Arabic
	// letter): downstream is the LTR space's leading edge at
	// 70, upstream the last letter's trailing (left) edge at 40.
	expect_caret(t, lay, a_end, .Downstream, 70, 0, 0)
	expect_caret(t, lay, a_end, .Upstream, 40, 0, 0)
	off, err := offset_for_point_in_layout(lay, 85, 5)
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, off, a_end + 1)
	// Arabic-only selection: one rect over the three letters.
	rects: [4]Selection_Rect
	n, serr := selection_rects_in_layout(lay, a_start, a_end, rects[:])
	testing.expect_value(t, serr, Text_Error.None)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, rects[0].x, i32(40))
	testing.expect_value(t, rects[0].width, i32(30))
	// "abc " + Arabic: per-run rects, not merged across the boundary.
	n, _ = selection_rects_in_layout(lay, 0, a_end, rects[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, rects[0].x, i32(0))
	testing.expect_value(t, rects[0].width, i32(40))
	testing.expect_value(t, rects[1].x, i32(40))
	testing.expect_value(t, rects[1].width, i32(30))
}

@(test)
test_hit_bengali_cluster_boundaries :: proc(t: ^testing.T) {
	text := "বাংলাx"
	end_a := len("বাং")
	end_b := len("বাংলা")
	clusters := [3]Cluster {
		{0, end_a, Script_Id(1), 0, Font_Id(1)},
		{end_a, end_b, Script_Id(1), 0, Font_Id(1)},
		{end_b, len(text), Script_Id(2), 0, Font_Id(1)},
	}
	advances := [3]i32{30, 30, 10}
	lbuf: [2]Line
	rbuf: [4]Positioned_Run
	lay := hit_layout_(text, clusters[:], advances[:], {}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay)
	// Every point lands on a cluster boundary, never inside.
	for x := i32(-5); x <= 75; x += 1 {
		off, err := offset_for_point_in_layout(lay, x, 5)
		testing.expect_value(t, err, Text_Error.None)
		testing.expect(t, off == 0 || off == end_a || off == end_b || off == len(text))
	}
	off, _ := offset_for_point_in_layout(lay, 16, 5)
	testing.expect_value(t, off, end_a)
	off, _ = offset_for_point_in_layout(lay, 46, 5)
	testing.expect_value(t, off, end_b)
	// Logical movement steps whole clusters.
	testing.expect_value(t, logical_next_cluster_offset(clusters[:], 0), end_a)
	testing.expect_value(t, logical_next_cluster_offset(clusters[:], 1), end_a)
	testing.expect_value(t, logical_prev_cluster_offset(clusters[:], end_b), end_a)
	// Interior caret offsets snap to the nearest boundary.
	caret, _ := caret_position_in_layout(lay, 1, .Downstream)
	testing.expect_value(t, caret.offset, 0)
	testing.expect_value(t, caret.x, i32(0))
	caret, _ = caret_position_in_layout(lay, end_a - 1, .Downstream)
	testing.expect_value(t, caret.offset, end_a)
	testing.expect_value(t, caret.x, i32(30))
	// A range inside one cluster selects the whole cluster.
	rects: [2]Selection_Rect
	n, serr := selection_rects_in_layout(lay, 1, 2, rects[:])
	testing.expect_value(t, serr, Text_Error.None)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, rects[0].x, i32(0))
	testing.expect_value(t, rects[0].width, i32(30))
}

@(test)
test_hit_wrapped_and_empty_lines :: proc(t: ^testing.T) {
	text := "aa bb cc"
	cs: [10]Cluster
	ad: [10]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lbuf: [4]Line
	rbuf: [6]Positioned_Run
	lay := hit_layout_(text, clusters, advances, {max_width = 50}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay)
	// Offset of 'c' starts line 1; offset before the soft space
	// stays at the end of line 0.
	expect_caret(t, lay, 6, .Downstream, 0, 10, 1)
	expect_caret(t, lay, 5, .Downstream, 50, 0, 0)
	off, err := offset_for_point_in_layout(lay, 5, 15)
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, off, 6)
	off, _ = offset_for_point_in_layout(lay, 5, -100)
	testing.expect_value(t, off, 0)
	// Every y of a line hits that line, and below the last is the last.
	for y in i32(0) ..< 10 {
		off, _ = offset_for_point_in_layout(lay, 0, y)
		testing.expect_value(t, off, 0)
		off, _ = offset_for_point_in_layout(lay, 0, 10 + y)
		testing.expect_value(t, off, 6)
	}
	off, _ = offset_for_point_in_layout(lay, 0, 999)
	testing.expect_value(t, off, 6)
	rects: [4]Selection_Rect
	n, serr := selection_rects_in_layout(lay, 0, len(text), rects[:])
	testing.expect_value(t, serr, Text_Error.None)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, rects[0].y, i32(0))
	testing.expect_value(t, rects[0].width, i32(50))
	testing.expect_value(t, rects[1].y, i32(10))
	testing.expect_value(t, rects[1].width, i32(20))
	delete_paragraph_layout(&lay)

	text2 := "a\n\nb"
	cs2: [6]Cluster
	ad2: [6]i32
	clusters2, advances2 := fake_data(text2, cs2[:], ad2[:], 10)
	lay2 := hit_layout_(text2, clusters2, advances2, {}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay2)
	caret, cerr := caret_position_in_layout(lay2, 2, .Downstream)
	testing.expect_value(t, cerr, Text_Error.None)
	testing.expect_value(t, caret.line, 1)
	testing.expect_value(t, caret.y, i32(10))
	caret, _ = caret_position_in_layout(lay2, 3, .Downstream)
	testing.expect_value(t, caret.line, 2)
}

@(test)
test_hit_errors_and_counting :: proc(t: ^testing.T) {
	zero: Paragraph_Layout
	_, err := caret_position_in_layout(zero, 0, .Downstream)
	testing.expect_value(t, err, Text_Error.Bad_Range)
	off, perr := offset_for_point_in_layout(zero, 0, 0)
	testing.expect_value(t, off, -1)
	testing.expect_value(t, perr, Text_Error.Bad_Range)

	text := "abcd"
	cs: [8]Cluster
	ad: [8]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lbuf: [2]Line
	rbuf: [4]Positioned_Run
	lay := hit_layout_(text, clusters, advances, {}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay)
	// Mismatched explicit advances are reported, not guessed.
	_, aerr := caret_position(lay, clusters, advances[:2], 0, .Downstream)
	testing.expect_value(t, aerr, Text_Error.Bad_Advance)
	rects: [1]Selection_Rect
	n, serr := selection_rects_in_layout(lay, -1, 2, rects[:])
	testing.expect_value(t, serr, Text_Error.Bad_Range)
	testing.expect_value(t, n, 0)
}

@(test)
test_hit_selection_short_out :: proc(t: ^testing.T) {
	text := "abc ابج def"
	cs: [16]Cluster
	ad: [16]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lbuf: [2]Line
	rbuf: [6]Positioned_Run
	lay := hit_layout_(text, clusters, advances, {}, lbuf[:], rbuf[:])
	defer delete_paragraph_layout(&lay)
	sentinel := Selection_Rect{-1, -1, -1, -1, -1}
	rects: [1]Selection_Rect
	rects[0] = sentinel
	n, err := selection_rects_in_layout(lay, 0, len(text), rects[:])
	testing.expect_value(t, err, Text_Error.Buffer_Too_Small)
	testing.expect_value(t, n, 3)
	testing.expect_value(t, rects[0], sentinel)
}
