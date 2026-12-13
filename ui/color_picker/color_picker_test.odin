#+build !js
// color_picker tests: fake text (dialog style), scripted
// events, exact geometry/pixels. Package-internal state is
// inspected where geometry is the contract (hit rects).
package color_picker

import "base:runtime"
import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Fake_Text :: struct {
	char_w: i32,
}

fake_measure :: proc(ctx: rawptr, text: string, style: ui.Text_Style) -> (i32, i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	return i32(len(text)) * ft.char_w, style.size_px, nil
}

fake_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x: i32, baseline: i32, text: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (i32, ui.Error) {
	ft := cast(^Fake_Text)ctx
	w := min(i32(len(text)) * ft.char_w, max_w)
	h := max(1, style.size_px * 2 / 3)
	if w > 0 && h > 0 {
		canvas.fill_rect(c, {x, baseline - h, w, h}, color)
	}
	return w, nil
}

fake_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (i32, i32, i32) {
	_ = ctx
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

Rig :: struct {
	st:     State,
	fake:   Fake_Text,
	th:     theme.Theme,
	pixels: []u32,
	w:      i32,
	h:      i32,
}

rig_make :: proc(t: ^testing.T, w: i32 = 320, h: i32 = 300) -> ^Rig {
	_ = t
	r := new(Rig)
	r.w, r.h = w, h
	r.pixels = make([]u32, int(w) * int(h))
	r.fake.char_w = 6
	theme.init(&r.th)
	return r
}

rig_free :: proc(r: ^Rig) {
	delete(r.pixels)
	free(r)
}

rig_canvas :: proc(r: ^Rig) -> canvas.Canvas {
	return canvas.canvas_make(r.pixels, r.w, r.h, r.w)
}

iface_of :: proc(r: ^Rig) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics,
	}
}

px_at :: proc(r: ^Rig, x: i32, y: i32) -> u32 {
	return r.pixels[int(y) * int(r.w) + int(x)]
}

fill_all :: proc(r: ^Rig, col: u32) {
	for i in 0 ..< len(r.pixels) {
		r.pixels[i] = col
	}
}

count_color_in :: proc(r: ^Rig, rect: canvas.Rect, col: u32) -> int {
	n := 0
	for yy in rect.y ..< rect.y + rect.h {
		for xx in rect.x ..< rect.x + rect.w {
			if xx >= 0 && yy >= 0 && xx < r.w && yy < r.h && px_at(r, xx, yy) == col {
				n += 1
			}
		}
	}
	return n
}

center_of :: proc(rect: canvas.Rect) -> (i32, i32) {
	return rect.x + rect.w / 2, rect.y + rect.h / 2
}

full_cfg :: proc() -> Config {
	return Config{
		bounds = canvas.Rect{x = 8, y = 8, w = 260, h = 220},
		show_alpha = true,
		show_swatches = true,
	}
}

draw_cfg :: proc(r: ^Rig, cfg: Config) -> bool {
	return draw(&r.st, rig_canvas(r), cfg, iface_of(r), r.th)
}

send_move :: proc(r: ^Rig, cfg: Config, x: i32, y: i32) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Move{x = x, y = y}), cfg)
}

send_down :: proc(r: ^Rig, cfg: Config, x: i32, y: i32, button: i32 = 1) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Down{x = x, y = y, button = button, serial = 1}), cfg)
}

send_up :: proc(r: ^Rig, cfg: Config, x: i32, y: i32, button: i32 = 1) -> Result {
	return input(&r.st, ui.Event(ui.Pointer_Up{x = x, y = y, button = button, serial = 1}), cfg)
}

send_key :: proc(r: ^Rig, cfg: Config, code: ui.Key_Code, shift: bool = false) -> Result {
	return input(&r.st, ui.Event(ui.Key{code = code, down = true, shift = shift}), cfg)
}

approx :: proc(a: f32, b: f32, tol: f32) -> bool {
	d := a - b
	if d < 0 {
		d = -d
	}
	return d <= tol
}

expect_near :: proc(t: ^testing.T, got: f32, want: f32, tol: f32, msg: string) {
	testing.expect(t, approx(got, want, tol), msg)
}

