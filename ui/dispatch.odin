// Input events, hit-testing, capture, keyboard and text editing.
// Dispatch runs against committed rects before frame_begin (section 5).
package ui


// Pointer_Move carries device-pixel position and held buttons mask.
Pointer_Move :: struct {
	x, y, buttons: i32,
}

// Pointer_Down starts a capture on the hit node.
Pointer_Down :: struct {
	x, y:   i32,
	button: i32,
	serial: u32,
}

// Pointer_Up ends a capture; inside the pressed node it activates.
Pointer_Up :: struct {
	x, y:   i32,
	button: i32,
	serial: u32,
}

// Pointer_Wheel deltas are logical pixels (host-scaled).
Pointer_Wheel :: struct {
	x, y: i32,
	dx:   i32,
	dy:   i32,
}

// Key_Code is the core's portable key vocabulary.
Key_Code :: enum {
	None,
	Tab,
	Escape,
	Enter,
	Space,
	Backspace,
	Delete,
	Left,
	Right,
	Up,
	Down,
	Home,
	End,
}

// Key is one key press or release (host-mapped).
Key :: struct {
	code:  Key_Code,
	down:  bool,
	shift: bool,
	ctrl:  bool,
	alt:   bool,
}

// Text_Input carries composed bytes valid for this dispatch call.
Text_Input :: struct {
	bytes: []u8,
}

// Window_Focus reports OS window focus gain/loss.
Window_Focus :: struct {
	gained: bool,
}

// Cancel reports a lost grab/leave from the host.
Cancel :: struct {}

// Event is one portable input batch entry.
Event :: union {
	Pointer_Move,
	Pointer_Down,
	Pointer_Up,
	Pointer_Wheel,
	Key,
	Text_Input,
	Window_Focus,
	Cancel,
}

// dispatch applies one event to committed state. Returns whether
// the core consumed it; unconsumed events are the host's (chrome
// gestures, shortcuts). Pending actions fire only at commit.
@(require_results)
dispatch :: proc(ctx: ^Context, ev: Event) -> (bool, Error) {
	if ctx == nil || !ctx.initialized {
		return false, Ui_Error.Bad_Config
	}
	if ctx.in_frame || ctx.needs_ack {
		return false, Ui_Error.Frame_Order
	}
	switch e in ev {
	case Pointer_Move:
		return on_pointer_move(ctx, e), nil
	case Pointer_Down:
		return on_pointer_down(ctx, e), nil
	case Pointer_Up:
		return on_pointer_up(ctx, e), nil
	case Pointer_Wheel:
		return on_pointer_wheel(ctx, e), nil
	case Key:
		return on_key(ctx, e), nil
	case Text_Input:
		return on_text_input(ctx, e), nil
	case Window_Focus:
		on_window_focus(ctx, e)
		return true, nil
	case Cancel:
		on_cancel(ctx)
		return true, nil
	}
	return false, nil
}

// hit_test finds the deepest eligible committed node at a point;
// later siblings win. Disabled/invisible nodes never hit.
hit_test :: proc(ctx: ^Context, idx: i32, x: i32, y: i32) -> i32 {
	n := &ctx.nodes[idx]
	result: i32 = -1
	if n.c_visible {
		for c := n.c_first; c >= 0; c = ctx.nodes[c].c_next {
			if h := hit_test(ctx, c, x, y); h >= 0 {
				result = h
			}
		}
	}
	if idx == 0 || !n.c_visible || n.c_disabled {
		return result
	}
	// The painted scrollbar is drawn over this node's descendants,
	// so its clipped hit lane wins over them. Later siblings of
	// this node still win: the parent loop re-tests them after
	// this subtree and overwrites a hit here.
	if n.kind == .Scroll_Area {
		if g, ok := scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return idx
		}
	}
	if result < 0 && rect_contains(rect_inter(n.c_rect, n.c_clip), x, y) {
		return idx
	}
	return result
}

// scroll_for_thumb_off inverts the painted thumb position:
// a thumb-top offset in [0, travel] maps linearly onto
// [0, max_scroll], rounded to nearest, endpoints exact. The
// product fits i64 for i32 inputs (each factor < 2^31).
scroll_for_thumb_off :: proc(g: Scrollbar_Geom, off: i64) -> i32 {
	if g.travel <= 0 || g.max_scroll <= 0 {
		return 0
	}
	clamped := clamp(off, 0, i64(g.travel))
	return i32((clamped * i64(g.max_scroll) + i64(g.travel) / 2) / i64(g.travel))
}

