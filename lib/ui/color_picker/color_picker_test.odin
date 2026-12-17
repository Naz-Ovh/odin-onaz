#+build !js
// color_picker tests: fake text (dialog style), scripted
// events, exact geometry/pixels. Package-internal state is
// inspected where geometry is the contract (hit areas).
package color_picker

import "base:runtime"
import "core:math"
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
	st: State,
	fake: Fake_Text,
	th: theme.Theme,
	pixels: []u32,
	w: i32,
	h: i32,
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

// ring_point is a canvas point at angle deg (atan2 with y
// down) and radius rad from the wheel center.
ring_point :: proc(g: Geom, deg: f32, rad: f32) -> (i32, i32) {
	th := deg * DEG2RAD
	return i32(g.cx + rad * math.cos(th)), i32(g.cy + rad * math.sin(th))
}

ring_mid :: proc(g: Geom) -> f32 {
	return (g.r_outer + g.r_inner) / 2
}

// inset_point moves vertex v toward the wheel center.
inset_point :: proc(g: Geom, v: [2]f32, f: f32) -> (i32, i32) {
	return i32(v[0] + (g.cx - v[0]) * f), i32(v[1] + (g.cy - v[1]) * f)
}

full_cfg :: proc() -> Config {
	return Config{
		bounds = canvas.Rect{x = 8, y = 8, w = 260, h = 260},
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

expect_hue_near :: proc(t: ^testing.T, got: f32, want: f32, tol: f32, msg: string) {
	d := got - want
	if d < 0 {
		d = -d
	}
	if d > 180 {
		d = 360 - d
	}
	testing.expect(t, d <= tol, msg)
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
	testing.expect(t, color(&st) == red, "init red color")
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
test_wheel_hue_ring_and_360_drag :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	testing.expect(t, g.valid && g.wheel.w == g.wheel.h && g.wheel.w > 32, "wheel laid out")
	testing.expect(t, g.sv == g.wheel && g.hue == g.wheel, "legacy sv and hue alias the wheel square")
	testing.expect(t, g.r_outer > g.r_inner && g.r_inner > g.r_tri && g.r_tri > 0, "radii ordered")
	testing.expect(t, g.inner_rect.x == cfg.bounds.x + PAD && g.inner_rect.y == cfg.bounds.y + PAD && g.inner_rect.w == cfg.bounds.w - 2 * PAD && g.inner_rect.h == cfg.bounds.h - 2 * PAD, "16px padding inset on all sides")
	testing.expect(t, g.wheel.x >= g.inner_rect.x && g.wheel.y == g.inner_rect.y && g.alpha.x + g.alpha.w <= g.inner_rect.x + g.inner_rect.w, "wheel and alpha inside padded rect")
	left_gap := g.wheel.x - g.inner_rect.x
	right_gap := g.inner_rect.x + g.inner_rect.w - (g.alpha.x + g.alpha.w)
	testing.expect(t, left_gap >= 0 && right_gap >= 0 && left_gap - right_gap >= -1 && left_gap - right_gap <= 1, "wheel+alpha assembly centered in padded rect")
	testing.expect(t, g.alpha.y - 7 > cfg.bounds.y && g.alpha.y + g.alpha.h + 7 < cfg.bounds.y + cfg.bounds.h, "alpha knob extremes (center +-7px) strictly inside panel")
	thick_frac := (g.r_outer - g.r_inner) / g.r_outer
	testing.expect(t, thick_frac >= 0.13 && thick_frac <= 0.17, "ring thickness about 15 percent")
	testing.expect(t, g.r_inner - g.r_tri >= 1 && g.r_inner - g.r_tri <= 6, "triangle breathing gap")
	mid := ring_mid(g)
	// The airy gap between triangle and ring captures neither.
	gx, gy := ring_point(g, 180, g.r_inner - 2)
	res := send_down(r, cfg, gx, gy)
	testing.expect(t, res == Result{} && r.st.drag == .None, "gap down ignored")
	ex, ey := ring_point(g, 0, mid)
	res = send_down(r, cfg, ex, ey)
	testing.expect(t, res.handled, "ring east down handled")
	expect_hue_near(t, r.st.hsva.h, 0, 2, "east is hue 0")
	testing.expect(t, r.st.hsva.s == 1 && r.st.hsva.v == 1, "hue drag keeps s and v")
	sx, sy := ring_point(g, 90, mid)
	res = send_move(r, cfg, sx, sy)
	testing.expect(t, res.handled && res.changed, "ring drag to south handled")
	expect_hue_near(t, r.st.hsva.h, 90, 2, "south is hue 90")
	wx, wy := ring_point(g, 180, mid)
	_ = send_move(r, cfg, wx, wy)
	expect_hue_near(t, r.st.hsva.h, 180, 2, "west is hue 180")
	nx, ny := ring_point(g, 270, mid)
	_ = send_move(r, cfg, nx, ny)
	expect_hue_near(t, r.st.hsva.h, 270, 2, "north is hue 270")
	fx := i32(g.cx) + 400
	fy := i32(g.cy) + 400
	res = send_move(r, cfg, fx, fy)
	testing.expect(t, res.handled && res.changed, "far outside drag still captures hue")
	expect_hue_near(t, r.st.hsva.h, 45, 2, "far south-east is hue 45")
	res = send_up(r, cfg, nx, ny)
	testing.expect(t, res.handled, "ring up handled")
	expect_hue_near(t, r.st.hsva.h, 270, 2, "up applies release point")
	before := r.st.hsva
	res = send_move(r, cfg, ex, ey)
	testing.expect(t, res == Result{} && r.st.hsva == before, "move after up does nothing")
	res = send_down(r, cfg, ex, ey, 3)
	testing.expect(t, res == Result{} && r.st.drag == .None, "non-primary ring down ignored")
}

@(test)
test_sv_triangle_barycentric_vertices_clamp :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	red := canvas.Color(0xffff0000)
	init(&r.st, red)
	cfg := full_cfg()
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	hues := [3]f32{0, 90, 200}
	svs := [6][2]f32{{1, 1}, {0, 1}, {0, 0}, {0.5, 0.5}, {0.25, 0.75}, {0.8, 0.3}}
	for hd in hues {
		ph, pw, pb := tri_vertices(g, hd)
		wh, ww, wb := tri_bary(ph, pw, pb, ph)
		expect_near(t, wh, 1, 0.001, "vertex H weight")
		expect_near(t, ww, 0, 0.001, "vertex H white weight")
		expect_near(t, wb, 0, 0.001, "vertex H black weight")
		_, ww2, wb2 := tri_bary(ph, pw, pb, pw)
		expect_near(t, ww2, 1, 0.001, "vertex W weight")
		expect_near(t, wb2, 0, 0.001, "vertex W black weight")
		wh3, _, wb3 := tri_bary(ph, pw, pb, pb)
		expect_near(t, wh3, 0, 0.001, "vertex B hue weight")
		expect_near(t, wb3, 1, 0.001, "vertex B weight")
		for pair in svs {
			p := tri_sv_to_point(g, hd, pair[0], pair[1])
			wh4, ww4, wb4 := tri_bary(ph, pw, pb, p)
			expect_near(t, wh4 + ww4 + wb4, 1, 0.0001, "weights sum to one")
			expect_near(t, wh4, pair[0] * pair[1], 0.002, "forward hue weight s*v")
			expect_near(t, ww4, (1 - pair[0]) * pair[1], 0.002, "forward white weight")
			expect_near(t, wb4, 1 - pair[1], 0.002, "forward black weight")
			s2, v2 := tri_point_to_sv(g, hd, p)
			expect_near(t, s2, pair[0], 0.002, "roundtrip saturation")
			expect_near(t, v2, pair[1], 0.002, "roundtrip value")
		}
	}
	ph, pw, pb := tri_vertices(g, 0)
	init(&r.st, red)
	res := send_down(r, cfg, i32(ph[0]), i32(ph[1]))
	testing.expect(t, res.handled, "hue vertex down handled")
	expect_near(t, r.st.hsva.s, 1, 0.03, "hue vertex is pure hue saturation")
	expect_near(t, r.st.hsva.v, 1, 0.03, "hue vertex is pure hue value")
	_ = send_up(r, cfg, i32(ph[0]), i32(ph[1]))
	init(&r.st, red)
	res = send_down(r, cfg, i32(pw[0]), i32(pw[1]))
	testing.expect(t, res.handled, "white vertex down handled")
	expect_near(t, r.st.hsva.s, 0, 0.03, "white vertex saturation zero")
	expect_near(t, r.st.hsva.v, 1, 0.03, "white vertex value one")
	_ = send_up(r, cfg, i32(pw[0]), i32(pw[1]))
	init(&r.st, red)
	res = send_down(r, cfg, i32(pb[0]), i32(pb[1]))
	testing.expect(t, res.handled, "black vertex down handled")
	expect_near(t, r.st.hsva.v, 0, 0.03, "black vertex value zero")
	_ = send_up(r, cfg, i32(pb[0]), i32(pb[1]))
	init(&r.st, red)
	ccx, ccy := i32(g.cx), i32(g.cy)
	res = send_down(r, cfg, ccx, ccy)
	testing.expect(t, res.handled, "center down handled")
	expect_near(t, r.st.hsva.s, 0.5, 0.02, "centroid saturation")
	expect_near(t, r.st.hsva.v, 2.0 / 3.0, 0.02, "centroid value")
	res = send_move(r, cfg, ccx + 500, ccy)
	testing.expect(t, res.handled && res.changed, "drag past hue vertex handled")
	expect_near(t, r.st.hsva.s, 1, 0.01, "drag past hue vertex clamps saturation")
	expect_near(t, r.st.hsva.v, 1, 0.01, "drag past hue vertex clamps value")
	res = send_move(r, cfg, ccx - 500, ccy)
	testing.expect(t, res.handled, "drag past white-black edge handled")
	expect_near(t, r.st.hsva.s, 0, 0.02, "white-black edge saturation zero")
	expect_near(t, r.st.hsva.v, 0.5, 0.02, "white-black edge midpoint value")
	res = send_move(r, cfg, ccx - 500, ccy - 500)
	testing.expect(t, res.handled, "drag past black vertex handled")
	expect_near(t, r.st.hsva.s, 0, 0.03, "past black vertex saturation zero")
	expect_near(t, r.st.hsva.v, 0, 0.03, "past black vertex value zero")
	res = send_up(r, cfg, ccx, ccy)
	testing.expect(t, res.handled, "sv up handled")
	before := r.st.hsva
	res = send_move(r, cfg, ccx + 30, ccy + 30)
	testing.expect(t, res == Result{} && r.st.hsva == before, "move after up does nothing")
}

@(test)
test_alpha_pill_drag :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	testing.expect(t, g.show_alpha && g.alpha.w >= 12 && g.alpha.w <= 16, "slim alpha pill width")
	testing.expect(t, g.alpha.h == g.wheel.h, "alpha pill matches wheel height")
	gap := g.alpha.x - (g.wheel.x + g.wheel.w)
	testing.expect(t, gap >= 10 && gap <= 18, "alpha pill gap beside wheel")
	ax, _ := center_of(g.alpha)
	res := send_down(r, cfg, ax, g.alpha.y)
	testing.expect(t, res.handled, "alpha top down handled")
	testing.expect(t, r.st.hsva.a == 1, "alpha top is opaque")
	_ = send_up(r, cfg, ax, g.alpha.y)
	res = send_down(r, cfg, g.alpha.x, g.alpha.y)
	testing.expect(t, res == Result{} && r.st.drag == .None, "alpha pill corner outside rounded end ignored")
	res = send_down(r, cfg, ax, g.alpha.y)
	testing.expect(t, res.handled, "alpha down again handled")
	res = send_move(r, cfg, ax, g.alpha.y + g.alpha.h + 60)
	testing.expect(t, res.handled && res.changed, "alpha drag past bottom handled")
	testing.expect(t, r.st.hsva.a == 0, "alpha past bottom transparent")
	_ = send_move(r, cfg, ax, g.alpha.y + g.alpha.h / 2)
	expect_near(t, r.st.hsva.a, 0.5, 0.02, "alpha middle")
	res = send_up(r, cfg, ax, g.alpha.y + 2)
	testing.expect(t, res.handled, "alpha up handled")
	testing.expect(t, r.st.hsva.a > 0.95 && r.st.hsva.a < 1, "alpha up applies release point")
}