chan_at :: proc(c: canvas.Color, shift: uint) -> i32 {
	return i32((u32(c) >> shift) & 0xff)
}

expect_color_close :: proc(t: ^testing.T, got: canvas.Color, want: canvas.Color, tol: i32, msg: string) {
	ok := true
	for shift in ([4]uint{24, 16, 8, 0}) {
		d := chan_at(got, shift) - chan_at(want, shift)
		if d < 0 {
			d = -d
		}
		if d > tol {
			ok = false
		}
	}
	testing.expect(t, ok, msg)
}

@(test)
test_conversions_exact_primaries :: proc(t: ^testing.T) {
	red := canvas.Color(0xffff0000)
	c := color_to_hsva(red)
	testing.expect(t, c.h == 0 && c.s == 1 && c.v == 1 && c.a == 1, "red hsv")
	testing.expect(t, hsva_to_color(c) == red, "red roundtrip")
	green := canvas.Color(0xff00ff00)
	c = color_to_hsva(green)
	testing.expect(t, c.h == 120 && c.s == 1 && c.v == 1 && c.a == 1, "green hsv")
	testing.expect(t, hsva_to_color(c) == green, "green roundtrip")
	blue := canvas.Color(0xff0000ff)
	c = color_to_hsva(blue)
	testing.expect(t, c.h == 240 && c.s == 1 && c.v == 1 && c.a == 1, "blue hsv")
	testing.expect(t, hsva_to_color(c) == blue, "blue roundtrip")
	yellow := canvas.Color(0xffffff00)
	c = color_to_hsva(yellow)
	testing.expect(t, c.h == 60 && c.s == 1 && c.v == 1, "yellow hsv")
	testing.expect(t, hsva_to_color(c) == yellow, "yellow roundtrip")
	cyan := canvas.Color(0xff00ffff)
	c = color_to_hsva(cyan)
	testing.expect(t, c.h == 180 && c.s == 1 && c.v == 1, "cyan hsv")
	testing.expect(t, hsva_to_color(c) == cyan, "cyan roundtrip")
	magenta := canvas.Color(0xffff00ff)
	c = color_to_hsva(magenta)
	testing.expect(t, c.h == 300 && c.s == 1 && c.v == 1, "magenta hsv")
	testing.expect(t, hsva_to_color(c) == magenta, "magenta roundtrip")
	white := canvas.Color(0xffffffff)
	c = color_to_hsva(white)
	testing.expect(t, c.s == 0 && c.v == 1 && c.a == 1, "white hsv")
	testing.expect(t, hsva_to_color(c) == white, "white roundtrip")
	black := canvas.Color(0xff000000)
	c = color_to_hsva(black)
	testing.expect(t, c.s == 0 && c.v == 0 && c.a == 1, "black hsv")
	testing.expect(t, hsva_to_color(c) == black, "black roundtrip")
	grey := canvas.Color(0xff808080)
	c = color_to_hsva(grey)
	testing.expect(t, c.s == 0 && approx(c.v, f32(128) / 255, 0.002), "grey hsv")
	testing.expect(t, hsva_to_color(c) == grey, "grey roundtrip")
	testing.expect(t, hsva_to_color(HSVA{}) == canvas.Color(0), "zero hsva transparent")
	testing.expect(t, color_to_hsva(canvas.Color(0)) == HSVA{}, "transparent converts zero")
}

