// Tests for layout, widgets and interactive prompt state machines.
package widget

import "core:testing"
import "onaz:term"

@(private)
bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private)
key_event :: proc(code: term.Key_Code) -> term.Event {
	return term.Event(term.Key_Event{code = code})
}

@(private)
char_event :: proc(r: rune) -> term.Event {
	return term.Event(term.Key_Event{code = .Char, r = r})
}

@(private)
paste_event :: proc(data: []u8) -> term.Event {
	return term.Event(term.Paste_Event{data = data})
}

@(private)
row_text :: proc(s: ^term.Screen, y: int, buf: []u8) -> string {
	n := 0
	if y < 0 || y >= s.height {
		return ""
	}
	for x in 0 ..< s.width {
		c := &s.back[y*s.width+x]
		if int(c.width) == 0 {
			continue
		}
		t := term.cell_text(c)
		for i in 0 ..< len(t) {
			if n < len(buf) {
				buf[n] = t[i]
				n += 1
			}
		}
	}
	return string(buf[:n])
}

@(private)
expect_row :: proc(t: ^testing.T, s: ^term.Screen, y: int, want: string) {
	buf: [512]u8
	testing.expect_value(t, row_text(s, y, buf[:]), want)
}

@(private)
expect_rect :: proc(t: ^testing.T, got, want: Rect) {
	testing.expect_value(t, got.x, want.x)
	testing.expect_value(t, got.y, want.y)
	testing.expect_value(t, got.w, want.w)
	testing.expect_value(t, got.h, want.h)
}

@(private)
expect_cell :: proc(t: ^testing.T, s: ^term.Screen, x, y: int, want: string) {
	if x < 0 || y < 0 || x >= s.width || y >= s.height {
		testing.fail_now(t, "cell out of screen")
	}
	testing.expect_value(t, term.cell_text(&s.back[y*s.width+x]), want)
}

@(private)
non_empty_validator :: proc(v: string) -> bool {
	return len(v) > 0
}

@(test)
test_rect_helpers :: proc(t: ^testing.T) {
	r := Rect{2, 3, 4, 5}
	testing.expect(t, !rect_empty(r))
	testing.expect_value(t, rect_empty(Rect{0, 0, 0, 5}), true)
	testing.expect_value(t, rect_empty(Rect{0, 0, 5, -1}), true)
	testing.expect(t, rect_contains(r, 2, 3))
	testing.expect(t, rect_contains(r, 5, 7))
	testing.expect(t, !rect_contains(r, 6, 7))
	testing.expect(t, !rect_contains(r, 2, 8))
	expect_rect(t, rect_inner(r, 1), Rect{3, 4, 2, 3})
	expect_rect(t, rect_inner(Rect{0, 0, 1, 1}, 3), Rect{1, 1, 0, 0})
	expect_rect(t, rect_intersect(Rect{0, 0, 5, 5}, Rect{3, 2, 5, 5}), Rect{3, 2, 2, 3})
	testing.expect(t, rect_empty(rect_intersect(Rect{0, 0, 2, 2}, Rect{2, 0, 2, 2})))
	testing.expect(t, rect_empty(rect_intersect(Rect{0, 0, 0, 4}, Rect{0, 0, 4, 4})))
}