@(test)
test_preset_and_chip_clicks :: proc(t: ^testing.T) {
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
	_ = send_down(r, cfg, i32(g.cx), i32(g.cy))
	_ = send_up(r, cfg, i32(g.cx), i32(g.cy))
	testing.expect(t, color(&r.st) != red, "sv drag moved away from red")
	testing.expect(t, g.prev.w == 0 && g.prev.h == 0, "no previous half anymore")
	moved := color(&r.st)
	cx2, cy2 := center_of(g.curr)
	res = send_down(r, cfg, cx2, cy2)
	testing.expect(t, res.handled && !res.changed && color(&r.st) == moved, "preview chip only takes focus")
	_ = send_up(r, cfg, cx2, cy2)
	cfg2 := full_cfg()
	testing.expect(t, draw_cfg(r, cfg2), "builtin draw ok")
	g = r.st.geom
	testing.expect(t, g.preset_n == 16, "builtin preset count is 16")
	testing.expect(t, BUILTIN_PRESETS[0] == canvas.Color(0xff111827) && BUILTIN_PRESETS[4] == canvas.Color(0xffef4444) && BUILTIN_PRESETS[9] == canvas.Color(0xff10b981) && BUILTIN_PRESETS[15] == canvas.Color(0xffec4899), "builtin palette is the curated 16")
	testing.expect(t, g.presets[0].y == g.presets[7].y && g.presets[8].y > g.presets[0].y, "swatches lay out in 2 rows")
	testing.expect(t, g.presets[1].x - (g.presets[0].x + g.presets[0].w) == SWATCH_GAP, "swatch column gap")
	testing.expect(t, g.presets[8].y - (g.presets[0].y + g.presets[0].h) == SWATCH_GAP, "swatch row gap")
	bx, by := center_of(g.presets[12])
	res = send_down(r, cfg2, bx, by)
	testing.expect(t, res.handled && color(&r.st) == BUILTIN_PRESETS[12], "builtin preset click sets blue")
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
	_ = send_down(r, cfg, i32(g.cx), i32(g.cy))
	_ = send_up(r, cfg, i32(g.cx), i32(g.cy))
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
	_ = send_move(r, cfg, i32(g.cx), i32(g.cy))
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over triangle")
	ex, ey := ring_point(g, 0, ring_mid(g))
	_ = send_move(r, cfg, ex, ey)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over wheel ring")
	ax, ay := center_of(g.alpha)
	_ = send_move(r, cfg, ax, ay)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over alpha pill")
	vx, vy := center_of(g.curr)
	_ = send_move(r, cfg, vx, vy)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Pointer, "pointer over preview chip")
	gx, gy := ring_point(g, 180, g.r_inner - 2)
	_ = send_move(r, cfg, gx, gy)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Default, "default in wheel gap")
	_ = send_move(r, cfg, 1, 1)
	testing.expect(t, cursor_kind(&r.st, cfg) == .Default, "default outside picker")
	dis := cfg
	dis.disabled = true
	_ = send_move(r, dis, i32(g.cx), i32(g.cy))
	testing.expect(t, cursor_kind(&r.st, dis) == .Default, "disabled cursor default")
	before := r.st.hsva
	res := send_down(r, dis, i32(g.cx), i32(g.cy))
	testing.expect(t, res == Result{} && r.st.hsva == before, "disabled down ignored")
	res = send_move(r, dis, i32(g.cx) + 20, i32(g.cy) + 20)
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
test_paint_wheel_triangle_and_indicators :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	init(&r.st, canvas.Color(0xffff0000))
	cfg := full_cfg()
	fill_all(r, 0x11223344)
	testing.expect(t, draw_cfg(r, cfg), "draw ok")
	g := r.st.geom
	mid := ring_mid(g)
	ex, ey := ring_point(g, 0, mid)
	east := canvas.Color(px_at(r, ex, ey))
	testing.expect(t, chan_at(east, 16) >= 248 && chan_at(east, 8) <= 40 && chan_at(east, 0) == 0, "wheel east red")
	sx, sy := ring_point(g, 90, mid)
	south := canvas.Color(px_at(r, sx, sy))
	testing.expect(t, chan_at(south, 16) >= 110 && chan_at(south, 16) <= 145 && chan_at(south, 8) >= 248 && chan_at(south, 0) <= 16, "wheel south hue 90")
	wx, wy := ring_point(g, 180, mid)
	west := canvas.Color(px_at(r, wx, wy))
	testing.expect(t, chan_at(west, 16) <= 16 && chan_at(west, 8) >= 248 && chan_at(west, 0) >= 248, "wheel west cyan")
	nx, ny := ring_point(g, 270, mid)
	north := canvas.Color(px_at(r, nx, ny))
	testing.expect(t, chan_at(north, 16) >= 110 && chan_at(north, 16) <= 145 && chan_at(north, 8) <= 16 && chan_at(north, 0) >= 248, "wheel north hue 270")
	dx45, dy45 := ring_point(g, 315, mid)
	diag := canvas.Color(px_at(r, dx45, dy45))
	testing.expect(t, chan_at(diag, 16) >= 248 && chan_at(diag, 8) <= 16 && chan_at(diag, 0) >= 180 && chan_at(diag, 0) <= 205, "wheel north-east hue 315")
	ox, oy := ring_point(g, 45, g.r_outer + 3)
	testing.expect(t, px_at(r, ox, oy) == u32(r.th.surface), "outside rim shows clean surface")
	testing.expect(t, px_at(r, g.wheel.x + 4, g.wheel.y + 4) == u32(r.th.surface), "wheel square corner shows surface")
	ph, pw, pb := tri_vertices(g, 0)
	hx, hy := inset_point(g, ph, 0.25)
	hp := canvas.Color(px_at(r, hx, hy))
	testing.expect(t, chan_at(hp, 16) >= 220 && chan_at(hp, 8) <= 50 && chan_at(hp, 0) <= 50, "near hue vertex pure hue")
	wx2, wy2 := inset_point(g, pw, 0.25)
	wp := canvas.Color(px_at(r, wx2, wy2))
	testing.expect(t, chan_at(wp, 16) >= 200 && chan_at(wp, 8) >= 200 && chan_at(wp, 0) >= 200, "near white vertex white")
	bx, by := inset_point(g, pb, 0.25)
	bp := canvas.Color(px_at(r, bx, by))
	testing.expect(t, chan_at(bp, 16) <= 55 && chan_at(bp, 8) <= 55 && chan_at(bp, 0) <= 55, "near black vertex black")
	cc := canvas.Color(px_at(r, i32(g.cx), i32(g.cy)))
	testing.expect(t, chan_at(cc, 16) >= 160 && chan_at(cc, 16) <= 180 && chan_at(cc, 8) >= 75 && chan_at(cc, 8) <= 95 && chan_at(cc, 0) >= 75 && chan_at(cc, 0) <= 95, "triangle centroid muted red")
	// SV reticle at s=0.5, v=0.5: opaque fill plus rings.
	r.st.hsva = HSVA{h = 0, s = 0.5, v = 0.5, a = 1}
	testing.expect(t, draw_cfg(r, cfg), "reticle draw ok")
	rp := tri_sv_to_point(g, 0, 0.5, 0.5)
	rcx, rcy := i32(rp[0]), i32(rp[1])
	expect_color_close(t, canvas.Color(px_at(r, rcx, rcy)), canvas.Color(0xff804040), 3, "reticle center is current color")
	near_white, near_dark := 0, 0
	for yy in rcy - 9 ..< rcy + 10 {
		for xx in rcx - 9 ..< rcx + 10 {
			p := canvas.Color(px_at(r, xx, yy))
			if chan_at(p, 16) >= 250 && chan_at(p, 8) >= 250 && chan_at(p, 0) >= 250 {
				near_white += 1
			}
			if chan_at(p, 16) <= 100 && chan_at(p, 8) <= 100 && chan_at(p, 0) <= 100 {
				near_dark += 1
			}
		}
	}
	testing.expect(t, near_white > 0 && near_dark > 0, "reticle white and dark rings visible")
	// Hue thumb at hue 90 sits on the south ring point.
	r.st.hsva = HSVA{h = 90, s = 0.5, v = 0.5, a = 1}
	testing.expect(t, draw_cfg(r, cfg), "hue thumb draw ok")
	expect_color_close(t, canvas.Color(px_at(r, sx, sy)), hsva_to_color(HSVA{h = 90, s = 1, v = 1, a = 1}), 3, "hue thumb center is pure hue")
	// Alpha knob at a=1 sits at the top of the pill.
	ax := i32(f32(g.alpha.x) + f32(g.alpha.w) / 2)
	expect_color_close(t, canvas.Color(px_at(r, ax, g.alpha.y + 3)), hsva_to_color(HSVA{h = 90, s = 0.5, v = 0.5, a = 1}), 3, "alpha knob center is current color")
	bottom := canvas.Rect{g.alpha.x + 2, g.alpha.y + g.alpha.h - 22, g.alpha.w - 4, 18}
	bright, midtone := 0, 0
	for yy in bottom.y ..< bottom.y + bottom.h {
		for xx in bottom.x ..< bottom.x + bottom.w {
			p := canvas.Color(px_at(r, xx, yy))
			if chan_at(p, 16) >= 200 && chan_at(p, 8) >= 200 && chan_at(p, 0) >= 200 {
				bright += 1
			}
			if chan_at(p, 16) >= 140 && chan_at(p, 16) <= 215 && chan_at(p, 8) >= 140 && chan_at(p, 8) <= 215 && chan_at(p, 0) >= 140 && chan_at(p, 0) <= 215 {
				midtone += 1
			}
		}
	}
	testing.expect(t, bright > 0 && midtone > 0, "checkerboard shows through transparent pill bottom")
	testing.expect(t, px_at(r, g.alpha.x - 2, g.alpha.y + g.alpha.h / 2) == u32(r.th.surface), "outside pill corner shows surface")
	// Preview chip: the single chip shows the current color.
	r.st.hsva = HSVA{h = 240, s = 1, v = 1, a = 1}
	testing.expect(t, draw_cfg(r, cfg), "preview draw ok")
	pcx, pcy := center_of(g.curr)
	testing.expect(t, px_at(r, pcx, pcy) == 0xff0000ff, "preview chip is current blue")
	testing.expect(t, g.curr.w == CHIP_SIZE && g.curr.h == CHIP_SIZE, "preview is a single 18px chip")
	testing.expect(t, px_at(r, g.curr.x, g.curr.y) == u32(r.th.surface), "preview chip corner shows surface")
	scx, scy := center_of(g.presets[4])
	testing.expect(t, px_at(r, scx, scy) == 0xffef4444, "builtin preset red painted")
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
	canvas.set_clip(&cc, canvas.Rect{x = g.wheel.x, y = g.wheel.y, w = 8, h = 8})
	fill_all(r, 0x11223344)
	testing.expect(t, draw(&r.st, cc, cfg, iface_of(r), r.th), "clipped draw ok")
	testing.expect(t, px_at(r, g.wheel.x + 40, g.wheel.y + 2) == 0x11223344, "clip leaves outside untouched")
	testing.expect(t, px_at(r, g.wheel.x + 2, g.wheel.y + 2) == u32(r.th.surface), "clip paints surface inside")
	testing.expect(t, px_at(r, 1, 1) == 0x11223344, "clip leaves canvas corner untouched")
}