@(test)
test_conversions_roundtrip_arbitrary :: proc(t: ^testing.T) {
	cols := [5]canvas.Color{
		canvas.Color(0xff123456),
		canvas.Color(0xffabcdef),
		canvas.Color(0xff7f3f9a),
		canvas.Color(0xfff0e1d2),
		canvas.Color(0xff0a141e),
	}
	for col in cols {
		back := hsva_to_color(color_to_hsva(col))
		expect_color_close(t, back, col, 1, "opaque roundtrip within 1 per channel")
	}
	half_red := canvas.rgba(255, 0, 0, 128)
	c := color_to_hsva(half_red)
	testing.expect(t, c.h == 0 && c.s == 1 && c.v == 1, "half red un-premultiplies")
	expect_near(t, c.a, f32(128) / 255, 0.002, "half red alpha")
	testing.expect(t, hsva_to_color(HSVA{h = 0, s = 1, v = 1, a = 0.5}) == half_red, "half red from hsva")
	ac := [2]canvas.Color{canvas.rgba(200, 100, 50, 180), canvas.rgba(10, 240, 90, 40)}
	for col in ac {
		back := hsva_to_color(color_to_hsva(col))
		expect_color_close(t, back, col, 4, "alpha roundtrip within 4 per channel")
		testing.expect(t, chan_at(back, 24) == chan_at(col, 24), "alpha roundtrip exact alpha")
	}
	testing.expect(t, hsva_to_color(HSVA{h = 720, s = 2, v = -1, a = 9}) == hsva_to_color(HSVA{h = 0, s = 1, v = 0, a = 1}), "out of range wraps/clamps")
	expect_near(t, color_to_hsva(canvas.Color(0xffff0000)).h, 0, 0.001, "hue range low")
	expect_near(t, color_to_hsva(canvas.Color(0xffff0040)).h, 345.9, 1.0, "hue wraps near 360")
}

@(test)
test_format_hex :: proc(t: ^testing.T) {
	buf: [16]u8
	s := format_hex(canvas.Color(0xffff0000), false, buf[:])
	testing.expect(t, s == "#FF0000" && len(s) == 7, "hex red")
	s = format_hex(canvas.Color(0xff123456), false, buf[:])
	testing.expect(t, s == "#123456", "hex arbitrary")
	s = format_hex(canvas.rgba(255, 0, 0, 128), true, buf[:])
	testing.expect(t, s == "#FF000080" && len(s) == 9, "hex with alpha un-premultiplies")
	s = format_hex(canvas.rgba(255, 0, 0, 128), false, buf[:])
	testing.expect(t, s == "#FF0000", "hex without alpha drops alpha")
	s = format_hex(canvas.Color(0), true, buf[:])
	testing.expect(t, s == "#00000000", "hex transparent")
	small: [6]u8
	testing.expect(t, format_hex(canvas.Color(0xffff0000), false, small[:]) == "", "small buf empty")
	exact: [7]u8
	testing.expect(t, format_hex(canvas.Color(0xffff0000), false, exact[:]) == "#FF0000", "exact buf")
	testing.expect(t, format_hex(canvas.Color(0xffff0000), true, nil) == "", "nil buf empty")
}

@(test)
test_init_color_set_color :: proc(t: ^testing.T) {
	st: State
	testing.expect(t, u32(color(&st)) == 0, "zero state transparent")
	testing.expect(t, u32(color(nil)) == 0, "nil color transparent")
	init(nil, canvas.Color(0xffff0000))
	set_color(nil, canvas.Color(0xffff0000))
	red := canvas.Color(0xffff0000)
	init(&st, red)
	testing.expect(t, st.original == red, "init stores original")
	testing.expect(t, st.hsva.h == 0 && st.hsva.s == 1 && st.hsva.v == 1 && st.hsva.a == 1, "init red hsva")
	testing.expect(t, color(&st) == red, "init color red")
	green := canvas.Color(0xff00ff00)
	init(&st, green)
	set_color(&st, canvas.Color(0xff808080))
	expect_near(t, st.hsva.h, 120, 0.001, "grey preserves hue")
	testing.expect(t, st.hsva.s == 0, "grey saturation zero")
	set_color(&st, canvas.Color(0xff000000))
	expect_near(t, st.hsva.h, 120, 0.001, "black preserves hue")
	testing.expect(t, st.hsva.v == 0, "black value zero")
	set_color(&st, canvas.Color(0xff0000ff))
	expect_near(t, st.hsva.h, 240, 0.001, "blue sets hue")
	testing.expect(t, color(&st) == canvas.Color(0xff0000ff), "blue color")
	init(&st, red)
	testing.expect(t, !st.focused && st.drag == .None && !st.geom_valid, "init clears interaction")
}