@(test)
test_layout_split_all_constraints :: proc(t: ^testing.T) {
	area := Rect{0, 0, 100, 10}
	out: [4]Rect
	c1 := [2]Constraint{Constraint(Length(20)), Constraint(Length(30))}
	cnt, ok := layout_split(area, .Horizontal, c1[:], out[:2])
	testing.expect(t, ok)
	testing.expect_value(t, cnt, 2)
	expect_rect(t, out[0], Rect{0, 0, 20, 10})
	expect_rect(t, out[1], Rect{20, 0, 30, 10})

	c2 := [2]Constraint{Constraint(Percentage(25)), Constraint(Percentage(75))}
	_, ok = layout_split(Rect{0, 0, 20, 1}, .Horizontal, c2[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 5, 1})
	expect_rect(t, out[1], Rect{5, 0, 15, 1})

	c3 := [2]Constraint{Constraint(Ratio{1, 3}), Constraint(Ratio{2, 3})}
	_, ok = layout_split(Rect{0, 0, 9, 2}, .Horizontal, c3[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 3, 2})
	expect_rect(t, out[1], Rect{3, 0, 6, 2})

	c4 := [2]Constraint{Constraint(Min(5)), Constraint(Fill(1))}
	_, ok = layout_split(Rect{0, 0, 10, 1}, .Horizontal, c4[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 8, 1})
	expect_rect(t, out[1], Rect{8, 0, 2, 1})

	c5 := [2]Constraint{Constraint(Fill(1)), Constraint(Fill(3))}
	_, ok = layout_split(Rect{0, 0, 8, 1}, .Horizontal, c5[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 2, 1})
	expect_rect(t, out[1], Rect{2, 0, 6, 1})

	c6 := [2]Constraint{Constraint(Max(5)), Constraint(Min(0))}
	_, ok = layout_split(Rect{0, 0, 10, 1}, .Horizontal, c6[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 5, 1})
	expect_rect(t, out[1], Rect{5, 0, 5, 1})

	c7 := [3]Constraint{Constraint(Length(3)), Constraint(Min(2)), Constraint(Fill(1))}
	_, ok = layout_split(Rect{0, 0, 15, 1}, .Horizontal, c7[:], out[:3])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 3, 1})
	expect_rect(t, out[1], Rect{3, 0, 7, 1})
	expect_rect(t, out[2], Rect{10, 0, 5, 1})
}

@(test)
test_layout_split_direction_and_spacing :: proc(t: ^testing.T) {
	area := Rect{2, 3, 10, 8}
	out: [3]Rect
	c := [2]Constraint{Constraint(Length(2)), Constraint(Min(0))}
	_, ok := layout_split(area, .Vertical, c[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{2, 3, 10, 2})
	expect_rect(t, out[1], Rect{2, 5, 10, 6})

	cs := [2]Constraint{Constraint(Length(3)), Constraint(Min(0))}
	_, ok = layout_split(Rect{0, 0, 10, 4}, .Horizontal, cs[:], out[:2], 1)
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 3, 4})
	expect_rect(t, out[1], Rect{4, 0, 6, 4})

	cs3 := [3]Constraint{Constraint(Length(4)), Constraint(Length(4)), Constraint(Length(4))}
	_, ok = layout_split(Rect{0, 0, 20, 1}, .Horizontal, cs3[:], out[:3], 2)
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 4, 1})
	expect_rect(t, out[1], Rect{6, 0, 4, 1})
	expect_rect(t, out[2], Rect{12, 0, 4, 1})
}

@(test)
test_layout_split_zero_tiny_and_invalid :: proc(t: ^testing.T) {
	out: [4]Rect
	empty: [0]Constraint
	cnt, ok := layout_split(Rect{0, 0, 10, 10}, .Horizontal, empty[:], out[:])
	testing.expect(t, ok)
	testing.expect_value(t, cnt, 0)

	c2 := [2]Constraint{Constraint(Length(5)), Constraint(Length(5))}
	cnt, ok = layout_split(Rect{0, 0, 10, 10}, .Horizontal, c2[:], out[:1])
	testing.expect(t, !ok)
	testing.expect_value(t, cnt, 0)

	bad := [1]Constraint{Constraint(Ratio{1, 0})}
	_, ok = layout_split(Rect{0, 0, 10, 1}, .Horizontal, bad[:], out[:1])
	testing.expect(t, !ok)
	bad2 := [1]Constraint{Constraint(Ratio{-1, 2})}
	_, ok = layout_split(Rect{0, 0, 10, 1}, .Horizontal, bad2[:], out[:1])
	testing.expect(t, !ok)

	_, ok = layout_split(Rect{0, 0, 0, 0}, .Horizontal, c2[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 0, 0})
	expect_rect(t, out[1], Rect{0, 0, 0, 0})

	_, ok = layout_split(Rect{-2, -3, -4, -5}, .Vertical, c2[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{-2, -3, 0, 0})

	_, ok = layout_split(Rect{0, 0, 1, 1}, .Horizontal, c2[:], out[:2])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 1, 1})
	expect_rect(t, out[1], Rect{1, 0, 0, 1})

	overflow := [3]Constraint{Constraint(Length(8)), Constraint(Length(8)), Constraint(Min(5))}
	_, ok = layout_split(Rect{0, 0, 10, 1}, .Horizontal, overflow[:], out[:3])
	testing.expect(t, ok)
	expect_rect(t, out[0], Rect{0, 0, 5, 1})
	expect_rect(t, out[1], Rect{5, 0, 0, 1})
	expect_rect(t, out[2], Rect{5, 0, 5, 1})

	spaced := [3]Constraint{Constraint(Length(1)), Constraint(Length(1)), Constraint(Length(1))}
	_, ok = layout_split(Rect{0, 0, 5, 1}, .Horizontal, spaced[:], out[:3], 10)
	testing.expect(t, ok)
	for r in out[:3] {
		testing.expect_value(t, r.w, 0)
	}
}

