// Group text: real-font line shaping cache cases (seen lines and
// never-seen streams) measured and drawn through the real bridge.
package main

import "core:fmt"
import "core:time"
import "onaz:gfx/canvas"
import ui "onaz:ui"

TEXT_W :: 1920
TEXT_H :: 1080
TEXT_COLS_SEEN :: 20
TEXT_COLS_STREAM :: 4
TEXT_STREAM_BATCH :: 32
TEXT_STREAM_WARMUP :: 512

Text_Case_Kind :: enum {
	Measure_Seen,
	Draw_Seen,
	Measure_Stream,
	Draw_Stream,
}

Text_Script :: struct {
	slug:   string,
	format: string,
}

TEXT_SCRIPTS := [?]Text_Script{
	{slug = "latin", format = "Latin stream line %04d: the quick brown fox jumps over the lazy dog"},
	{slug = "bangla", format = "বাংলা প্রবাহের লাইন %04d: দ্রুত বাদামী শিয়াল লেজের উপর দিয়ে লাফিয়ে যায়"},
	{slug = "arabic", format = "سطر تدفق عربي %04d: الثعلب البني السريع يقفز فوق الكلب الكسول"},
}

TEXT_SEEN_COUNTS := [?]int{10, 200, 1000}

// text_is_draw reports whether a text case paints a canvas.
@(private)
text_is_draw :: proc(kind: Text_Case_Kind) -> bool {
	return kind == .Draw_Seen || kind == .Draw_Stream
}

// text_is_stream reports whether a text case consumes new lines.
@(private)
text_is_stream :: proc(kind: Text_Case_Kind) -> bool {
	return kind == .Measure_Stream || kind == .Draw_Stream
}

// text_measure_lines measures a slice of table lines and sums widths.
@(private, require_results)
text_measure_lines :: proc(
	iface: ui.Text_Iface,
	table: ^String_Table,
	style: ui.Text_Style,
	start, count: int,
) -> (sum: i64, ok: bool) {
	for i := start; i < start + count; i += 1 {
		w, _, err := iface.measure(iface.ctx, table.items[i], style)
		if err != nil {
			return 0, false
		}
		sum += i64(w)
	}
	return sum, true
}

// text_draw_lines paints a batch of table lines at grid positions.
@(private, require_results)
text_draw_lines :: proc(
	iface: ui.Text_Iface,
	c: ^canvas.Canvas,
	table: ^String_Table,
	style: ui.Text_Style,
	color: canvas.Color,
	start, count: int,
	xs, baselines, max_ws: []i32,
) -> bool {
	for i in 0 ..< count {
		_, err := iface.draw(
			iface.ctx, c, xs[i], baselines[i], table.items[start + i], style, color, max_ws[i],
		)
		if err != nil {
			return false
		}
	}
	return true
}

// text_run_frame runs one measured or drawn batch.
@(private, require_results)
text_run_frame :: proc(
	kind: Text_Case_Kind,
	iface: ui.Text_Iface,
	table: ^String_Table,
	style: ui.Text_Style,
	color: canvas.Color,
	surface: ^canvas.Canvas,
	start, count: int,
	xs, baselines, max_ws: []i32,
) -> (sum: i64, ok: bool) {
	if text_is_draw(kind) {
		return 0, text_draw_lines(iface, surface, table, style, color, start, count, xs, baselines, max_ws)
	}
	return text_measure_lines(iface, table, style, start, count)
}

// text_checksum_widths hashes measured widths for a deterministic checksum.
@(private, require_results)
text_checksum_widths :: proc(iface: ui.Text_Iface, table: ^String_Table, style: ui.Text_Style, start, count: int) -> (u64, bool) {
	h := FNV_OFFSET
	for i := start; i < start + count; i += 1 {
		w, _, err := iface.measure(iface.ctx, table.items[i], style)
		if err != nil {
			return 0, false
		}
		h = (h ~ u64(u32(w))) * FNV_PRIME
	}
	return h, true
}