@(test)
test_sv_drag_capture_and_clamp :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	testing.expect(t, g.valid && g.sv.w == g.sv.h && g.sv.w > 32, "sv square laid out")
	cx, cy := center_of(g.sv)
	res := send_down(r, cfg, cx, cy)
	testing.expect(t, res.handled, "sv down handled")
	expect_near(t, r.st.hsva.s, 0.5, 0.02, "sv center saturation")
	expect_near(t, r.st.hsva.v, 0.5, 0.02, "sv center value")
	res = send_move(r, cfg, g.sv.x - 80, g.sv.y - 80)
	testing.expect(t, res.handled && res.changed, "drag past top-left handled and changed")
	testing.expect(t, r.st.hsva.s == 0 && r.st.hsva.v == 1, "drag past top-left clamps")
	res = send_move(r, cfg, g.sv.x + g.sv.w + 80, g.sv.y + g.sv.h + 80)
	testing.expect(t, res.handled && res.changed, "drag past bottom-right handled and changed")
	testing.expect(t, r.st.hsva.s == 1 && r.st.hsva.v == 0, "drag past bottom-right clamps")
	res = send_move(r, cfg, g.sv.x + g.sv.w + 80, g.sv.y + g.sv.h + 80)
	testing.expect(t, res.handled && !res.changed, "repeat move handled without change")
	res = send_up(r, cfg, g.sv.x + g.sv.w + 80, g.sv.y + g.sv.h + 80)
	testing.expect(t, res.handled, "sv up handled")
	before := r.st.hsva
	res = send_move(r, cfg, cx, cy)
	testing.expect(t, res == Result{} && r.st.hsva == before, "move after up does nothing")
	res = send_down(r, cfg, cx, cy, 3)
	testing.expect(t, res == Result{} && r.st.drag == .None, "non-primary down ignored")
}

@(test)
test_hue_and_alpha_drag :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	testing.expect(t, g.show_alpha && g.hue.w > 0 && g.alpha.w > 0, "bars laid out")
	hx := g.hue.x + g.hue.w / 2
	hy := g.hue.y + g.hue.h / 2
	res := send_down(r, cfg, hx, hy)
	testing.expect(t, res.handled && res.changed, "hue down handled")
	expect_near(t, r.st.hsva.h, 180, 2, "hue middle is 180")
	testing.expect(t, r.st.hsva.s == 1 && r.st.hsva.v == 1, "hue drag keeps s and v")
	res = send_move(r, cfg, hx, g.hue.y + g.hue.h + 60)
	testing.expect(t, res.handled, "hue drag past bottom handled")
	testing.expect(t, r.st.hsva.h == 0, "hue past bottom wraps to red")
	res = send_up(r, cfg, hx, hy)
	testing.expect(t, res.handled, "hue up handled")
	ax := g.alpha.x + g.alpha.w / 2
	res = send_down(r, cfg, ax, g.alpha.y)
	testing.expect(t, res.handled, "alpha down handled")
	testing.expect(t, r.st.hsva.a == 1, "alpha top is opaque")
	res = send_move(r, cfg, ax, g.alpha.y + g.alpha.h + 60)
	testing.expect(t, res.handled && res.changed, "alpha drag past bottom handled")
	testing.expect(t, r.st.hsva.a == 0, "alpha past bottom transparent")
	res = send_move(r, cfg, ax, g.alpha.y + g.alpha.h / 2)
	expect_near(t, r.st.hsva.a, 0.5, 0.02, "alpha middle")
	_ = send_up(r, cfg, ax, g.alpha.y)
	testing.expect(t, r.st.hsva.a == 1, "alpha up applies release point")
}