@(test)
test_clear_and_block :: proc(t: ^testing.T) {
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 20, 8), term.Error.None)
	defer term.screen_destroy(&s)

	style := term.Style{bg = term.Color{kind = .Index, r = 2}}
	clear(&s, Rect{-2, -2, 5, 4}, style)
	testing.expect(t, term.cell_text(&s.back[0]) == " ")
	testing.expect(t, s.back[0].style == style)
	testing.expect(t, s.back[1*20+2].style == style)
	testing.expect(t, s.back[2*20].style != style)
	testing.expect(t, s.back[1*20+3].style != style)

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	blk := Block{
		borders = .Plain,
		title = "Hi",
		padding = Padding{left = 1, right = 2, top = 1, bottom = 1},
		style = style,
	}
	inner := block_render(&s, Rect{1, 1, 10, 5}, blk)
	expect_rect(t, inner, Rect{3, 3, 5, 1})
	expect_cell(t, &s, 1, 1, "┌")
	expect_cell(t, &s, 10, 1, "┐")
	expect_cell(t, &s, 1, 5, "└")
	expect_cell(t, &s, 10, 5, "┘")
	expect_cell(t, &s, 3, 1, "H")
	expect_cell(t, &s, 4, 1, "i")
	expect_cell(t, &s, 1, 3, "│")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	rounded := Block{borders = .Rounded}
	block_render(&s, Rect{0, 0, 4, 3}, rounded)
	expect_cell(t, &s, 0, 0, "╭")
	expect_cell(t, &s, 3, 0, "╮")
	double := Block{borders = .Double}
	block_render(&s, Rect{5, 0, 4, 3}, double)
	expect_cell(t, &s, 5, 0, "╔")
	expect_cell(t, &s, 6, 0, "═")
	thick := Block{borders = .Thick}
	block_render(&s, Rect{10, 0, 4, 3}, thick)
	expect_cell(t, &s, 10, 0, "┏")
	expect_cell(t, &s, 10, 1, "┃")

	// Tiny and clipped blocks stay within the screen.
	block_render(&s, Rect{0, 6, 1, 1}, Block{borders = .Plain})
	expect_cell(t, &s, 0, 6, "┌")
	block_render(&s, Rect{-3, -3, 2, 2}, Block{borders = .Plain})
	block_render(&s, Rect{18, 6, 6, 4}, Block{borders = .Plain})
}

