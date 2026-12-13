// Portable paragraph layout: hard breaks, soft wrapping, alignment
// and ellipsis over backend-resolved clusters (see runs.odin).
//
// The OS backend only shapes runs and reports per-cluster advances
// (shape_paragraph, one implementation per compile-time backend
// file); every decision here is portable Odin over flat caller data.
// Output lines and positioned run segments carry byte ranges, widths
// and baseline positions as values, never pointers into growing
// arrays. Runs stay in logical order with their bidi_level intact:
// visual reordering is T2's step over these same structs.
package text

import "core:unicode/utf8"

// Align is horizontal placement of a line inside max_width. Start is
// the zero value.
Align :: enum {
	Start,
	Center,
	End,
}

// Paragraph_Metrics is what a backend reports alongside advances:
// device-pixel sizes in the same unit as Paragraph_Opts.max_width.
Paragraph_Metrics :: struct {
	ellipsis_w:  i32, // advance of U+2026, for ellipsis truncation
	ascent:      i32, // first-line baseline offset from the top
	descent:     i32,
	line_height: i32,
}

// Paragraph_Opts controls layout_paragraph / layout_into. Zero opts
// mean one unwrapped line per hard-break segment at font line height.
Paragraph_Opts :: struct {
	max_width:   i32,  // 0 = unlimited (no soft wrapping)
	max_lines:   int,  // 0 = unlimited; extra content is truncated
	align:       Align,
	line_height: i32,  // 0 = Paragraph_Metrics.line_height
	ellipsis:    bool, // append U+2026 room on a truncated last line
}

// Line is one laid-out line. start/end are UTF-8 byte offsets of the
// visible content (trailing soft-break spaces and the hard-break
// cluster are excluded); width is device pixels including the
// ellipsis when ellipsized; x is the alignment offset; first_run and
// run_count locate this line's Positioned_Run segment. No ellipsis
// run is emitted: callers draw U+2026 at x + width - ellipsis_w.
Line :: struct {
	start, end:              int,
	width, baseline_y, x:     i32,
	first_run, run_count:     int,
	ellipsized:               bool,
}

// Positioned_Run is a line-clipped segment of a logical run (see
// runs.odin Run): a run crossing a soft or hard break appears once
// per line, with first_cluster/cluster_count clipped to the segment.
Positioned_Run :: struct {
	run:         Run,
	x, width:   i32,
	line:        int,
}

// Paragraph_Layout is the allocating result of layout_paragraph.
// lines/runs are allocated with the caller's allocator by
// layout_paragraph; release with delete_paragraph_layout.
Paragraph_Layout :: struct {
	lines:     [dynamic]Line,
	runs:      [dynamic]Positioned_Run,
	width:     i32, // max_width when set, else the longest line
	height:    i32, // line count times effective line height
	truncated: bool,
}

// effective_line_height resolves opts over metrics, falling back to
// ascent+descent so a zero metrics table still lays out sanely.
@(private)
effective_line_height :: proc(opts: Paragraph_Opts, m: Paragraph_Metrics) -> i32 {
	if opts.line_height > 0 {
		return opts.line_height
	}
	if m.line_height > 0 {
		return m.line_height
	}
	h := m.ascent + m.descent
	return h if h > 0 else 0
}

@(private)
aligned_x :: proc(align: Align, max_w, width: i32) -> i32 {
	if max_w <= 0 || width >= max_w {
		return 0
	}
	slack := max_w - width
	switch align {
	case .Start:
		return 0
	case .Center:
		return slack / 2
	case .End:
		return slack
	}
	return 0
}

// validate_layout_input checks advances/metrics/opts and that the
// clusters tile text exactly, mirroring build_runs validation.
@(private)
validate_layout_input :: proc(
	text: string,
	clusters: []Cluster,
	advances: []i32,
	m: Paragraph_Metrics,
	opts: Paragraph_Opts,
) -> Text_Error {
	if len(advances) != len(clusters) {
		return .Bad_Advance
	}
	if opts.max_lines < 0 || opts.line_height < 0 || opts.max_width < 0 ||
	   m.ellipsis_w < 0 || m.ascent < 0 || m.descent < 0 || m.line_height < 0 {
		return .Bad_Options
	}
	for a in advances {
		if a < 0 {
			return .Bad_Advance
		}
	}
	expected := 0
	for c in clusters {
		if c.start != expected || c.end <= c.start || c.end > len(text) {
			return .Bad_Span
		}
		if !utf8.valid_string(text[c.start:c.end]) {
			return .Invalid_Utf8
		}
		expected = c.end
	}
	if expected != len(text) {
		return .Bad_Span
	}
	return nil
}