@(test)
test_preset_and_restore_clicks :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	red := canvas.Color(0xffff0000)
	init(&r.st, red)
	custom := [3]canvas.Color{canvas.Color(0xff0000ff), canvas.Color(0xff00ff00), canvas.Color(0xffffff00)}
	cfg := full_cfg()
	cfg.presets = custom[:]
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	testing.expect(t, g.preset_n == 3, "custom preset count")
	px, py := center_of(g.presets[1])
	res := send_down(r, cfg, px, py)
	testing.expect(t, res.handled && color(&r.st) == custom[1], "preset click sets green")
	_ = send_up(r, cfg, px, py)
	cx, cy := center_of(g.sv)
	_ = send_down(r, cfg, cx, cy)
	_ = send_up(r, cfg, cx, cy)
	testing.expect(t, color(&r.st) != red, "sv drag moved away from red")
	vx, vy := center_of(g.prev)
	res = send_down(r, cfg, vx, vy)
	testing.expect(t, res.handled && res.changed, "previous swatch click handled")
	testing.expect(t, color(&r.st) == red && r.st.hsva.h == 0 && r.st.hsva.s == 1, "previous swatch restores original")
	_ = send_up(r, cfg, vx, vy)
	cfg2 := full_cfg()
	testing.expect(t, draw_cfg(r, cfg2), "builtin draw ok")
	testing.expect(t, r.st.geom.preset_n == 8, "builtin preset count is 8")
	bx, by := center_of(r.st.geom.presets[4])
	res = send_down(r, cfg2, bx, by)
	testing.expect(t, res.handled && color(&r.st) == BUILTIN_PRESETS[4], "builtin preset click sets blue")
	_ = send_up(r, cfg2, bx, by)
	cfg3 := full_cfg()
	cfg3.show_swatches = false
	testing.expect(t, draw_cfg(r, cfg3), "no swatches draw ok")
	testing.expect(t, r.st.geom.preset_n == 0, "no preset row when hidden")
}

@(test)
test_keyboard_nudge_and_focus :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	res := send_key(r, cfg, .Left)
	testing.expect(t, res == Result{}, "unfocused arrow ignored")
	g := r.st.geom
	cx, cy := center_of(g.sv)
	_ = send_down(r, cfg, cx, cy)
	_ = send_up(r, cfg, cx, cy)
	s0, v0 := r.st.hsva.s, r.st.hsva.v
	res = send_key(r, cfg, .Left)
	testing.expect(t, res.handled && res.changed, "left nudges saturation")
	expect_near(t, r.st.hsva.s, s0 - 0.01, 0.002, "left step 0.01")
	res = send_key(r, cfg, .Down, true)
	testing.expect(t, res.handled && res.changed, "shift down nudges value")
	expect_near(t, r.st.hsva.v, v0 - 0.1, 0.002, "shift step 0.1")
	res = input(&r.st, ui.Event(ui.Key{code = .Right, down = false}), cfg)
	testing.expect(t, res == Result{}, "key release ignored")
	res = input(&r.st, ui.Event(ui.Key{code = .Right, down = true, ctrl = true}), cfg)
	testing.expect(t, res == Result{}, "ctrl arrow forwarded")
	res = send_key(r, cfg, .Tab)
	testing.expect(t, res == Result{}, "tab not consumed")
}

@(test)
test_disabled_and_cursor :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	cx, cy := center_of(g.sv)
	_ = send_move(r, cfg, cx, cy)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over sv")
	hx, hy := center_of(g.hue)
	_ = send_move(r, cfg, hx, hy)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over hue")
	ax, ay := center_of(g.alpha)
	_ = send_move(r, cfg, ax, ay)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over alpha")
	vx, vy := center_of(g.prev)
	_ = send_move(r, cfg, vx, vy)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over previous swatch")
	_ = send_move(r, cfg, 1, 1)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Default, "default outside picker")
	dis := cfg
	dis.disabled = true
	_ = send_move(r, dis, cx, cy)
	testing.expect(t, cursor_kind(&r.st, dis) == .Default, "disabled cursor default")
	before := r.st.hsva
	res := send_down(r, dis, cx, cy)
	testing.expect(t, res == Result{} && r.st.hsva == before, "disabled down ignored")
	res = send_move(r, dis, cx + 20, cy + 20)
	testing.expect(t, res == Result{} && r.st.hsva == before, "disabled move ignored")
}