track_ptr :: proc(ctx: ^Context, x: i32, y: i32) {
	ctx.ptr_x, ctx.ptr_y, ctx.ptr_valid = x, y, true
}

on_pointer_move :: proc(ctx: ^Context, e: Pointer_Move) -> bool {
	track_ptr(ctx, e.x, e.y)
	if ctx.capture_idx >= 0 && node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		cap := &ctx.nodes[ctx.capture_idx]
		if ctx.cap_thumb && cap.kind == .Scroll_Area {
			if g, ok := scrollbar_geom(ctx, ctx.capture_idx); ok && g.travel > 0 {
				desired := i64(e.y) - i64(ctx.drag_y) - i64(g.lane.y)
				if desired == i64(ctx.drag_thumb_off) {
					// Unchanged thumb offset (incl. return to the
					// grab y): keep the exact grab-time scroll
					// instead of snapping to the nearest value
					// the quantised thumb offset represents.
					cap.scroll_y = clamp(ctx.drag_scroll, 0, g.max_scroll)
				} else {
					cap.scroll_y = scroll_for_thumb_off(g, desired)
				}
			}
			add_damage(ctx, cap.c_rect)
			return true
		}
		if cap.kind == .Slider {
			slider_drag_to(ctx, cap, e.x)
			return true
		}
		if cap.kind == .Text_Field {
			cap.caret = caret_from_x(ctx, cap, e.x)
			add_damage(ctx, cap.c_rect)
			return true
		}
		return true
	}
	set_hover(ctx, hit_test(ctx, 0, e.x, e.y))
	return false
}

on_pointer_down :: proc(ctx: ^Context, e: Pointer_Down) -> bool {
	track_ptr(ctx, e.x, e.y)
	hit := hit_test(ctx, 0, e.x, e.y)
	set_hover(ctx, hit)
	if hit < 0 {
		set_focus(ctx, -1)
		return false
	}
	n := &ctx.nodes[hit]
	if focusable_kind(n.kind) {
		set_focus(ctx, hit)
	}
	switch n.kind {
	case .Button, .Checkbox, .Toggle, .Radio:
		start_capture(ctx, hit, false)
		n.pressed = true
		add_damage(ctx, n.c_rect)
		return true
	case .Slider:
		start_capture(ctx, hit, true)
		n.pressed = true
		slider_drag_to(ctx, n, e.x)
		add_damage(ctx, n.c_rect)
		return true
	case .Text_Field:
		n.caret = caret_from_x(ctx, n, e.x)
		n.anchor = n.caret
		start_capture(ctx, hit, false)
		n.pressed = true
		add_damage(ctx, n.c_rect)
		return true
	case .Scroll_Area:
		if g, ok := scrollbar_geom(ctx, hit); ok && rect_contains(g.hit_lane, e.x, e.y) {
			thumb_hit := rect_inter(g.thumb_lane, g.hit_lane)
			if rect_contains(thumb_hit, e.x, e.y) {
				start_capture(ctx, hit, true)
				ctx.drag_y = i32(clamp(i64(e.y) - i64(g.thumb_lane.y), 0, i64(max(1, g.thumb_lane.h - 1))))
				ctx.drag_scroll = n.scroll_y
				ctx.drag_thumb_off = i32(i64(g.thumb_lane.y) - i64(g.lane.y))
				return true
			}
			// Light track pressed outside the thumb: page one
			// viewport toward the click. The hit is the scroll
			// node itself, so nothing underneath activates.
			page_delta := -i64(g.lane.h) if e.y < g.thumb_lane.y else i64(g.lane.h)
			n.scroll_y = i32(clamp(i64(n.scroll_y) + page_delta, 0, i64(g.max_scroll)))
			add_damage(ctx, n.c_rect)
			return true
		}
		return false
	case .Root, .Column, .Row, .Label, .Progress, .Separator, .Spacer:
		set_focus(ctx, -1)
		return false
	}
	return false
}

on_pointer_up :: proc(ctx: ^Context, e: Pointer_Up) -> bool {
	track_ptr(ctx, e.x, e.y)
	had := ctx.capture_idx >= 0
	if had && node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		cap := &ctx.nodes[ctx.capture_idx]
		hit := hit_test(ctx, 0, e.x, e.y)
		if !ctx.cap_thumb && (cap.kind == .Button || cap.kind == .Checkbox || cap.kind == .Toggle || cap.kind == .Radio) &&
		   hit == ctx.capture_idx {
			cap.pending_act = true
		}
		cap.pressed = false
		add_damage(ctx, cap.c_rect)
	}
	clear_capture(ctx)
	set_hover(ctx, hit_test(ctx, 0, e.x, e.y))
	return had
}

