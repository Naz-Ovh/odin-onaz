// Portable paragraph layout: hard breaks, soft wrapping, alignment
// and ellipsis over backend-resolved clusters (see runs.odin).
//
// The OS backend only shapes runs and reports per-cluster advances
// (shape_paragraph, one implementation per compile-time backend
// file); every decision here is portable Odin over flat caller data.
// Output lines and positioned run segments carry byte ranges, widths
// and baseline positions as values, never pointers into growing
// arrays. Bidi levels are resolved in portable Odin (bidi.odin);
// runs split at level changes and are returned in visual order
// per line (UAX #9 rule L2), each carrying its resolved level.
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
	direction:   Paragraph_Direction, // paragraph direction; Auto = P2/P3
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
	// Per-line height and ascent: the maximum over the line's
	// runs. layout_into sets both to the uniform metrics values;
	// layout_into_styled sets the styled maxima (empty lines use
	// the uniform metrics). Zero in a manually built line.
	height, ascent:          i32,
}

// Positioned_Run is a line-clipped segment of a logical run (see
// runs.odin Run): a run crossing a soft or hard break appears once
// per line, with first_cluster/cluster_count clipped to the segment.
// Runs are in visual order per line; level is the resolved bidi
// embedding level (the same value as run.bidi_level here).
Positioned_Run :: struct {
	run:         Run,
	x, width:   i32,
	line:        int,
	level:       u8,
	// Resolved style of the segment (layout_into_styled and
	// layout_paragraph_styled); zero for plain layout_into.
	style:       Text_Style,
}

// Paragraph_Layout is the allocating result of layout_paragraph.
// lines/runs are allocated with the caller's allocator by
// layout_paragraph; release with delete_paragraph_layout.
Paragraph_Layout :: struct {
	lines:     [dynamic]Line,
	runs:      [dynamic]Positioned_Run,
	width:     i32, // max_width when set, else the longest line
	height:    i32, // sum of line heights (uniform: count times line height)
	truncated: bool,
	// Owned copies of the backend clusters and per-cluster advances
	// that produced lines/runs, so hit testing (hit.odin) can map
	// points to byte offsets at cluster granularity. Empty in a
	// manually built layout; the hit procs then accept explicit
	// clusters/advances instead. Released by delete_paragraph_layout.
	clusters:    [dynamic]Cluster,
	advances:    [dynamic]i32,
	// Per-cluster resolved styles stored by the styled entry
	// points (empty for plain layout_paragraph). Released by
	// delete_paragraph_layout.
	styles:      [dynamic]Text_Style,
	line_height: i32, // effective line height used for lines
	ascent:      i32, // metrics ascent (first baseline), for caret y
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
aligned_x :: proc(align: Align, max_w, width: i32, rtl := false) -> i32 {
	if max_w <= 0 || width >= max_w {
		return 0
	}
	slack := max_w - width
	switch align {
	case .Start:
		return slack if rtl else 0
	case .Center:
		return slack / 2
	case .End:
		return 0 if rtl else slack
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
	cluster_levels:     []u8, // per-cluster resolved levels (may be nil)
	cluster_para:       []u8, // per-cluster paragraph levels (may be nil)
	cluster_styles:     []Text_Style, // per-cluster styles (styled core; may be nil)
	cluster_metrics:    []Paragraph_Metrics, // per-cluster metrics (styled core; may be nil)
	line_top:           i32, // cumulative top of the next line (styled core)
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
	if sc.cluster_metrics != nil {
		// Styled core: this line's ascent/height are the maxima
		// over its clusters (uniform metrics on an empty line),
		// and baselines accumulate line tops.
		line.ascent = sc.metrics.ascent
		line.height = effective_line_height(sc.opts, sc.metrics)
		for ci := b.first_c; ci < b.end_c; ci += 1 {
			cm := sc.cluster_metrics[ci]
			if cm.ascent > line.ascent {
				line.ascent = cm.ascent
			}
			ch := effective_line_height({}, cm)
			if ch > line.height {
				line.height = ch
			}
		}
		line.baseline_y = sc.line_top + line.ascent
	} else {
		line.ascent = sc.metrics.ascent
		line.height = effective_line_height(sc.opts, sc.metrics)
		line.baseline_y = sc.metrics.ascent + i32(sc.line_no) * effective_line_height(sc.opts, sc.metrics)
	}
	rtl := false
	if sc.cluster_para != nil && len(sc.cluster_para) > 0 {
		pi := b.first_c
		if pi >= len(sc.cluster_para) {
			pi = len(sc.cluster_para) - 1
		}
		rtl = sc.cluster_para[pi] % 2 == 1
	}
	line.x = aligned_x(sc.opts.align, sc.opts.max_width, b.width, rtl)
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
			sc.line_top += line.height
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
				sc.line_top += line.height
				return line, start, start, true
			}
			limit2: i32 = 0
			if sc.opts.max_width > 0 {
				limit2 = sc.opts.max_width - sc.metrics.ellipsis_w
			}
			b = build_line(sc.text, sc.clusters, sc.advances, start, limit2)
			b.width += sc.metrics.ellipsis_w
			line, _ = scan_line(sc, b, true)
			sc.line_top += line.height
			return line, b.first_c, b.end_c, true
		}
		line, _ = scan_line(sc, b, false)
		sc.line_top += line.height
		return line, b.first_c, b.end_c, true
	}
	line, _ = scan_line(sc, b, false)
	sc.line_top += line.height
	sc.pos = b.next_c
	sc.pending_empty = b.pending_empty
	sc.skip_leading_space = !b.hard
	sc.line_no += 1
	return line, b.first_c, b.end_c, true
}

