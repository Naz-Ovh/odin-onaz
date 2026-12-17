package main

import "core:fmt"
import "core:os"
import "core:time"
import "onaz:term"
import "onaz:term/widget"

FULL_80_ITERS :: 1500
FULL_200_ITERS :: 300
SMALL_1_ITERS :: 40000
SMALL_LINE_ITERS :: 10000
SMALL_10_ITERS :: 10000
UNCHANGED_ITERS :: 40000
DASH_ITERS :: 1200
PARSER_ITERS :: 4000

Result :: struct {
	name:      string,
	grid:      string,
	bytes:     f64,
	wall_ns:   f64,
	cpu_ns:    f64,
	fps:       f64,
	peak_kib:  int,
	note:      string,
}


current_peak_rss_kb :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil || len(data) == 0 {
			return 0
		}
		defer delete(data)
		needle := "VmHWM:"
		for i := 0; i + len(needle) <= len(data); i += 1 {
			match := true
			for j in 0 ..< len(needle) {
				if data[i + j] != needle[j] {
					match = false
					break
				}
			}
			if !match {
				continue
			}
			k := i + len(needle)
			for k < len(data) && (data[k] == ' ' || data[k] == '\t') {
				k += 1
			}
			v := 0
			for k < len(data) && data[k] >= '0' && data[k] <= '9' {
				v = v * 10 + int(data[k] - '0')
				k += 1
			}
			return v
		}
		return 0
	} else {
		return 0
	}
}

reset_peak_rss :: proc() {
	when ODIN_OS == .Linux {
		_ = os.write_entire_file("/proc/self/clear_refs", []u8{'5', '\n'})
	}
}

now_wall_ns :: proc(start, end: time.Tick) -> f64 {
	return time.duration_seconds(time.tick_diff(start, end)) * 1.0e9
}

FULL_LINE :: "row 000  full-screen redraw payload 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz !@#$%^&*()_+-=[]{}|;:,.<>?/~`'\" 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz"

fill_full_screen :: proc(s: ^term.Screen) {
	term.screen_clear(s)
	text := FULL_LINE
	n := min(s.width, len(text))
	for y in 0 ..< s.height {
		_ = term.screen_print_str(s, 0, y, text[:n])
	}
}

bench_full_redraw :: proc(width, height, iters: int, grid: string) -> Result {
	res := Result{name = "full redraw", grid = grid}
	s: term.Screen
	if err := term.screen_init(&s, width, height); err != term.Error.None {
		return res
	}
	defer term.screen_destroy(&s)
	out := make([]u8, width * height * 64 + 256)
	defer delete(out)
	opts := term.Render_Options{sync_output = true, cursor_visible = false}
	total := 0
	fill_full_screen(&s)
	_ = term.screen_invalidate(&s)
	_, _ = term.render_diff(&s, out, opts)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for _ in 0 ..< iters {
		fill_full_screen(&s)
		_ = term.screen_invalidate(&s)
		n, err := term.render_diff(&s, out, opts)
		if err != term.Error.None {
			return res
		}
		total += n
	}
	wall_ns := now_wall_ns(sw, time.tick_now())
	cpu_s := self_cpu_seconds() - cpu0
	res.bytes = f64(total) / f64(iters)
	res.wall_ns = wall_ns / f64(iters)
	res.cpu_ns = cpu_s * 1.0e9 / f64(iters)
	res.fps = f64(iters) / max(wall_ns * 1.0e-9, 1.0e-12)
	res.peak_kib = current_peak_rss_kb()
	return res
}

prepare_incremental :: proc(s: ^term.Screen, out: []u8, opts: term.Render_Options) {
	fill_full_screen(s)
	_, _ = term.render_diff(s, out, opts)
}