on_pointer_wheel :: proc(ctx: ^Context, e: Pointer_Wheel) -> bool {
	track_ptr(ctx, e.x, e.y)
	hit := hit_test(ctx, 0, e.x, e.y)
	if capture_node(ctx) < 0 {
		set_hover(ctx, hit)
	}
	scale_delta :: proc(ctx: ^Context, v: i32) -> i32 {
		return i32(i64(v) * i64(ctx.scale) / 1000)
	}
	dy := scale_delta(ctx, e.dy)
	dx := scale_delta(ctx, e.dx)
	for idx := hit; idx > 0; idx = ctx.nodes[idx].c_parent {
		n := &ctx.nodes[idx]
		if n.kind != .Scroll_Area {
			continue
		}
		moved := false
		if dy != 0 && n.content_h > n.c_rect.h {
			n.scroll_y = clamp(n.scroll_y + dy, 0, n.content_h - n.c_rect.h)
			moved = true
		}
		if dx != 0 && n.content_w > n.c_rect.w {
			n.scroll_x = clamp(n.scroll_x + dx, 0, n.content_w - n.c_rect.w)
			moved = true
		}
		if moved {
			add_damage(ctx, n.c_rect)
			return true
		}
	}
	return false
}

// on_cancel handles a lost grab / pointer leave: capture and
// hover end at once and no pointer position is trusted until the
// next Pointer_* event re-tracks it (re-entry). Without this, a
// leave during capture left hover (and the cursor) on the pressed
// node, and the next commit re-hit the stale position. It is not
// a synthesised release: it never activates.
on_cancel :: proc(ctx: ^Context) {
	clear_capture(ctx)
	set_hover(ctx, -1)
	ctx.ptr_valid = false
}

on_window_focus :: proc(ctx: ^Context, e: Window_Focus) {
	if e.gained {
		return
	}
	clear_capture(ctx)
	set_hover(ctx, -1)
	set_focus(ctx, -1)
	ctx.ptr_valid = false
}

start_capture :: proc(ctx: ^Context, idx: i32, thumb: bool) {
	ctx.capture_idx = idx
	ctx.capture_gen = ctx.nodes[idx].generation
	ctx.cap_thumb = thumb
}

clear_capture :: proc(ctx: ^Context) {
	if ctx.capture_idx >= 0 && node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		cap := &ctx.nodes[ctx.capture_idx]
		if cap.pressed {
			cap.pressed = false
			add_damage(ctx, cap.c_rect)
		}
	}
	ctx.capture_idx = -1
	ctx.capture_gen = 0
	ctx.cap_thumb = false
}

on_key :: proc(ctx: ^Context, e: Key) -> bool {
	if e.code == .Tab && e.down {
		return move_focus(ctx, -1 if e.shift else 1)
	}
	if ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return false
	}
	n := &ctx.nodes[ctx.focus_idx]
	switch e.code {
	case .Escape:
		if e.down {
			set_focus(ctx, -1)
			return true
		}
	case .Enter, .Space:
		if e.down && (n.kind == .Button || n.kind == .Checkbox || n.kind == .Toggle || n.kind == .Radio) {
			n.pending_act = true
			add_damage(ctx, n.c_rect)
			return true
		}
	case .Left, .Right, .Up, .Down, .Home, .End, .Backspace, .Delete:
		if n.kind == .Text_Field {
			return text_key(ctx, n, e)
		}
		if n.kind == .Scroll_Area && e.down {
			return scroll_key(ctx, n, e)
		}
		if n.kind == .Slider && e.down {
			return slider_key(ctx, n, e)
		}
	case .Tab, .None:
	}
	return false
}

scroll_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	line := scale_px(ctx, 24)
	switch e.code {
	case .Down:
		n.scroll_y = clamp(n.scroll_y + line, 0, max(0, n.content_h - n.c_rect.h))
	case .Up:
		n.scroll_y = clamp(n.scroll_y - line, 0, max(0, n.content_h - n.c_rect.h))
	case .Right:
		n.scroll_x = clamp(n.scroll_x + line, 0, max(0, n.content_w - n.c_rect.w))
	case .Left:
		n.scroll_x = clamp(n.scroll_x - line, 0, max(0, n.content_w - n.c_rect.w))
	case .Home:
		n.scroll_y = 0
	case .End:
		n.scroll_y = max(0, n.content_h - n.c_rect.h)
	case .Backspace, .Delete, .Tab, .Escape, .Enter, .Space, .None:
		return false
	}
	add_damage(ctx, n.c_rect)
	return true
}