@(private)
cluster_level_at :: proc(clusters: []Cluster, levels: []u8, i: int) -> u8 {
	if i < len(levels) {
		return levels[i]
	}
	return clusters[i].bidi_level
}

@(private)
count_segment_runs :: proc(clusters: []Cluster, levels: []u8, styles: []Text_Style, first_c, end_c: int) -> int {
	count := 0
	for i := first_c; i < end_c; i += 1 {
		if i == first_c {
			count += 1
			continue
		}
		p, c := clusters[i - 1], clusters[i]
		if c.script != p.script || cluster_level_at(clusters, levels, i) != cluster_level_at(clusters, levels, i - 1) || c.font != p.font || (styles != nil && !styles_equal(styles[i], styles[i - 1])) {
			count += 1
		}
	}
	return count
}

// resolve_cluster_levels_for_layout resolves per-rune levels for
// text and maps them onto clusters (see cluster_bidi_from_runes).
// Arrays come from the temp allocator (layout_into's callers free
// it per batch, as with backend shaping scratch); allocation
// failure reports as Buffer_Too_Small.
@(private)
resolve_cluster_levels_for_layout :: proc(
	text: string,
	clusters: []Cluster,
	dir: Paragraph_Direction,
) -> ([]u8, []u8, Text_Error) {
	n_runes := utf8.rune_count_in_string(text)
	rune_levels, merr := make([]u8, n_runes, context.temp_allocator)
	if merr != nil {
		return nil, nil, .Buffer_Too_Small
	}
	defer delete(rune_levels, context.temp_allocator)
	rune_para, perr := make([]u8, n_runes, context.temp_allocator)
	if perr != nil {
		return nil, nil, .Buffer_Too_Small
	}
	defer delete(rune_para, context.temp_allocator)
	if _, rerr := resolve_bidi_into(text, dir, rune_levels, rune_para); rerr != nil {
		return nil, nil, rerr
	}
	levels, lerr := make([]u8, len(clusters), context.temp_allocator)
	if lerr != nil {
		return nil, nil, .Buffer_Too_Small
	}
	para, paerr := make([]u8, len(clusters), context.temp_allocator)
	if paerr != nil {
		delete(levels, context.temp_allocator)
		return nil, nil, .Buffer_Too_Small
	}
	cluster_bidi_from_runes(text, clusters, rune_levels, rune_para, levels, para)
	return levels, para, nil
}

// fill_segment_runs writes the line's run segments into out at
// offset, grouping like build_runs (script, resolved level, font)
// but clipped to the line. Segments are logical here; the caller
// reorders them visually and assigns x afterwards.
@(private)
fill_segment_runs :: proc(
	clusters: []Cluster,
	levels: []u8,
	styles: []Text_Style,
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
			if c.script != p.script || cluster_level_at(clusters, levels, j) != cluster_level_at(clusters, levels, j - 1) || c.font != p.font || (styles != nil && !styles_equal(styles[j], styles[j - 1])) {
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
				bidi_level = cluster_level_at(clusters, levels, i),
				font = clusters[i].font,
			},
			x = x,
			width = group_w,
			line = line_idx,
			level = cluster_level_at(clusters, levels, i),
			style = styles[i] if styles != nil else Text_Style{},
		}
		x += group_w
		written += 1
		i = j
	}
	return written
}