// Line_Build is one scanner-produced line before alignment/baseline.
@(private)
Line_Build :: struct {
	first_c, end_c, next_c: int, // cluster range [first_c,end_c), next line starts at next_c
	width:                  i32, // content width, trailing spaces excluded
	hard:                   bool, // ended at a hard-break cluster
	pending_empty:          bool, // a trailing empty line follows
}

// build_line lays out clusters from start up to limit device pixels
// (0 = unlimited). It stops at a hard break, at the last allowed soft
// break that fits, or (emergency) at the last fitting cluster when no
// allowed break fits, so long words split between clusters only. A
// first cluster wider than limit is emitted alone, overflowing.
@(private)
build_line :: proc(text: string, clusters: []Cluster, advances: []i32, start: int, limit: i32) -> (b: Line_Build) {
	b.first_c = start
	b.end_c = start
	b.next_c = start
	width: i32 // includes tentative trailing spaces
	content_w: i32
	end_c := start
	best_end, best_next := start, start
	best_w: i32
	have_best := false
	fit_end, fit_next := start, start
	fit_w: i32
	have_fit := false
	for i := start; i < len(clusters); i += 1 {
		if cluster_is_hard_break(text, clusters[i]) {
			b.end_c = end_c
			b.width = content_w
			b.next_c = i + 1
			b.hard = true
			b.pending_empty = i + 1 >= len(clusters)
			return
		}
		adv := advances[i]
		space_cl := cluster_is_space(text, clusters[i])
		// Spaces are tentative (excluded from content width at a
		// break), so they never trigger a wrap by themselves; the
		// next content cluster triggers against the snapshot taken
		// after those spaces.
		if limit > 0 && !space_cl && width + adv > limit {
			if have_best {
				b.end_c = best_end
				b.width = best_w
				b.next_c = best_next
				return
			}
			if have_fit {
				b.end_c = fit_end
				b.width = fit_w
				b.next_c = fit_next
				return
			}
			if end_c > start {
				b.end_c = end_c
				b.width = content_w
				b.next_c = i
				return
			}
			b.end_c = i + 1
			b.width = adv
			b.next_c = i + 1
			return
		}
		width += adv
		if !space_cl {
			end_c = i + 1
			content_w = width
			fit_end, fit_w, fit_next = end_c, content_w, i + 1
			have_fit = true
		}
		if end_c > start && i + 1 < len(clusters) &&
		   can_break_between_clusters(text, clusters, i) {
			best_end, best_w, best_next = end_c, content_w, i + 1
			have_best = true
		}
	}
	b.end_c = end_c
	b.width = content_w
	b.next_c = len(clusters)
	return
}

// Line_Scan iterates build_line results with max_lines/ellipsis and
// trailing-empty-line handling. Deterministic: a fresh scan replays
// the same lines, which is how layout_into counts before it writes.
@(private)
Line_Scan :: struct {
	text:               string,
	clusters:           []Cluster,
	advances:           []i32,
	metrics:            Paragraph_Metrics,
	opts:               Paragraph_Opts,
	pos:                int,
	line_no:            int,
	pending_empty:      bool,
	skip_leading_space: bool,
	finished:           bool,
}

@(private)
scan_line :: proc(sc: ^Line_Scan, b: Line_Build, ellipsized: bool) -> (line: Line, ok: bool) {
	line.first_run = 0
	line.run_count = 0
	line.ellipsized = ellipsized
	line.width = b.width
	line.baseline_y = sc.metrics.ascent + i32(sc.line_no) * effective_line_height(sc.opts, sc.metrics)
	line.x = aligned_x(sc.opts.align, sc.opts.max_width, b.width)
	if b.first_c < len(sc.clusters) {
		line.start = sc.clusters[b.first_c].start
	} else {
		line.start = len(sc.text)
	}
	if b.end_c > b.first_c {
		line.end = sc.clusters[b.end_c - 1].end
	} else {
		line.end = line.start
	}
	return line, true
}