bench_incremental :: proc(mode: string, iters: int) -> Result {
	width, height := 80, 24
	res := Result{name = mode, grid = "80x24"}
	s: term.Screen
	if err := term.screen_init(&s, width, height); err != term.Error.None {
		return res
	}
	defer term.screen_destroy(&s)
	out := make([]u8, width * height * 64 + 256)
	defer delete(out)
	opts := term.Render_Options{sync_output = true, cursor_visible = true, cursor_x = 0, cursor_y = 23}
	prepare_incremental(&s, out, opts)
	lines := [4]string{
		"status: incremental line update alpha 0123456789 payload .........................",
		"status: incremental line update bravo 0123456789 payload .........................",
		"status: incremental line update delta 0123456789 payload .........................",
		"status: incremental line update omega 0123456789 payload .........................",
	}
	total := 0
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for i in 0 ..< iters {
		switch mode {
		case "1 cell":
			ch := "A" if i % 2 == 0 else "B"
			_ = term.screen_set_cell(&s, 10, 5, ch)
		case "1 line":
			_ = term.screen_print_str(&s, 0, 8, lines[i % len(lines)])
		case "10 cells":
			ch := "x" if i % 2 == 0 else "y"
			for c in 0 ..< 10 {
				_ = term.screen_set_cell(&s, 4 + c * 5, 12, ch)
			}
		}
		n, err := term.render_diff(&s, out, opts)
		if err != term.Error.None {
			return res
		}
		total += n
	}
	wall_ns := now_wall_ns(sw, time.tick_now())
	cpu_s := self_cpu_seconds() - cpu0
	res.bytes = f64(total) / f64(iters)
	res.wall_ns = wall_ns / f64(iters)
	res.cpu_ns = cpu_s * 1.0e9 / f64(iters)
	res.fps = f64(iters) / max(wall_ns * 1.0e-9, 1.0e-12)
	res.peak_kib = current_peak_rss_kb()
	return res
}

bench_unchanged :: proc(iters: int) -> Result {
	width, height := 80, 24
	res := Result{name = "unchanged frame", grid = "80x24"}
	s: term.Screen
	if err := term.screen_init(&s, width, height); err != term.Error.None {
		return res
	}
	defer term.screen_destroy(&s)
	out := make([]u8, width * height * 64 + 256)
	defer delete(out)
	opts := term.Render_Options{sync_output = true, cursor_visible = false}
	prepare_incremental(&s, out, opts)
	total := 0
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for _ in 0 ..< iters {
		n, err := term.render_diff(&s, out, opts)
		if err != term.Error.None {
			return res
		}
		total += n
	}
	wall_ns := now_wall_ns(sw, time.tick_now())
	cpu_s := self_cpu_seconds() - cpu0
	res.bytes = f64(total) / f64(iters)
	res.wall_ns = wall_ns / f64(iters)
	res.cpu_ns = cpu_s * 1.0e9 / f64(iters)
	res.fps = f64(iters) / max(wall_ns * 1.0e-9, 1.0e-12)
	res.peak_kib = current_peak_rss_kb()
	res.note = "0 bytes expected"
	return res
}