// run_text_case runs one measure/draw seen/stream text case.
@(private, require_results)
run_text_case :: proc(
	kind: Text_Case_Kind,
	slug, format: string,
	count: int,
	frame_override: int,
	iface: ui.Text_Iface,
) -> (Result, bool) {
	res := result_make("text/%s", slug)
	name := result_name(&res)
	frames := frame_override if frame_override > 0 else DEFAULT_FRAMES
	style := ui.Text_Style{size_px = 13}
	_, _, line_h := iface.metrics(iface.ctx, style)
	if line_h <= 0 {
		line_h = 13
	}
	stream := text_is_stream(kind)
	drawing := text_is_draw(kind)
	warm_lines := TEXT_STREAM_WARMUP if stream else 0
	layout_n := TEXT_STREAM_BATCH if stream else count
	total_lines: int
	if stream {
		total_lines = warm_lines + frames * TEXT_STREAM_BATCH
	} else {
		total_lines = count
	}
	stride := 512 if stream else 32
	table: String_Table
	string_table_init(&table, total_lines, stride, context.allocator)
	defer string_table_destroy(&table, context.allocator)
	for i in 0 ..< total_lines {
		if !string_table_set(&table, i, format, i) {
			fail_case(name, "line fixture format failed")
			return res, false
		}
	}
	pixels: []u32
	if drawing {
		pixels = make([]u32, TEXT_W * TEXT_H, context.allocator)
		if pixels == nil {
			fail_case(name, "surface allocation failed")
			return res, false
		}
	}
	defer if pixels != nil {
		delete(pixels, context.allocator)
	}
	surface := canvas.canvas_make(pixels, TEXT_W, TEXT_H, TEXT_W) if drawing else canvas.Canvas{}
	xs := make([]i32, layout_n, context.allocator)
	defer delete(xs, context.allocator)
	baselines := make([]i32, layout_n, context.allocator)
	defer delete(baselines, context.allocator)
	max_ws := make([]i32, layout_n, context.allocator)
	defer delete(max_ws, context.allocator)
	cols := TEXT_COLS_STREAM if stream else TEXT_COLS_SEEN
	rows := (layout_n + cols - 1) / cols
	cell_w := i32(TEXT_W / cols)
	cell_h := i32(TEXT_H / max(rows, 1))
	if cell_w < 16 || cell_h < line_h {
		fail_case(name, "layout too small")
		return res, false
	}
	for i in 0 ..< layout_n {
		c := i % cols
		r := i / cols
		xs[i] = i32(c) * cell_w + 4
		baselines[i] = i32(r) * cell_h + (cell_h + line_h) / 2
		max_ws[i] = cell_w - 8
	}
	area_per_line := i64(cell_w - 8) * i64(line_h)
	samples := make([]f64, frames, context.allocator)
	defer delete(samples, context.allocator)
	white := canvas.rgba(255, 255, 255, 255)
	last_sum: i64
	if stream {
		for start := 0; start < warm_lines; start += TEXT_STREAM_BATCH {
			_, frame_ok := text_run_frame(
				kind, iface, &table, style, white, &surface, start, TEXT_STREAM_BATCH, xs, baselines, max_ws,
			)
			if !frame_ok {
				fail_case(name, "warmup failed")
				return res, false
			}
		}
		if drawing && !surface_nonzero(pixels) {
			fail_case(name, "warmup painted nothing")
			return res, false
		}
		for f in 0 ..< frames {
			start := warm_lines + f * TEXT_STREAM_BATCH
			t0 := time.tick_now()
			sum, frame_ok := text_run_frame(
				kind, iface, &table, style, white, &surface, start, TEXT_STREAM_BATCH, xs, baselines, max_ws,
			)
			samples[f] = time.duration_microseconds(time.tick_since(t0))
			if !frame_ok {
				fail_case(name, "timed frame failed")
				return res, false
			}
			last_sum = sum
		}
	} else {
		total := WARMUP_FRAMES + frames
		for f in 0 ..< total {
			t0 := time.tick_now()
			sum, frame_ok := text_run_frame(
				kind, iface, &table, style, white, &surface, 0, count, xs, baselines, max_ws,
			)
			elapsed := time.duration_microseconds(time.tick_since(t0))
			if !frame_ok {
				fail_case(name, "frame failed")
				return res, false
			}
			if f + 1 == WARMUP_FRAMES && drawing && !surface_nonzero(pixels) {
				fail_case(name, "painted nothing")
				return res, false
			}
			last_sum = sum
			if f >= WARMUP_FRAMES {
				samples[f - WARMUP_FRAMES] = elapsed
			}
		}
	}
	res.median_us, res.min_us, res.p99_us = finalize_timing(samples)
	if drawing {
		res.painted_px = i64(layout_n) * area_per_line
		res.checksum = checksum_pixels(pixels)
	} else {
		res.painted_px = last_sum
		check_start := warm_lines if stream else 0
		check_count := frames * TEXT_STREAM_BATCH if stream else count
		wsum, sum_ok := text_measure_lines(iface, &table, style, check_start, check_count)
		if !sum_ok || wsum <= 0 {
			fail_case(name, "measure produced no width")
			return res, false
		}
		cs, cs_ok := text_checksum_widths(iface, &table, style, check_start, check_count)
		if !cs_ok {
			fail_case(name, "measure checksum failed")
			return res, false
		}
		res.checksum = cs
	}
	return res, true
}