// scan_next_line returns the next line, or ok=false when done. The
// returned cluster range [first_c,end_c) is the line's content.
@(private)
scan_next_line :: proc(sc: ^Line_Scan) -> (line: Line, first_c, end_c: int, ok: bool) {
	if sc.finished {
		return {}, 0, 0, false
	}
	if sc.skip_leading_space {
		for sc.pos < len(sc.clusters) && cluster_is_space(sc.text, sc.clusters[sc.pos]) {
			sc.pos += 1
		}
		sc.skip_leading_space = false
	}
	if sc.pos >= len(sc.clusters) {
		sc.finished = true
		if sc.pending_empty && len(sc.clusters) > 0 {
			sc.pending_empty = false
			b := Line_Build{first_c = sc.pos, end_c = sc.pos, next_c = sc.pos}
			line, _ = scan_line(sc, b, false)
			return line, sc.pos, sc.pos, true
		}
		return {}, 0, 0, false
	}
	start := sc.pos
	b := build_line(sc.text, sc.clusters, sc.advances, start, sc.opts.max_width)
	is_last := sc.opts.max_lines > 0 && sc.line_no == sc.opts.max_lines - 1
	remainder := b.next_c < len(sc.clusters) || b.pending_empty
	if is_last && remainder {
		sc.finished = true
		if sc.opts.ellipsis {
			if sc.opts.max_width > 0 && sc.metrics.ellipsis_w > sc.opts.max_width {
				eb := Line_Build{first_c = start, end_c = start, next_c = b.next_c}
				line, _ = scan_line(sc, eb, true)
				return line, start, start, true
			}
			limit2: i32 = 0
			if sc.opts.max_width > 0 {
				limit2 = sc.opts.max_width - sc.metrics.ellipsis_w
			}
			b = build_line(sc.text, sc.clusters, sc.advances, start, limit2)
			b.width += sc.metrics.ellipsis_w
			line, _ = scan_line(sc, b, true)
			return line, b.first_c, b.end_c, true
		}
		line, _ = scan_line(sc, b, false)
		return line, b.first_c, b.end_c, true
	}
	line, _ = scan_line(sc, b, false)
	sc.pos = b.next_c
	sc.pending_empty = b.pending_empty
	sc.skip_leading_space = !b.hard
	sc.line_no += 1
	return line, b.first_c, b.end_c, true
}

@(private)
count_segment_runs :: proc(clusters: []Cluster, first_c, end_c: int) -> int {
	count := 0
	for i := first_c; i < end_c; i += 1 {
		if i == first_c {
			count += 1
			continue
		}
		p, c := clusters[i - 1], clusters[i]
		if c.script != p.script || c.bidi_level != p.bidi_level || c.font != p.font {
			count += 1
		}
	}
	return count
}

// fill_segment_runs writes the line's run segments into out at
// offset, grouping exactly like build_runs but clipped to the line.
@(private)
fill_segment_runs :: proc(
	clusters: []Cluster,
	advances: []i32,
	first_c, end_c: int,
	line: Line,
	line_idx: int,
	out: []Positioned_Run,
	offset: int,
) -> int {
	written := 0
	x := line.x
	i := first_c
	for i < end_c {
		j := i + 1
		group_w := advances[i]
		for j < end_c {
			p, c := clusters[j - 1], clusters[j]
			if c.script != p.script || c.bidi_level != p.bidi_level || c.font != p.font {
				break
			}
			group_w += advances[j]
			j += 1
		}
		out[offset + written] = Positioned_Run {
			run = Run {
				start = clusters[i].start,
				end = clusters[j - 1].end,
				first_cluster = i,
				cluster_count = j - i,
				script = clusters[i].script,
				bidi_level = clusters[i].bidi_level,
				font = clusters[i].font,
			},
			x = x,
			width = group_w,
			line = line_idx,
		}
		x += group_w
		written += 1
		i = j
	}
	return written
}