dashboard_draw :: proc(s: ^term.Screen, tick: int) {
	w, h := s.width, s.height
	area := widget.Rect{0, 0, w, h}
	rows: [3]widget.Rect
	row_constraints := [3]widget.Constraint{widget.Length(8), widget.Fill(1), widget.Length(3)}
	_, ok := widget.layout_split(area, .Vertical, row_constraints[:], rows[:])
	if !ok {
		return
	}
	style := term.Style{fg = term.Color{kind = .Index, r = 7}}
	accent := term.Style{fg = term.Color{kind = .RGB, r = 255, g = 180, b = 40}, flags = {.Bold}}
	headers_arr := [3]string{"PID", "CPU", "Command"}
	row_cells := [5][3]string{
		{"1", "0.2", "init"},
		{"42", "1.7", "termd"},
		{"77", "0.5", "worker-a"},
		{"88", "2.1", "worker-b"},
		{"101", "0.0", "idle"},
	}
	row_views := [5][]string{
		row_cells[0][:], row_cells[1][:], row_cells[2][:], row_cells[3][:], row_cells[4][:],
	}
	widths := [3]widget.Constraint{widget.Constraint(widget.Percentage(30)), widget.Length(8), widget.Fill(1)}
	tbl := widget.Table{
		headers = headers_arr[:],
		rows = row_views[:],
		widths = widths[:],
		header_style = accent,
		style = style,
		highlight_style = accent,
		block = widget.Block{borders = .Rounded, title = "Tasks"},
	}
	tstate := widget.Table_State{selected = tick % 5}
	widget.table_render(s, rows[0], tbl, &tstate)

	cols: [3]widget.Rect
	col_constraints := [3]widget.Constraint{widget.Percentage(55), widget.Fill(1), widget.Length(1)}
	_, ok = widget.layout_split(rows[1], .Horizontal, col_constraints[:], cols[:])
	if !ok {
		return
	}
	items_arr := [5]string{"boot complete", "renderer online", "input parser ready", "fuzz corpus loaded", "idle"}
	items := items_arr[:]
	lst := widget.List{
		items = items,
		highlight_symbol = "> ",
		highlight_style = accent,
		style = style,
		block = widget.Block{borders = .Plain, title = "Logs"},
	}
	lstate := widget.List_State{selected = tick % len(items)}
	widget.list_render(s, cols[0], lst, &lstate)

	panel_rects: [3]widget.Rect
	panel_constraints := [3]widget.Constraint{widget.Length(1), widget.Length(1), widget.Fill(1)}
	_, ok = widget.layout_split(cols[1], .Vertical, panel_constraints[:], panel_rects[:])
	if !ok {
		return
	}
	vals := [8]u64{3, 8, 5, 12, 9, 15, 7, 11}
	vals[min(7, tick % 8)] += u64(tick % 5)
	widget.sparkline_render(s, panel_rects[0], widget.Sparkline{values = vals[:], style = accent})
	widget.gauge_render(s, panel_rects[1], widget.Gauge{
		ratio = f64(20 + tick % 70) / 100.0,
		label = "load",
		filled_style = accent,
		unfilled_style = style,
	})
	widget.paragraph_render(s, panel_rects[2], widget.Paragraph{
		text = "Dashboard summary text wraps across the panel width with a changing scroll offset.",
		wrap = true,
		scroll = tick % 2,
		style = style,
		block = widget.Block{borders = .Plain, title = "Summary"},
	})
	widget.scrollbar_render(s, cols[2], widget.Scrollbar{
		orientation = .Vertical,
		content_len = 100,
		viewport_len = 20,
		position = tick * 3 % 81,
		thumb_style = accent,
	})

	summary := widget.Paragraph{
		text = "all widgets rendered into one frame each tick",
		wrap = false,
		style = style,
		block = widget.Block{borders = .Rounded, title = "Status"},
	}
	widget.paragraph_render(s, rows[2], summary)
}

bench_dashboard :: proc(iters: int) -> Result {
	width, height := 80, 24
	res := Result{name = "dashboard widgets", grid = "80x24"}
	s: term.Screen
	if err := term.screen_init(&s, width, height); err != term.Error.None {
		return res
	}
	defer term.screen_destroy(&s)
	out := make([]u8, width * height * 64 + 256)
	defer delete(out)
	opts := term.Render_Options{sync_output = true, cursor_visible = false}
	term.screen_clear(&s)
	dashboard_draw(&s, 0)
	_, _ = term.render_diff(&s, out, opts)
	total := 0
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for i in 0 ..< iters {
		term.screen_clear(&s)
		dashboard_draw(&s, i)
		n, err := term.render_diff(&s, out, opts)
		if err != term.Error.None {
			return res
		}
		total += n
	}
	wall_ns := now_wall_ns(sw, time.tick_now())
	cpu_s := self_cpu_seconds() - cpu0
	res.bytes = f64(total) / f64(iters)
	res.wall_ns = wall_ns / f64(iters)
	res.cpu_ns = cpu_s * 1.0e9 / f64(iters)
	res.fps = f64(iters) / max(wall_ns * 1.0e-9, 1.0e-12)
	res.peak_kib = current_peak_rss_kb()
	return res
}