// text_filter_matches reports whether any text case name contains filter.
@(private, require_results)
text_filter_matches :: proc(filter: string) -> bool {
	if filter == "" {
		return true
	}
	slug_buf: [64]u8
	for kind in ([4]Text_Case_Kind{.Measure_Seen, .Draw_Seen, .Measure_Stream, .Draw_Stream}) {
		if kind == .Measure_Seen || kind == .Draw_Seen {
			prefix := "measure_seen" if kind == .Measure_Seen else "draw_seen"
			for count in TEXT_SEEN_COUNTS {
				s := fmt.bprintf(slug_buf[:], "%s/%d", prefix, count)
				probe := result_make("text/%s", s)
				if contains_text(result_name(&probe), filter) {
					return true
				}
			}
			continue
		}
		prefix := "measure_stream" if kind == .Measure_Stream else "draw_stream"
		for script in TEXT_SCRIPTS {
			s := fmt.bprintf(slug_buf[:], "%s/%s", prefix, script.slug)
			probe := result_make("text/%s", s)
			if contains_text(result_name(&probe), filter) {
				return true
			}
		}
	}
	area_names := [4]string{"text/area/500", "text/area/10000", "text/area/100000", "text/measure/500"}
	for probe_name in area_names {
		if contains_text(probe_name, filter) {
			return true
		}
	}
	return false
}

// run_text_cases runs every text case matching the filter.
@(private, require_results)
run_text_cases :: proc(
	iface: ui.Text_Iface,
	frame_override: int,
	filter: string,
	results: ^[dynamic]Result,
) -> bool {
	slug_buf: [64]u8
	for kind in ([4]Text_Case_Kind{.Measure_Seen, .Draw_Seen, .Measure_Stream, .Draw_Stream}) {
		if kind == .Measure_Seen || kind == .Draw_Seen {
			prefix := "measure_seen" if kind == .Measure_Seen else "draw_seen"
			for count in TEXT_SEEN_COUNTS {
				s := fmt.bprintf(slug_buf[:], "%s/%d", prefix, count)
				probe := result_make("text/%s", s)
				if !contains_text(result_name(&probe), filter) {
					continue
				}
				res, ok := run_text_case(kind, s, "Label %d", count, frame_override, iface)
				if !ok {
					return false
				}
				append(results, res)
			}
			continue
		}
		prefix := "measure_stream" if kind == .Measure_Stream else "draw_stream"
		for script in TEXT_SCRIPTS {
			s := fmt.bprintf(slug_buf[:], "%s/%s", prefix, script.slug)
			probe := result_make("text/%s", s)
			if !contains_text(result_name(&probe), filter) {
				continue
			}
			res, ok := run_text_case(kind, s, script.format, 0, frame_override, iface)
			if !ok {
				return false
			}
			append(results, res)
		}
	}
	areas := [3]struct {
		tag: string,
		n:   int,
	}{
		{"500", 500},
		{"10000", 10000},
		{"100000", 100000},
	}
	for a in areas {
		probe := result_make("text/area/%s", a.tag)
		if !contains_text(result_name(&probe), filter) {
			continue
		}
		res, ok := run_text_area_case(a.tag, a.n, frame_override, iface)
		if !ok {
			return false
		}
		append(results, res)
	}
	probe_measure := result_make("text/measure/500")
	if contains_text(result_name(&probe_measure), filter) {
		res, ok := run_text_measure_case("500", 500, frame_override, iface)
		if !ok {
			return false
		}
		append(results, res)
	}
	return true
}