// layout_into is the portable no-allocation core. clusters tile text
// (see README backend requirements; hard-break runes must be their
// own cluster) and advances[i] is cluster i's device-pixel width.
// On success line_count/run_count are written. If either out slice
// is too small (nil is the counting idiom), the required counts are
// returned with Buffer_Too_Small and both outs are untouched.
// Validation (Bad_Span, Invalid_Utf8, Bad_Advance, Bad_Options)
// runs before the size check, so it is reported even with a nil out.
// No allocation; runs in logical order at two deterministic passes.
@(require_results)
layout_into :: proc(
	text: string,
	clusters: []Cluster,
	advances: []i32,
	metrics: Paragraph_Metrics,
	opts: Paragraph_Opts,
	out_lines: []Line,
	out_runs: []Positioned_Run,
) -> (line_count, run_count: int, err: Text_Error) {
	if verr := validate_layout_input(text, clusters, advances, metrics, opts); verr != nil {
		return 0, 0, verr
	}
	sc := Line_Scan{text = text, clusters = clusters, advances = advances, metrics = metrics, opts = opts}
	for {
		_, fc, ec, ok := scan_next_line(&sc)
		if !ok {
			break
		}
		line_count += 1
		run_count += count_segment_runs(clusters, fc, ec)
	}
	if line_count > len(out_lines) || run_count > len(out_runs) {
		return line_count, run_count, .Buffer_Too_Small
	}
	sc = {}
	sc.text, sc.clusters, sc.advances = text, clusters, advances
	sc.metrics, sc.opts = metrics, opts
	line_i, run_i := 0, 0
	for {
		line, fc, ec, ok := scan_next_line(&sc)
		if !ok {
			break
		}
		line.first_run = run_i
		n := fill_segment_runs(clusters, advances, fc, ec, line, line_i, out_runs, run_i)
		line.run_count = n
		out_lines[line_i] = line
		line_i += 1
		run_i += n
	}
	return line_i, run_i, nil
}

// layout_paragraph shapes text through the compile-time backend for
// Engine (HarfBuzz on Linux, Unsupported stub elsewhere, DirectWrite
// later) and lays it out with the portable core. The result is
// allocated with allocator; release it with
// delete_paragraph_layout. One-line measure/draw are unchanged.
@(require_results)
layout_paragraph :: proc(
	e: ^Engine,
	text: string,
	opts: Paragraph_Opts,
	allocator := context.allocator,
) -> (out: Paragraph_Layout, err: Error) {
	clusters, advances, metrics, serr := shape_paragraph(e, text, allocator)
	if serr != nil {
		return {}, serr
	}
	defer delete(clusters, allocator)
	defer delete(advances, allocator)
	line_count, run_count, terr := layout_into(text, clusters, advances, metrics, opts, nil, nil)
	if terr != nil && terr != .Buffer_Too_Small {
		return {}, terr
	}
	lines := make([dynamic]Line, line_count, line_count, allocator) or_return
	runs, runs_err := make([dynamic]Positioned_Run, run_count, run_count, allocator)
	if runs_err != nil {
		delete(lines)
		return {}, runs_err
	}
	lc, _, terr2 := layout_into(text, clusters, advances, metrics, opts, lines[:], runs[:])
	if terr2 != nil {
		delete(lines)
		delete(runs)
		return {}, terr2
	}
	truncated := false
	if opts.max_lines > 0 {
		uncapped := opts
		uncapped.max_lines = 0
		ulines, _, uerr := layout_into(text, clusters, advances, metrics, uncapped, nil, nil)
		truncated = uerr == .Buffer_Too_Small && ulines > lc
	}
	width := opts.max_width
	if width <= 0 {
		for l in lines {
			if l.width > width {
				width = l.width
			}
		}
	}
	height := i32(lc) * effective_line_height(opts, metrics)
	return Paragraph_Layout{lines, runs, width, height, truncated}, nil
}

// delete_paragraph_layout releases a layout_paragraph result and
// resets it to the valid zero value. Safe on a zero layout.
delete_paragraph_layout :: proc(l: ^Paragraph_Layout) {
	if l == nil {
		return
	}
	delete(l.lines)
	delete(l.runs)
	l^ = {}
}