PARSER_STREAM :: "abc\r\n\t\x1b[A\x1b[1;5C\x1bOP\x1b[15;2~\x1b[97;5u\x1b[97;1:2u\x1b[<0;10;20M\x1b[<64;1;1M\x1b[200~hello paste\x1b[201~中😀e\u0301\x1b]0;title\x07\x1b[?25l"

parse_stream :: proc(p: ^term.Parser, data: []u8) -> int {
	events := 0
	rest := data
	guard := 0
	for len(rest) > 0 && guard < len(data) * 4 + 64 {
		guard += 1
		_, n, ok := term.parser_next(p, rest)
		if n <= 0 || n > len(rest) {
			break
		}
		if ok {
			events += 1
		}
		rest = rest[n:]
	}
	return events
}

bench_parser :: proc(iters: int) -> Result {
	res := Result{name = "input parser", grid = "mixed stream"}
	data := transmute([]u8)string(PARSER_STREAM)
	p: term.Parser
	term.parser_init(&p)
	_ = parse_stream(&p, data)
	events := 0
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for _ in 0 ..< iters {
		term.parser_init(&p)
		events += parse_stream(&p, data)
	}
	wall_ns := now_wall_ns(sw, time.tick_now())
	cpu_s := self_cpu_seconds() - cpu0
	if events <= 0 {
		return res
	}
	res.bytes = f64(len(data))
	res.wall_ns = wall_ns / f64(iters)
	res.cpu_ns = cpu_s * 1.0e9 / f64(iters)
	res.fps = f64(iters) / max(wall_ns * 1.0e-9, 1.0e-12)
	res.peak_kib = current_peak_rss_kb()
	res.note = fmt.aprintf("%d bytes/pass", len(data))
	return res
}

print_result :: proc(r: Result) {
	fmt.printfln(
		"%-18s  %-10s  %11.1f  %11.1f  %11.1f  %11.1f  %9d  %s",
		r.name,
		r.grid,
		r.bytes,
		r.wall_ns,
		r.cpu_ns,
		r.fps,
		r.peak_kib,
		r.note,
	)
}

main :: proc() {
	fmt.println("term benchmark: odin -o:speed, bytes/frame, wall and CPU ns/frame, peak VmHWM RSS")
	fmt.printfln(
		"iterations: full80=%d full200=%d small1=%d line=%d cells10=%d unchanged=%d dashboard=%d parser=%d",
		FULL_80_ITERS, FULL_200_ITERS, SMALL_1_ITERS, SMALL_LINE_ITERS,
		SMALL_10_ITERS, UNCHANGED_ITERS, DASH_ITERS, PARSER_ITERS,
	)
	fmt.println("Scenario            Grid        Bytes/frame    Wall ns/f   CPU ns/f        FPS   VmHWM KiB  Notes")
	fmt.println("------------------  ----------  -----------  -----------  ----------  ----------  ---------  -------------------")
	results := [8]Result{
		bench_full_redraw(80, 24, FULL_80_ITERS, "80x24"),
		bench_full_redraw(200, 50, FULL_200_ITERS, "200x50"),
		bench_incremental("1 cell", SMALL_1_ITERS),
		bench_incremental("1 line", SMALL_LINE_ITERS),
		bench_incremental("10 cells", SMALL_10_ITERS),
		bench_unchanged(UNCHANGED_ITERS),
		bench_dashboard(DASH_ITERS),
		bench_parser(PARSER_ITERS),
	}
	ok := true
	for r in results {
		if r.wall_ns <= 0 {
			ok = false
		}
		print_result(r)
	}
	if !ok {
		fmt.eprintln("one or more benchmark scenarios failed")
		os.exit(1)
	}
}