@(test)
test_paragraph_wrap_align_scroll :: proc(t: ^testing.T) {
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 10, 4), term.Error.None)
	defer term.screen_destroy(&s)

	paragraph_render(&s, Rect{0, 0, 10, 1}, Paragraph{text = "abc"})
	expect_row(t, &s, 0, "abc       ")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	paragraph_render(&s, Rect{0, 0, 10, 1}, Paragraph{text = "ab", alignment = .Center})
	expect_row(t, &s, 0, "    ab    ")
	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	paragraph_render(&s, Rect{0, 0, 10, 1}, Paragraph{text = "ab", alignment = .Right})
	expect_row(t, &s, 0, "        ab")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	paragraph_render(&s, Rect{0, 0, 7, 3}, Paragraph{text = "hello world", wrap = true})
	expect_row(t, &s, 0, "hello     ")
	expect_row(t, &s, 1, "world     ")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	paragraph_render(&s, Rect{0, 0, 4, 3}, Paragraph{text = "中文字", wrap = true})
	expect_cell(t, &s, 0, 0, "中")
	testing.expect_value(t, int(s.back[1].width), 0)
	expect_cell(t, &s, 2, 0, "文")
	expect_cell(t, &s, 0, 1, "字")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	paragraph_render(&s, Rect{0, 0, 5, 2}, Paragraph{text = "a\nb\nc", scroll = 1})
	expect_row(t, &s, 0, "b         ")
	expect_row(t, &s, 1, "c         ")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	bp := Block{borders = .Plain, padding = Padding{left = 1, right = 1}}
	paragraph_render(&s, Rect{0, 0, 8, 4}, Paragraph{text = "xy", block = bp})
	expect_cell(t, &s, 0, 0, "┌")
	expect_cell(t, &s, 2, 1, "x")
	expect_cell(t, &s, 3, 1, "y")

	// Partially off-screen and zero/tiny areas clip without panicking.
	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	paragraph_render(&s, Rect{-2, 0, 4, 1}, Paragraph{text = "abcd"})
	expect_row(t, &s, 0, "cd        ")
	paragraph_render(&s, Rect{1, 3, 0, 0}, Paragraph{text = "no"})
	paragraph_render(&s, Rect{8, 3, 10, 5}, Paragraph{text = "clip"})
	expect_cell(t, &s, 8, 3, "c")
	expect_cell(t, &s, 9, 3, "l")
}

@(test)
test_list_and_tabs :: proc(t: ^testing.T) {
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 12, 4), term.Error.None)
	defer term.screen_destroy(&s)

	hl := term.Style{bg = term.Color{kind = .Index, r = 4}}
	list := List{
		items = {"one", "two", "three"},
		highlight_symbol = "> ",
		highlight_style = hl,
	}
	state := List_State{selected = 2, offset = 0}
	list_render(&s, Rect{0, 0, 10, 2}, list, &state)
	testing.expect_value(t, state.offset, 1)
	expect_row(t, &s, 0, "  two       ")
	expect_row(t, &s, 1, "> three     ")
	testing.expect(t, s.back[1*12+0].style == hl)
	testing.expect(t, s.back[1*12+3].style == hl)
	state.selected = 0
	list_render(&s, Rect{0, 0, 10, 2}, list, &state)
	testing.expect_value(t, state.offset, 0)
	expect_row(t, &s, 0, "> one       ")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	tabs := Tabs{
		titles = {"One", "Two", "Three"},
		selected = 1,
		divider = " | ",
		highlight_style = hl,
	}
	tabs_render(&s, Rect{0, 0, 12, 1}, tabs)
	expect_row(t, &s, 0, "One | Two | ")
	testing.expect(t, s.back[8].style == hl)
	testing.expect(t, s.back[0].style != hl)
}

@(test)
test_table_render :: proc(t: ^testing.T) {
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 12, 5), term.Error.None)
	defer term.screen_destroy(&s)

	hl := term.Style{bg = term.Color{kind = .Index, r = 6}}
	table := Table{
		headers = {"A", "BB"},
		rows = {{"1", "22"}, {"33", "4"}, {"5", "6"}},
		widths = {Constraint(Length(3)), Constraint(Min(0))},
		column_spacing = 1,
		highlight_symbol = ">",
		highlight_style = hl,
		block = Block{borders = .Plain},
	}
	state := Table_State{selected = 1, offset = 0}
	table_render(&s, Rect{0, 0, 11, 5}, table, &state)
	// Inner area is 9x3 at (1,1): one header row plus two body rows.
	testing.expect_value(t, state.offset, 0)
	expect_cell(t, &s, 0, 0, "┌")
	expect_cell(t, &s, 2, 1, "A")
	expect_cell(t, &s, 6, 1, "B")
	expect_cell(t, &s, 2, 2, "1")
	expect_cell(t, &s, 6, 2, "2")
	expect_cell(t, &s, 1, 3, ">")
	expect_cell(t, &s, 2, 3, "3")
	expect_cell(t, &s, 6, 3, "4")
	testing.expect(t, s.back[3*12+2].style == hl)
	testing.expect(t, s.back[3*12+1].style == hl)
	state.selected = 2
	table_render(&s, Rect{0, 0, 11, 5}, table, &state)
	testing.expect_value(t, state.offset, 1)
	expect_cell(t, &s, 2, 2, "3")
	expect_cell(t, &s, 2, 3, "5")
}