// reorder_positioned_runs applies UAX #9 rule L2 to one line's
// runs (already grouped at a single level each) and reassigns x
// left to right from the first run's current x. No odd level
// leaves the order untouched.
@(private)
reorder_positioned_runs :: proc(runs: []Positioned_Run) {
	max_level, lowest_odd := 0, 0
	for r in runs {
		if int(r.level) > max_level {
			max_level = int(r.level)
		}
		if r.level % 2 == 1 && (lowest_odd == 0 || int(r.level) < lowest_odd) {
			lowest_odd = int(r.level)
		}
	}
	start_x: i32
	if len(runs) > 0 {
		start_x = runs[0].x
	}
	if lowest_odd > 0 {
		for lvl := max_level; lvl >= lowest_odd; lvl -= 1 {
			i := 0
			for i < len(runs) {
				if int(runs[i].level) < lvl {
					i += 1
					continue
				}
				j := i + 1
				for j < len(runs) && int(runs[j].level) >= lvl {
					j += 1
				}
				for a, b := i, j - 1; a < b; a, b = a + 1, b - 1 {
					runs[a], runs[b] = runs[b], runs[a]
				}
				i = j
			}
		}
	}
	if len(runs) > 0 {
		x := start_x
		for i in 0 ..< len(runs) {
			runs[i].x = x
			x += runs[i].width
		}
	}
}

// layout_into is the portable core. clusters tile text
// (see README backend requirements; hard-break runes must be their
// own cluster) and advances[i] is cluster i's device-pixel width.
// On success line_count/run_count are written. If either out slice
// is too small (nil is the counting idiom), the required counts are
// returned with Buffer_Too_Small and both outs are untouched.
// Validation (Bad_Span, Invalid_Utf8, Bad_Advance, Bad_Options)
// runs before the size check, so it is reported even with a nil out.
// Cluster bidi_level fields are ignored: levels are resolved from
// text here (opts.direction), split runs at level changes, and
// runs come out in visual order per line. Scratch (per-rune and
// per-cluster level arrays) comes from the temp allocator; the
// outs themselves are caller-owned and never allocated. Two
// deterministic passes over the same scan.
@(require_results)
layout_into_ex :: proc(
	text: string,
	clusters: []Cluster,
	advances: []i32,
	metrics: Paragraph_Metrics,
	cluster_styles: []Text_Style,
	cluster_metrics: []Paragraph_Metrics,
	opts: Paragraph_Opts,
	out_lines: []Line,
	out_runs: []Positioned_Run,
) -> (line_count, run_count: int, err: Text_Error) {
	if verr := validate_layout_input(text, clusters, advances, metrics, opts); verr != nil {
		return 0, 0, verr
	}
	if cluster_styles != nil && len(cluster_styles) != len(clusters) {
		return 0, 0, .Bad_Advance
	}
	if cluster_metrics != nil {
		if len(cluster_metrics) != len(clusters) {
			return 0, 0, .Bad_Options
		}
		for cm in cluster_metrics {
			if cm.ellipsis_w < 0 || cm.ascent < 0 || cm.descent < 0 || cm.line_height < 0 {
				return 0, 0, .Bad_Options
			}
		}
	}
	if cluster_styles != nil {
		for st in cluster_styles {
			if serr := validate_style(st); serr != nil {
				return 0, 0, serr
			}
		}
	}
	cluster_levels, cluster_para, berr := resolve_cluster_levels_for_layout(text, clusters, opts.direction)
	if berr != nil {
		return 0, 0, berr
	}
	defer delete(cluster_levels, context.temp_allocator)
	defer delete(cluster_para, context.temp_allocator)
	sc := Line_Scan{text = text, clusters = clusters, advances = advances, metrics = metrics, opts = opts, cluster_levels = cluster_levels, cluster_para = cluster_para, cluster_styles = cluster_styles, cluster_metrics = cluster_metrics}
	for {
		_, fc, ec, ok := scan_next_line(&sc)
		if !ok {
			break
		}
		line_count += 1
		run_count += count_segment_runs(clusters, cluster_levels, cluster_styles, fc, ec)
	}
	if line_count > len(out_lines) || run_count > len(out_runs) {
		return line_count, run_count, .Buffer_Too_Small
	}
	sc = {}
	sc.text, sc.clusters, sc.advances = text, clusters, advances
	sc.cluster_levels, sc.cluster_para = cluster_levels, cluster_para
	sc.cluster_styles, sc.cluster_metrics = cluster_styles, cluster_metrics
	sc.metrics, sc.opts = metrics, opts
	line_i, run_i := 0, 0
	for {
		line, fc, ec, ok := scan_next_line(&sc)
		if !ok {
			break
		}
		line.first_run = run_i
		n := fill_segment_runs(clusters, cluster_levels, cluster_styles, advances, fc, ec, line, line_i, out_runs, run_i)
		reorder_positioned_runs(out_runs[run_i:run_i + n])
		line.run_count = n
		out_lines[line_i] = line
		line_i += 1
		run_i += n
	}
	return line_i, run_i, nil
}