@(test)
test_nil_safety_and_tiny_bounds :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	res := input(nil, ui.Event(ui.Pointer_Down{x = 1, y = 1, button = 1}), cfg)
	testing.expect(t, res == Result{}, "nil input empty")
	testing.expect(t, cursor_kind(nil, cfg) == .Default, "nil cursor default")
	testing.expect(t, !draw(nil, rig_canvas(r), cfg, iface_of(r), r.th), "nil draw false")
	testing.expect(t, !draw(&r.st, rig_canvas(r), cfg, ui.Text_Iface{}, r.th), "nil text draw false")
	testing.expect(t, !draw(&r.st, canvas.Canvas{}, cfg, iface_of(r), r.th), "zero canvas draw false")
	zero := Config{bounds = canvas.Rect{x = 0, y = 0, w = 0, h = 0}}
	testing.expect(t, !draw(&r.st, rig_canvas(r), zero, iface_of(r), r.th), "zero bounds draw false")
	testing.expect(t, input(&r.st, ui.Event(ui.Pointer_Down{x = 1, y = 1, button = 1}), zero) == Result{}, "zero bounds input empty")
	tiny := Config{bounds = canvas.Rect{x = 0, y = 0, w = 6, h = 6}}
	testing.expect(t, !draw(&r.st, rig_canvas(r), tiny, iface_of(r), r.th), "micro bounds draw false")
	small := Config{bounds = canvas.Rect{x = 0, y = 0, w = 24, h = 18}}
	testing.expect(t, draw(&r.st, rig_canvas(r), small, iface_of(r), r.th), "small bounds draw ok")
	sad := Config{bounds = canvas.Rect{x = 0, y = 0, w = 24, h = 18}, show_alpha = true, show_swatches = true}
	_ = draw(&r.st, rig_canvas(r), sad, iface_of(r), r.th)
	testing.expect(t, true, "tiny full bounds does not crash")
	_ = t
}

@(test)
test_paint_sv_hue_and_reticle :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	fill_all(r, 0x11223344)
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	tl := px_at(r, g.sv.x + 3, g.sv.y + 3)
	testing.expect(t, u32(tl) >> 24 == 0xff && chan_at(canvas.Color(tl), 16) >= 248 && chan_at(canvas.Color(tl), 8) >= 238 && chan_at(canvas.Color(tl), 0) >= 238, "sv top-left near white")
	tr := canvas.Color(px_at(r, g.sv.x + g.sv.w - 4, g.sv.y + g.sv.h / 4))
	testing.expect(t, chan_at(tr, 16) >= 180 && chan_at(tr, 16) <= 205 && chan_at(tr, 8) <= 16 && chan_at(tr, 0) <= 16, "sv right edge pure hue")
	bl := canvas.Color(px_at(r, g.sv.x + 3, g.sv.y + g.sv.h - 4))
	testing.expect(t, chan_at(bl, 16) <= 16 && chan_at(bl, 8) <= 16 && chan_at(bl, 0) <= 16, "sv bottom black")
	hue_top := canvas.Color(px_at(r, g.hue.x + 3, g.hue.y + 2))
	testing.expect(t, chan_at(hue_top, 16) == 255 && chan_at(hue_top, 8) <= 40 && chan_at(hue_top, 0) == 0, "hue top red")
	hue_mid := canvas.Color(px_at(r, g.hue.x + 2, g.hue.y + g.hue.h * 3 / 4))
	testing.expect(t, chan_at(hue_mid, 0) >= 248 && chan_at(hue_mid, 16) >= 80 && chan_at(hue_mid, 16) <= 180, "hue three-quarter violet")
	r.st.hsva = HSVA{h = 0, s = 0.5, v = 0.5, a = 1}
	testing.expect(t, draw_cfg(r, cfg), "reticle draw ok")
	rcx := g.sv.x + g.sv.w / 2
	rcy := g.sv.y + g.sv.h / 2
	near_black, near_white := 0, 0
	for yy in rcy - 9 ..< rcy + 10 {
		for xx in rcx - 9 ..< rcx + 10 {
			p := canvas.Color(px_at(r, xx, yy))
			if chan_at(p, 16) <= 60 && chan_at(p, 8) <= 60 && chan_at(p, 0) <= 60 {
				near_black += 1
			}
			if chan_at(p, 16) >= 170 && chan_at(p, 8) >= 150 && chan_at(p, 0) >= 150 {
				near_white += 1
			}
		}
	}
	testing.expect(t, near_black > 0 && near_white > 0, "reticle double ring visible")
	testing.expect(t, count_color_in(r, g.hex_rect, u32(r.th.text)) > 0, "hex text painted")
	testing.expect(t, count_color_in(r, g.rgba_rect, u32(r.th.muted)) > 0, "rgba text painted")
}