@(test)
test_gauge_sparkline_bar_scrollbar :: proc(t: ^testing.T) {
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 12, 6), term.Error.None)
	defer term.screen_destroy(&s)

	fill_style_c := term.Style{bg = term.Color{kind = .Index, r = 1}}
	unfill_style := term.Style{bg = term.Color{kind = .Index, r = 2}}
	gauge_render(&s, Rect{0, 0, 10, 1}, Gauge{
		ratio = 0.5,
		label = "50%",
		filled_style = fill_style_c,
		unfilled_style = unfill_style,
	})
	expect_row(t, &s, 0, "   50%      ")
	testing.expect(t, s.back[0].style == fill_style_c)
	testing.expect(t, s.back[3].style == fill_style_c)
	testing.expect(t, s.back[5].style == unfill_style)
	testing.expect(t, s.back[9].style == unfill_style)

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	line_gauge_render(&s, Rect{0, 1, 8, 1}, Line_Gauge{ratio = 0.5})
	expect_row(t, &s, 1, "━━━━────    ")
	line_gauge_render(&s, Rect{0, 2, 8, 1}, Line_Gauge{ratio = 0.5, label = "ok"})
	expect_row(t, &s, 2, "━━━ok───    ")
	line_gauge_render(&s, Rect{0, 3, 4, 1}, Line_Gauge{ratio = 2})

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	sparkline_render(&s, Rect{0, 0, 8, 1}, Sparkline{values = {0, 1, 2, 3, 4, 5, 6, 7}})
	expect_row(t, &s, 0, "▁▂▃▄▅▆▇█    ")
	sparkline_render(&s, Rect{0, 1, 2, 1}, Sparkline{values = {1, 2, 3, 4}})
	expect_row(t, &s, 1, "▆█          ")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	bc := Bar_Chart{bars = {{"A", 2}, {"B", 4}}}
	bar_chart_render(&s, Rect{0, 0, 3, 4}, bc)
	expect_row(t, &s, 0, " █          ")
	expect_row(t, &s, 2, "██          ")
	expect_row(t, &s, 3, "AB          ")
	bc2 := Bar_Chart{bars = {{"Mon", 1}, {"Tue", 2}}}
	bar_chart_render(&s, Rect{0, 0, 6, 3}, bc2)
	expect_row(t, &s, 0, "    █       ")
	expect_row(t, &s, 1, " █  █       ")
	expect_row(t, &s, 2, "MonTue      ")

	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	scrollbar_render(&s, Rect{0, 0, 1, 6}, Scrollbar{
		orientation = .Vertical,
		content_len = 100,
		viewport_len = 20,
		position = 40,
	})
	expect_cell(t, &s, 0, 1, "│")
	expect_cell(t, &s, 0, 2, "█")
	expect_cell(t, &s, 0, 3, "│")
	scrollbar_render(&s, Rect{0, 1, 10, 1}, Scrollbar{
		orientation = .Horizontal,
		content_len = 50,
		viewport_len = 10,
		position = 25,
	})
	expect_row(t, &s, 1, "─────██───  ")
}