Counting_Alloc :: struct {
	calls: ^int,
	base: mem.Allocator,
}

cp_counting_alloc :: proc(ad: rawptr, mode: mem.Allocator_Mode, size: int, alignment: int, old_memory: rawptr, old_size: int, location: runtime.Source_Code_Location = #caller_location) -> ([]byte, mem.Allocator_Error) {
	ca := cast(^Counting_Alloc)ad
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		ca.calls^ += 1
	}
	return ca.base.procedure(ca.base.data, mode, size, alignment, old_memory, old_size, location)
}

Counting_Guard :: struct {
	calls: int,
	heap_ca: Counting_Alloc,
	temp_ca: Counting_Alloc,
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
	_ = input(&st, ui.Event(ui.Pointer_Down{x = i32(g.cx), y = i32(g.cy), button = 1}), cfg)
	_ = input(&st, ui.Event(ui.Pointer_Move{x = i32(g.cx) + 10, y = i32(g.cy) + 10}), cfg)
	_ = input(&st, ui.Event(ui.Pointer_Up{x = i32(g.cx), y = i32(g.cy), button = 1}), cfg)
	ex, ey := ring_point(g, 90, ring_mid(g))
	_ = input(&st, ui.Event(ui.Pointer_Down{x = ex, y = ey, button = 1}), cfg)
	_ = input(&st, ui.Event(ui.Pointer_Move{x = ex + 5, y = ey + 5}), cfg)
	_ = input(&st, ui.Event(ui.Pointer_Up{x = ex, y = ey, button = 1}), cfg)
	_ = draw(&st, rig_canvas(r), cfg, iface_of(r), r.th)
	_ = cursor_kind(&st, cfg)
	open_popover(&st)
	_ = draw_popover(&st, rig_canvas(r), canvas.Rect{x = 8, y = 8, w = 80, h = 24}, cfg, iface_of(r), r.th)
	_, _ = input_popover(&st, ui.Event(ui.Pointer_Down{x = i32(st.geom.cx), y = i32(st.geom.cy), button = 1}), cfg)
	_, _ = input_popover(&st, ui.Event(ui.Pointer_Up{x = i32(st.geom.cx), y = i32(st.geom.cy), button = 1}), cfg)
	close_popover(&st)
	calls := cp_guard_done(&guard)
	testing.expect(t, calls == 0, "picker procs allocate nothing")
}