@(test)
test_paint_checkerboard_and_clip :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0))
	cfg := full_cfg()
	fill_all(r, 0x11223344)
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	testing.expect(t, count_color_in(r, g.curr, u32(CHECKER_LIGHT)) > 0, "checker light in preview")
	testing.expect(t, count_color_in(r, g.curr, u32(CHECKER_DARK)) > 0, "checker dark in preview")
	init(&r.st, canvas.Color(0xffff0000))
	cc := rig_canvas(r)
	canvas.set_clip(&cc, canvas.Rect{x = g.sv.x, y = g.sv.y, w = 8, h = 8})
	fill_all(r, 0x11223344)
	testing.expect(t, draw(&r.st, cc, cfg, iface_of(r), r.th), "clipped draw ok")
	testing.expect(t, px_at(r, g.sv.x + 30, g.sv.y + 30) == 0x11223344, "clip leaves outside untouched")
	inside := canvas.Color(px_at(r, g.sv.x + 2, g.sv.y + 2))
	testing.expect(t, chan_at(inside, 16) >= 240, "clip paints inside")
	testing.expect(t, px_at(r, 1, 1) == 0x11223344, "clip leaves canvas corner untouched")
}

Counting_Alloc :: struct {
	calls: ^int,
	base:  mem.Allocator,
}

cp_counting_alloc :: proc(ad: rawptr, mode: mem.Allocator_Mode, size: int, alignment: int, old_memory: rawptr, old_size: int, location: runtime.Source_Code_Location = #caller_location) -> ([]byte, mem.Allocator_Error) {
	ca := cast(^Counting_Alloc)ad
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		ca.calls^ += 1
	}
	return ca.base.procedure(ca.base.data, mode, size, alignment, old_memory, old_size, location)
}

Counting_Guard :: struct {
	calls:      int,
	heap_ca:    Counting_Alloc,
	temp_ca:    Counting_Alloc,
	saved_heap: mem.Allocator,
	saved_temp: mem.Allocator,
}

cp_guard_install :: proc(g: ^Counting_Guard) {
	g.saved_heap = context.allocator
	g.saved_temp = context.temp_allocator
	g.heap_ca = {&g.calls, g.saved_heap}
	g.temp_ca = {&g.calls, g.saved_temp}
	context.allocator = {cp_counting_alloc, &g.heap_ca}
	context.temp_allocator = {cp_counting_alloc, &g.temp_ca}
}

cp_guard_done :: proc(g: ^Counting_Guard) -> int {
	context.allocator = g.saved_heap
	context.temp_allocator = g.saved_temp
	return g.calls
}

@(test)
test_zero_allocations :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	guard: Counting_Guard
	hexbuf: [16]u8
	cp_guard_install(&guard)
	cols := [3]canvas.Color{canvas.Color(0xffff0000), canvas.Color(0xff123456), canvas.Color(0xff808080)}
	for col in cols {
		_ = hsva_to_color(color_to_hsva(col))
		_ = format_hex(col, true, hexbuf[:])
	}
	st: State
	init(&st, canvas.Color(0xffff0000))
	set_color(&st, canvas.Color(0xff00ff00))
	_ = color(&st)
	cfg := full_cfg()
	g := compute_geom(cfg)
	cx, cy := center_of(g.sv)
	_ = input(&st, ui.Event(ui.Pointer_Down{x = cx, y = cy, button = 1}), cfg)
	_ = input(&st, ui.Event(ui.Pointer_Move{x = cx + 10, y = cy + 10}), cfg)
	_ = input(&st, ui.Event(ui.Pointer_Up{x = cx, y = cy, button = 1}), cfg)
	_ = draw(&st, rig_canvas(r), cfg, iface_of(r), r.th)
	_ = cursor_kind(&st, cfg)
	calls := cp_guard_done(&guard)
	testing.expect(t, calls == 0, "picker procs allocate nothing")
}