@(test)
test_widgets_tiny_and_negative_areas :: proc(t: ^testing.T) {
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 6, 4), term.Error.None)
	defer term.screen_destroy(&s)
	areas := [?]Rect{
		{},
		{0, 0, 1, 1},
		{-5, -5, 3, 3},
		{4, 2, 100, 100},
		{2, 2, -4, -4},
	}
	list := List{items = {"a", "b"}}
	list_state := List_State{selected = 1}
	table := Table{headers = {"h"}, rows = {{"r"}}, widths = {Constraint(Min(0))}}
	table_state := Table_State{selected = 0}
	bars := Bar_Chart{bars = {{"x", 1}}}
	for area in areas {
		paragraph_render(&s, area, Paragraph{text = "hello\nworld", wrap = true})
		list_render(&s, area, list, &list_state)
		table_render(&s, area, table, &table_state)
		tabs_render(&s, area, Tabs{titles = {"a", "b"}})
		gauge_render(&s, area, Gauge{ratio = 0.5, label = "x"})
		line_gauge_render(&s, area, Line_Gauge{ratio = 0.5})
		sparkline_render(&s, area, Sparkline{values = {1, 2}})
		bar_chart_render(&s, area, bars)
		scrollbar_render(&s, area, Scrollbar{content_len = 10, viewport_len = 2, position = 3})
	}
	testing.expect(t, true)
}

@(test)
test_text_prompt_events :: proc(t: ^testing.T) {
	p: Text_Prompt
	text_prompt_init(&p, "Name: ", false, nil)
	testing.expect_value(t, p.status, Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, char_event('A')), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, char_event('b')), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, char_event('中')), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, char_event('😀')), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_value(&p), "Ab中😀")

	testing.expect_value(t, text_prompt_handle_event(&p, key_event(.Backspace)), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_value(&p), "Ab中")
	testing.expect_value(t, text_prompt_handle_event(&p, key_event(.Left)), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, char_event('X')), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_value(&p), "AbX中")
	testing.expect_value(t, text_prompt_handle_event(&p, key_event(.Delete)), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_value(&p), "AbX")
	testing.expect_value(t, text_prompt_handle_event(&p, key_event(.Home)), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, key_event(.Right)), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, char_event('_')), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_value(&p), "A_bX")
	testing.expect_value(t, text_prompt_handle_event(&p, key_event(.End)), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_handle_event(&p, paste_event(bytes_of(" hi中\n"))), Prompt_Status.Active)
	testing.expect_value(t, text_prompt_value(&p), "A_bX hi中")
	testing.expect_value(t, text_prompt_handle_event(&p, key_event(.Enter)), Prompt_Status.Submitted)
	testing.expect_value(t, text_prompt_handle_event(&p, char_event('z')), Prompt_Status.Submitted)
	testing.expect_value(t, text_prompt_value(&p), "A_bX hi中")

	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 24, 2), term.Error.None)
	defer term.screen_destroy(&s)
	text_prompt_render(&s, Rect{0, 0, 24, 1}, &p)
	expect_row(t, &s, 0, "Name: A_bX hi中         ")
	testing.expect(t, s.cursor_visible)
	testing.expect_value(t, s.cursor_x, 15)
	testing.expect_value(t, s.cursor_y, 0)

	pw: Text_Prompt
	text_prompt_init(&pw, "Pass: ", true)
	text_prompt_handle_event(&pw, char_event('s'))
	text_prompt_handle_event(&pw, char_event('e'))
	text_prompt_handle_event(&pw, char_event('c'))
	text_prompt_render(&s, Rect{0, 1, 24, 1}, &pw)
	expect_row(t, &s, 1, "Pass: ***               ")

	cancel: Text_Prompt
	text_prompt_init(&cancel, "> ")
	testing.expect_value(t, text_prompt_handle_event(&cancel, key_event(.Escape)), Prompt_Status.Cancelled)
	testing.expect_value(t, text_prompt_handle_event(&cancel, key_event(.Enter)), Prompt_Status.Cancelled)

	valid: Text_Prompt
	text_prompt_init(&valid, "> ", false, non_empty_validator)
	testing.expect_value(t, text_prompt_handle_event(&valid, key_event(.Enter)), Prompt_Status.Active)
	testing.expect(t, valid.invalid)
	text_prompt_handle_event(&valid, char_event('x'))
	testing.expect(t, !valid.invalid)
	testing.expect_value(t, text_prompt_handle_event(&valid, key_event(.Enter)), Prompt_Status.Submitted)
}