// layout_into is the portable core without styles; see
// layout_into_styled (styled.odin) for the styled variant.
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
	return layout_into_ex(text, clusters, advances, metrics, nil, nil, opts, out_lines, out_runs)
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
	return finish_paragraph_layout(text, clusters, advances, metrics, nil, nil, opts, allocator)
}

// finish_paragraph_layout lays out shaped clusters through
// layout_into_ex (with per-cluster styles/metrics when given),
// stores owned copies of clusters/advances/styles, and sums the
// per-line heights into the result. Shared by layout_paragraph
// and layout_paragraph_styled.
@(private, require_results)
finish_paragraph_layout :: proc(
	text: string,
	clusters: []Cluster,
	advances: []i32,
	metrics: Paragraph_Metrics,
	cluster_styles: []Text_Style,
	cluster_metrics: []Paragraph_Metrics,
	opts: Paragraph_Opts,
	allocator := context.allocator,
) -> (out: Paragraph_Layout, err: Error) {
	line_count, run_count, terr := layout_into_ex(text, clusters, advances, metrics, cluster_styles, cluster_metrics, opts, nil, nil)
	if terr != nil && terr != .Buffer_Too_Small {
		return {}, terr
	}
	lines := make([dynamic]Line, line_count, line_count, allocator) or_return
	runs, runs_err := make([dynamic]Positioned_Run, run_count, run_count, allocator)
	if runs_err != nil {
		delete(lines)
		return {}, runs_err
	}
	lc, _, terr2 := layout_into_ex(text, clusters, advances, metrics, cluster_styles, cluster_metrics, opts, lines[:], runs[:])
	if terr2 != nil {
		delete(lines)
		delete(runs)
		return {}, terr2
	}
	truncated := false
	if opts.max_lines > 0 {
		uncapped := opts
		uncapped.max_lines = 0
		ulines, _, uerr := layout_into_ex(text, clusters, advances, metrics, cluster_styles, cluster_metrics, uncapped, nil, nil)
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
	height: i32
	max_line_h := effective_line_height(opts, metrics)
	for l in lines {
		height += l.height
		if l.height > max_line_h {
			max_line_h = l.height
		}
	}
	stored_clusters, sc_err := make([dynamic]Cluster, len(clusters), len(clusters), allocator)
	if sc_err != nil {
		delete(lines)
		delete(runs)
		return {}, sc_err
	}
	copy(stored_clusters[:], clusters)
	stored_advances, sa_err := make([dynamic]i32, len(advances), len(advances), allocator)
	if sa_err != nil {
		delete(lines)
		delete(runs)
		delete(stored_clusters)
		return {}, sa_err
	}
	copy(stored_advances[:], advances)
	stored_styles := [dynamic]Text_Style{}
	if cluster_styles != nil {
		ss, ss_err := make([dynamic]Text_Style, len(cluster_styles), len(cluster_styles), allocator)
		if ss_err != nil {
			delete(lines)
			delete(runs)
			delete(stored_clusters)
			delete(stored_advances)
			return {}, ss_err
		}
		copy(ss[:], cluster_styles)
		stored_styles = ss
	}
	ascent := metrics.ascent
	if len(lines) > 0 {
		ascent = lines[0].ascent
	}
	return Paragraph_Layout {
		lines = lines,
		runs = runs,
		width = width,
		height = height,
		truncated = truncated,
		clusters = stored_clusters,
		advances = stored_advances,
		styles = stored_styles,
		line_height = max_line_h,
		ascent = ascent,
	}, nil
}
// delete_paragraph_layout releases a layout_paragraph result and
// resets it to the valid zero value. Safe on a zero layout.
delete_paragraph_layout :: proc(l: ^Paragraph_Layout) {
	if l == nil {
		return
	}
	delete(l.lines)
	delete(l.runs)
	delete(l.clusters)
	delete(l.advances)
	delete(l.styles)
	l^ = {}
}