on_text_input :: proc(ctx: ^Context, e: Text_Input) -> bool {
	if ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return false
	}
	n := &ctx.nodes[ctx.focus_idx]
	if n.kind != .Text_Field || n.c_disabled {
		return false
	}
	return edit_insert(ctx, n, string(e.bytes))
}

// ---- UTF-8 rune stepping (host cluster stepping overrides it) ----

rune_len_at :: proc(s: string, off: i32) -> (i32, bool) {
	if off < 0 || off >= i32(len(s)) {
		return 0, false
	}
	b := s[off]
	if b < 0x80 {
		return 1, true
	}
	size: i32 = 0
	switch {
	case b >= 0xc2 && b <= 0xdf:
		size = 2
	case b >= 0xe0 && b <= 0xef:
		size = 3
	case b >= 0xf0 && b <= 0xf4:
		size = 4
	case:
		return 0, false
	}
	if off + size > i32(len(s)) {
		return 0, false
	}
	for i: i32 = 1; i < size; i += 1 {
		if s[off + i] < 0x80 || s[off + i] > 0xbf {
			return 0, false
		}
	}
	return size, true
}

valid_utf8 :: proc(s: string) -> bool {
	for off: i32 = 0; off < i32(len(s)); {
		size, ok := rune_len_at(s, off)
		if !ok {
			return false
		}
		off += size
	}
	return true
}

next_boundary :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	if ctx.text.step_cluster != nil {
		r := ctx.text.step_cluster(ctx.text.ctx, text, off, 1)
		if r > off && r <= i32(len(text)) {
			return r
		}
	}
	if off >= i32(len(text)) {
		return i32(len(text))
	}
	size, ok := rune_len_at(text, off)
	if !ok {
		return off + 1
	}
	return off + size
}

prev_boundary :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	if ctx.text.step_cluster != nil {
		r := ctx.text.step_cluster(ctx.text.ctx, text, off, -1)
		if r >= 0 && r < off {
			return r
		}
	}
	pos: i32 = 0
	for pos < off {
		next := next_boundary_rune(text, pos)
		if next >= off {
			return pos
		}
		pos = next
	}
	return pos
}

next_boundary_rune :: proc(text: string, off: i32) -> i32 {
	if off >= i32(len(text)) {
		return i32(len(text))
	}
	size, ok := rune_len_at(text, off)
	if !ok {
		return off + 1
	}
	return off + size
}

// snap_boundary returns the largest rune/cluster boundary <= off.
snap_boundary :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	pos: i32 = 0
	for pos < off {
		pos = next_boundary(ctx, text, pos)
	}
	if pos == off {
		return off
	}
	// pos overshot or equals len: walk back via prev steps.
	prev := off
	for prev > 0 && prev_boundary(ctx, text, prev) >= prev {
		prev -= 1
	}
	// prev_boundary from off gives the boundary at-or-below off when
	// stepping by clusters; use it directly as the snap result.
	if off == i32(len(text)) {
		return off
	}
	return prev_boundary(ctx, text, off)
}

// clamp_caret forces caret/anchor inside the committed buffer on
// cluster boundaries (called at commit after an external set).
clamp_caret :: proc(ctx: ^Context, n: ^Node) {
	if n.kind != .Text_Field {
		return
	}
	text := committed_text(ctx, n)
	n.caret = snap_boundary(ctx, text, n.caret)
	n.anchor = snap_boundary(ctx, text, n.anchor)
}

