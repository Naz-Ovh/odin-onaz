package mu_render

import "onaz:canvas"
import mu "vendor:microui"

// draw replays a finished microui command list onto a canvas. Clip commands
// intersect with the canvas bounds, so no write can leave the buffer.
draw :: proc(ctx: ^mu.Context, c: ^canvas.Canvas) {
	canvas.reset_clip(c)
	cmd: ^mu.Command
	for variant, ok := mu.next_command_iterator(ctx, &cmd); ok; variant, ok = mu.next_command_iterator(ctx, &cmd) {
		switch v in variant {
		case ^mu.Command_Clip:
			canvas.set_clip(c, to_canvas_rect(v.rect))
		case ^mu.Command_Rect:
			canvas.fill_rect(c, to_canvas_rect(v.rect), to_canvas(v.color))
		case ^mu.Command_Text:
			style := style_for(v.font)
			max_w := c.clip.x + c.clip.w - v.pos.x
			draw_text_to(c, style, v.pos.x, v.pos.y, v.str, v.color, max_w)
		case ^mu.Command_Icon:
			draw_icon(c, v.id, to_canvas_rect(v.rect), to_canvas(v.color))
		case ^mu.Command_Jump:
		}
	}
	canvas.reset_clip(c)
}

@(private)
draw_icon :: proc(c: ^canvas.Canvas, id: mu.Icon, rect: canvas.Rect, color: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	w := f32(max(rect.h / 24, 1))
	x0, y0 := f32(rect.x), f32(rect.y)
	x1, y1 := f32(rect.x + rect.w), f32(rect.y + rect.h)
	inset_x := f32(rect.w) * 0.22
	inset_y := f32(rect.h) * 0.22
	switch id {
	case .CLOSE:
		canvas.stroke_line(c, x0 + inset_x, y0 + inset_y, x1 - inset_x, y1 - inset_y, w, color)
		canvas.stroke_line(c, x1 - inset_x, y0 + inset_y, x0 + inset_x, y1 - inset_y, w, color)
	case .CHECK:
		pts := [][2]f32{{x0 + inset_x, y0 + f32(rect.h) * 0.52}, {x0 + f32(rect.w) * 0.42, y1 - inset_y}, {x1 - inset_x, y0 + inset_y}}
		canvas.stroke_polyline(c, pts, w, color)
	case .COLLAPSED:
		pts := [][2]f32{{x0 + inset_x, y0 + inset_y}, {x1 - inset_x, y0 + f32(rect.h) / 2}, {x0 + inset_x, y1 - inset_y}}
		canvas.stroke_polyline(c, pts, w, color, true)
	case .EXPANDED:
		pts := [][2]f32{{x0 + inset_x, y0 + inset_y}, {x0 + f32(rect.w) / 2, y1 - inset_y}, {x1 - inset_x, y0 + inset_y}}
		canvas.stroke_polyline(c, pts, w, color, true)
	case .RESIZE:
		canvas.stroke_line(c, x0 + inset_x, y1 - inset_y, x1 - inset_x, y0 + inset_y, w, color)
		canvas.stroke_line(c, x0 + f32(rect.w) * 0.45, y1 - inset_y, x1 - inset_x, y0 + f32(rect.h) * 0.45, w, color)
	case .NONE:
		canvas.stroke_rounded_rect(c, rect, 2, 1, color)
	}
}