@(test)
test_confirm_prompt_events :: proc(t: ^testing.T) {
	p: Confirm_Prompt
	confirm_prompt_init(&p, "Continue?")
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 20, 2), term.Error.None)
	defer term.screen_destroy(&s)
	confirm_prompt_render(&s, Rect{0, 0, 20, 1}, &p)
	expect_row(t, &s, 0, "Continue? Yes/No    ")
	testing.expect(t, s.back[14].style.flags & {.Reverse} != {})

	testing.expect_value(t, confirm_prompt_handle_event(&p, char_event('y')), Prompt_Status.Submitted)
	testing.expect_value(t, p.value, true)
	confirm_prompt_render(&s, Rect{0, 1, 20, 1}, &p)
	expect_row(t, &s, 1, "Continue? Yes/No    ")
	testing.expect(t, s.back[1*20+10].style.flags & {.Reverse} != {})

	q: Confirm_Prompt
	confirm_prompt_init(&q, "Delete?")
	testing.expect_value(t, confirm_prompt_handle_event(&q, char_event('n')), Prompt_Status.Submitted)
	testing.expect_value(t, q.value, false)

	toggle: Confirm_Prompt
	confirm_prompt_init(&toggle, "Ok?")
	testing.expect_value(t, confirm_prompt_handle_event(&toggle, key_event(.Right)), Prompt_Status.Active)
	testing.expect_value(t, toggle.value, true)
	testing.expect_value(t, confirm_prompt_handle_event(&toggle, key_event(.Enter)), Prompt_Status.Submitted)
	testing.expect_value(t, toggle.value, true)

	esc: Confirm_Prompt
	confirm_prompt_init(&esc, "Esc?")
	testing.expect_value(t, confirm_prompt_handle_event(&esc, key_event(.Escape)), Prompt_Status.Cancelled)
}

@(test)
test_select_prompt_events :: proc(t: ^testing.T) {
	p: Select_Prompt
	select_prompt_init(&p, "Pick", {"apple", "banana", "cherry"})
	testing.expect_value(t, select_prompt_handle_event(&p, key_event(.Down)), Prompt_Status.Active)
	testing.expect_value(t, p.selected, 1)
	testing.expect_value(t, select_prompt_handle_event(&p, key_event(.Down)), Prompt_Status.Active)
	testing.expect_value(t, p.selected, 2)
	testing.expect_value(t, select_prompt_handle_event(&p, key_event(.Down)), Prompt_Status.Active)
	testing.expect_value(t, p.selected, 2)
	testing.expect_value(t, select_prompt_handle_event(&p, key_event(.Up)), Prompt_Status.Active)
	testing.expect_value(t, p.selected, 1)

	// Filter "an" leaves only banana selected.
	select_prompt_handle_event(&p, char_event('a'))
	select_prompt_handle_event(&p, char_event('n'))
	testing.expect_value(t, p.selected, 1)

	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 20, 4), term.Error.None)
	defer term.screen_destroy(&s)
	select_prompt_render(&s, Rect{0, 0, 20, 4}, &p)
	expect_row(t, &s, 0, "Pick an             ")
	expect_row(t, &s, 1, "> banana            ")
	expect_row(t, &s, 2, "                    ")
	testing.expect_value(t, select_prompt_handle_event(&p, key_event(.Enter)), Prompt_Status.Submitted)
	testing.expect_value(t, p.selected, 1)

	f: Select_Prompt
	select_prompt_init(&f, "Pick", {"apple", "banana", "cherry"})
	select_prompt_handle_event(&f, char_event('e'))
	select_prompt_handle_event(&f, key_event(.Down))
	testing.expect_value(t, f.selected, 2)
	select_prompt_handle_event(&f, key_event(.Up))
	testing.expect_value(t, f.selected, 0)
	select_prompt_handle_event(&f, key_event(.Backspace))
	testing.expect_value(t, f.filter_len, 0)
	// No match cannot submit.
	select_prompt_handle_event(&f, char_event('z'))
	select_prompt_handle_event(&f, char_event('z'))
	testing.expect_value(t, select_prompt_handle_event(&f, key_event(.Enter)), Prompt_Status.Active)

	esc: Select_Prompt
	select_prompt_init(&esc, "X", {"a"})
	testing.expect_value(t, select_prompt_handle_event(&esc, key_event(.Escape)), Prompt_Status.Cancelled)

	opts := [10]string{"0", "1", "2", "3", "4", "5", "6", "7", "8", "9"}
	scroll: Select_Prompt
	select_prompt_init(&scroll, "N", opts[:])
	scroll.selected = 5
	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	select_prompt_render(&s, Rect{0, 0, 12, 4}, &scroll)
	expect_row(t, &s, 0, "N                   ")
	expect_row(t, &s, 1, "  3                 ")
	expect_row(t, &s, 2, "  4                 ")
	expect_row(t, &s, 3, "> 5                 ")
}

