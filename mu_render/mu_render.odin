package mu_render

import "core:math"
import "onaz:canvas"
import "onaz:text"
import mu "vendor:microui"

// Font_Style binds one text engine at one device pixel size to a microui
// font. The pointer is the microui Font handle, so measurement callbacks
// need no globals.
Font_Style :: struct {
	engine:     ^text.Engine,
	px:         i32,
	scale120:   i32,
	cache_ptr:  rawptr,
	cache_len:  int,
	cache_hash: u32,
	cache_px:   i32,
	cache_ok:   bool,
	cache_w:    i32,
}

// make_font allocates a font style from the caller's allocator (the window
// arena). A nil engine gives fallback metrics, used by tests.
make_font :: proc(engine: ^text.Engine, px, scale120: i32, allocator := context.allocator) -> ^Font_Style {
	style := new(Font_Style, allocator)
	style.engine = engine
	style.px = max(px, 1)
	style.scale120 = max(scale120, 120)
	return style
}

style_for :: proc(font: mu.Font) -> ^Font_Style {
	if font == nil {
		return nil
	}
	return cast(^Font_Style)font
}

// font_handle returns the microui font for a style.
font_handle :: proc(style: ^Font_Style) -> mu.Font {
	return mu.Font(rawptr(style))
}

// scale_of converts a logical length to device pixels at scale120 (120ths).
scale_of :: proc(scale120, logical: i32) -> i32 {
	return i32((i64(logical) * i64(scale120) + 60) / 120)
}

@(private)
hash_str :: proc(str: string) -> u32 {
	h: u32 = 2166136261
	for b in transmute([]u8)str {
		h = (h ~ u32(b)) * 16777619
	}
	return h
}

@(private)
apply_size :: proc(style: ^Font_Style) -> bool {
	if style == nil || style.engine == nil || !style.engine.loaded {
		return false
	}
	if err := text.set_pixel_size(style.engine, style.px); err != nil {
		return false
	}
	return true
}

// width measures a string in device pixels with fallback metrics when the
// engine is unavailable.
width :: proc(style: ^Font_Style, str: string) -> i32 {
	if style == nil {
		return 0
	}
	h := hash_str(str)
	if style.cache_ok && style.cache_ptr == raw_data(str) && style.cache_len == len(str) &&
	   style.cache_hash == h && style.cache_px == style.px {
		return style.cache_w
	}
	w: i32
	if apply_size(style) {
		measured, err := text.measure(style.engine, str)
		if err == nil {
			w = measured
		}
	}
	if w == 0 {
		w = fallback_width(style.px, str)
	}
	style.cache_ptr = raw_data(str)
	style.cache_len = len(str)
	style.cache_hash = h
	style.cache_px = style.px
	style.cache_ok = true
	style.cache_w = w
	return w
}

@(private)
fallback_width :: proc(px: i32, str: string) -> i32 {
	n: i32
	for b in transmute([]u8)str {
		if b < 0x80 || b >= 0xc0 {
			n += 1
		}
	}
	return n * max(px * 3 / 5, 1)
}

// height returns the line height in device pixels.
height :: proc(style: ^Font_Style) -> i32 {
	if style == nil {
		return 0
	}
	if apply_size(style) {
		_, _, line := text.metrics(style.engine)
		if line > 0 {
			return line
		}
	}
	return style.px * 6 / 5
}

// ascent returns the ascent in device pixels.
ascent :: proc(style: ^Font_Style) -> i32 {
	if style == nil {
		return 0
	}
	if apply_size(style) {
		a, _, _ := text.metrics(style.engine)
		if a > 0 {
			return a
		}
	}
	return style.px
}

// text_width is the microui measurement callback.
text_width :: proc(font: mu.Font, str: string) -> i32 {
	return width(style_for(font), str)
}

// text_height is the microui measurement callback.
text_height :: proc(font: mu.Font) -> i32 {
	return height(style_for(font))
}

// to_canvas converts a straight-alpha microui color to premultiplied canvas.
to_canvas :: proc(c: mu.Color) -> canvas.Color {
	return canvas.rgba(c.r, c.g, c.b, c.a)
}

// to_canvas_rect converts a microui rect to a canvas rect.
to_canvas_rect :: proc(r: mu.Rect) -> canvas.Rect {
	return canvas.Rect{r.x, r.y, r.w, r.h}
}

// draw_text_to paints one line with its top at y_top, clipped to max_width.
draw_text_to :: proc(c: ^canvas.Canvas, style: ^Font_Style, x, y_top: i32, str: string, color: mu.Color, max_width: i32) {
	if style == nil || max_width <= 0 || len(str) == 0 {
		return
	}
	if apply_size(style) {
		_, derr := text.draw(style.engine, c, x, y_top + ascent(style), str, to_canvas(color), max_width)
		_ = derr
	}
}

// rounded_strips emits a rounded rect as horizontal strip commands, since
// microui rect commands are square. Corners show the background through.
@(private)
rounded_strips :: proc(ctx: ^mu.Context, rect: mu.Rect, radius: i32, color: mu.Color) {
	rad := clamp(radius, 0, min(rect.w, rect.h) / 2)
	if rad <= 0 {
		mu.draw_rect(ctx, rect, color)
		return
	}
	for dy in 0 ..< rect.h {
		inset: i32
		if dy < rad {
			inset = row_inset(rad, dy)
		} else if dy >= rect.h-rad {
			inset = row_inset(rad, rect.h-1-dy)
		}
		if rect.w-2*inset > 0 {
			mu.draw_rect(ctx, mu.Rect{rect.x + inset, rect.y + dy, rect.w - 2 * inset, 1}, color)
		}
	}
}

@(private)
row_inset :: proc(rad, dy: i32) -> i32 {
	// Circle centred at (rad, rad); row dy is rad-dy above centre.
	d := f32(rad) - f32(dy) - 0.5
	inside := f32(rad) * f32(rad) - d * d
	if inside <= 0 {
		return rad
	}
	return rad - i32(math.sqrt(inside))
}

// draw_frame replaces microui's square default frame with a rounded one
// (border, then fill inset by one device pixel). Radius is per color type.
draw_frame :: proc(ctx: ^mu.Context, rect: mu.Rect, colorid: mu.Color_Type) {
	style := style_for(ctx.style.font)
	scale120: i32 = 120
	if style != nil {
		scale120 = style.scale120
	}
	radius_logical: i32 = 8
	switch colorid {
	case .WINDOW_BG, .PANEL_BG, .TITLE_BG:
		radius_logical = 12
	case .BASE, .BASE_HOVER, .BASE_FOCUS:
		radius_logical = 10
	case .SCROLL_BASE, .SCROLL_THUMB:
		radius_logical = 6
	case .TEXT, .SELECTION_BG, .BORDER, .TITLE_TEXT, .BUTTON, .BUTTON_HOVER, .BUTTON_FOCUS:
		radius_logical = 8
	}
	radius := scale_of(scale120, radius_logical)
	border := ctx.style.colors[.BORDER]
	fill := ctx.style.colors[colorid]
	if border.a != 0 && rect.w > 2 && rect.h > 2 {
		rounded_strips(ctx, rect, radius, border)
		inner := mu.Rect{rect.x + 1, rect.y + 1, rect.w - 2, rect.h - 2}
		rounded_strips(ctx, inner, max(radius - 1, 0), fill)
	} else {
		rounded_strips(ctx, rect, radius, fill)
	}
}