caret_from_x :: proc(ctx: ^Context, n: ^Node, x: i32) -> i32 {
	text := committed_text(ctx, n)
	style := text_style(ctx, false)
	pad := cpad_px(ctx, n)
	target := x - (n.c_rect.x + pad)
	// Bounded search: collect byte boundaries once (cheap rune or
	// host cluster steps), then binary-search with O(log n) measure
	// calls instead of measuring every prefix.
	bounds: [dynamic]i32 = make([dynamic]i32, context.temp_allocator) // temp-owned
	append(&bounds, 0)
	for off: i32 = 0; off < i32(len(text)); {
		off = next_boundary(ctx, text, off)
		append(&bounds, off)
	}
	measure_w :: proc(ctx: ^Context, text: string, off: i32, style: Text_Style) -> i32 {
		w, _, err := ctx.text.measure(ctx.text.ctx, text[:off], style)
		if err != nil {
			return -1
		}
		return w
	}
	lo, hi := 0, len(bounds) - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		w := measure_w(ctx, text, bounds[mid], style)
		if w < 0 {
			return n.caret
		}
		if w <= target {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	best := bounds[lo]
	best_w := measure_w(ctx, text, best, style)
	if best_w < 0 {
		return n.caret
	}
	if lo + 1 < len(bounds) {
		nw := measure_w(ctx, text, bounds[lo + 1], style)
		if nw >= 0 {
			d0 := best_w - target
			if d0 < 0 { d0 = -d0 }
			d1 := nw - target
			if d1 < 0 { d1 = -d1 }
			if d1 < d0 {
				best = bounds[lo + 1]
			}
		}
	}
	return best
}

// ---- Text editing on the committed segment ----

edit_insert :: proc(ctx: ^Context, n: ^Node, bytes: string) -> bool {
	if len(bytes) == 0 || !valid_utf8(bytes) {
		return false
	}
	buf := committed_text(ctx, n)
	lo := min(n.caret, n.anchor)
	hi := max(n.caret, n.anchor)
	new_len := len(buf) - int(hi - lo) + len(bytes)
	half := committed_half(ctx)
	if new_len <= n.edit_cap {
		seg := half[n.edit_start:n.edit_start + n.edit_cap]
		copy(seg[lo + i32(len(bytes)):new_len], seg[hi:len(buf)])
		copy(seg[lo:], transmute([]u8)bytes)
	} else {
		new_start := ctx.commit_high
		if new_start + new_len > len(half) {
			return false
		}
		dst := half[new_start:new_start + new_len]
		copy(dst, transmute([]u8)buf[:lo])
		copy(dst[lo:], transmute([]u8)bytes)
		copy(dst[lo + i32(len(bytes)):], transmute([]u8)buf[hi:])
		n.edit_start = new_start
		n.edit_cap = new_len
		ctx.commit_high = new_start + new_len
	}
	n.edit_len = new_len
	n.caret = lo + i32(len(bytes))
	n.anchor = n.caret
	n.pending_text = true
	add_damage(ctx, n.c_rect)
	return true
}

edit_delete_range :: proc(ctx: ^Context, n: ^Node, lo_in: i32, hi_in: i32) -> bool {
	lo := clamp(lo_in, 0, i32(n.edit_len))
	hi := clamp(hi_in, lo, i32(n.edit_len))
	if lo == hi {
		return false
	}
	half := committed_half(ctx)
	seg := half[n.edit_start:n.edit_start + n.edit_cap]
	copy(seg[lo:], seg[hi:n.edit_len])
	n.edit_len -= int(hi - lo)
	n.caret = lo
	n.anchor = lo
	n.pending_text = true
	add_damage(ctx, n.c_rect)
	return true
}

text_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	lo := min(n.caret, n.anchor)
	hi := max(n.caret, n.anchor)
	has_sel := lo != hi
	text := committed_text(ctx, n)
	if !e.down {
		switch e.code {
		case .Left, .Right, .Up, .Down, .Home, .End:
			return true
		case .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .None:
			return false
		}
	}
	switch e.code {
	case .Backspace:
		if has_sel {
			return edit_delete_range(ctx, n, lo, hi)
		}
		return edit_delete_range(ctx, n, prev_boundary(ctx, text, n.caret), n.caret)
	case .Delete:
		if has_sel {
			return edit_delete_range(ctx, n, lo, hi)
		}
		return edit_delete_range(ctx, n, n.caret, next_boundary(ctx, text, n.caret))
	case .Left:
		if e.shift {
			n.caret = prev_boundary(ctx, text, n.caret)
		} else if has_sel {
			n.caret = lo
			n.anchor = lo
		} else {
			n.caret = prev_boundary(ctx, text, n.caret)
			n.anchor = n.caret
		}
	case .Right:
		if e.shift {
			n.caret = next_boundary(ctx, text, n.caret)
		} else if has_sel {
			n.caret = hi
			n.anchor = hi
		} else {
			n.caret = next_boundary(ctx, text, n.caret)
			n.anchor = n.caret
		}
	case .Home, .Up:
		n.caret = 0
		if !e.shift {
			n.anchor = 0
		}
	case .End, .Down:
		n.caret = i32(len(text))
		if !e.shift {
			n.anchor = i32(len(text))
		}
	case .Tab, .Escape, .Enter, .Space, .None:
		return false
	}
	add_damage(ctx, n.c_rect)
	return true
}