@(test)
test_multi_select_prompt_events :: proc(t: ^testing.T) {
	opts := [3]string{"alpha", "beta", "gamma"}
	flags := [3]bool{false, false, false}
	p: Multi_Select_Prompt
	multi_select_prompt_init(&p, "Pick one or more", opts[:], flags[:])
	s: term.Screen
	testing.expect_value(t, term.screen_init(&s, 20, 4), term.Error.None)
	defer term.screen_destroy(&s)
	multi_select_prompt_render(&s, Rect{0, 0, 20, 4}, &p)
	expect_row(t, &s, 0, "Pick one or more    ")
	expect_row(t, &s, 1, "[ ] alpha           ")
	expect_row(t, &s, 2, "[ ] beta            ")
	expect_row(t, &s, 3, "[ ] gamma           ")

	testing.expect_value(t, multi_select_prompt_handle_event(&p, char_event(' ')), Prompt_Status.Active)
	testing.expect_value(t, multi_select_prompt_handle_event(&p, key_event(.Down)), Prompt_Status.Active)
	testing.expect_value(t, multi_select_prompt_handle_event(&p, char_event(' ')), Prompt_Status.Active)
	testing.expect_value(t, flags[0], true)
	testing.expect_value(t, flags[1], true)
	testing.expect_value(t, flags[2], false)
	testing.expect_value(t, term.screen_clear(&s), term.Error.None)
	multi_select_prompt_render(&s, Rect{0, 0, 20, 4}, &p)
	expect_row(t, &s, 1, "[x] alpha           ")
	expect_row(t, &s, 2, "[x] beta            ")
	testing.expect(t, s.back[2*20+0].style.flags & {.Reverse} != {})
	testing.expect_value(t, multi_select_prompt_handle_event(&p, key_event(.Down)), Prompt_Status.Active)
	testing.expect_value(t, multi_select_prompt_handle_event(&p, key_event(.Up)), Prompt_Status.Active)
	testing.expect_value(t, p.cursor, 1)
	testing.expect_value(t, multi_select_prompt_handle_event(&p, key_event(.Enter)), Prompt_Status.Submitted)

	esc: Multi_Select_Prompt
	multi_select_prompt_init(&esc, "Esc", opts[:], flags[:])
	testing.expect_value(t, multi_select_prompt_handle_event(&esc, key_event(.Escape)), Prompt_Status.Cancelled)

	// Short caller-owned flag slice and tiny areas stay safe.
	short_flags := [1]bool{false}
	short: Multi_Select_Prompt
	multi_select_prompt_init(&short, "S", opts[:], short_flags[:])
	multi_select_prompt_handle_event(&short, key_event(.Down))
	multi_select_prompt_handle_event(&short, char_event(' '))
	testing.expect_value(t, short_flags[0], false)
	multi_select_prompt_render(&s, Rect{0, 0, 1, 1}, &short)
	multi_select_prompt_render(&s, Rect{-2, -2, 2, 2}, &short)
	prompt_rect: Rect
	multi_select_prompt_render(&s, prompt_rect, &short)
}
