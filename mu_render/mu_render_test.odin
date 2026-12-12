package mu_render

import "core:testing"
import "onaz:canvas"
import mu "vendor:microui"

@(test)
test_to_canvas_premultiplies :: proc(t: ^testing.T) {
	testing.expect_value(t, u32(to_canvas(mu.Color{255, 0, 0, 255})), u32(0xffff0000))
	testing.expect_value(t, u32(to_canvas(mu.Color{0, 0, 0, 0})), u32(0))
	half := to_canvas(mu.Color{255, 0, 0, 128})
	testing.expect(t, u32(half)>>24 == 128, "alpha preserved")
	testing.expect(t, (u32(half)>>16)&0xff > 120 && (u32(half)>>16)&0xff <= 128, "red premultiplied")
}

@(private)
test_ctx :: proc(style: ^Font_Style) -> ^mu.Context {
	ctx := new(mu.Context, context.temp_allocator)
	mu.init(ctx)
	ctx.text_width = text_width
	ctx.text_height = text_height
	ctx.style.font = font_handle(style)
	return ctx
}

@(test)
test_draw_rect_clipped_to_canvas :: proc(t: ^testing.T) {
	style := make_font(nil, 12, 120, context.temp_allocator)
	ctx := test_ctx(style)
	pixels := make([]u32, 8 * 8, context.temp_allocator)
	c := canvas.canvas_make(pixels, 8, 8, 8)
	mu.begin(ctx)
	testing.expect(t, mu.begin_window(ctx, "t", mu.Rect{0, 0, 20, 20}, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE, .NO_SCROLL, .NO_FRAME}))
	mu.draw_rect(ctx, mu.Rect{6, 6, 10, 10}, mu.Color{255, 0, 0, 255})
	mu.draw_text(ctx, ctx.style.font, "hi", mu.Vec2{0, 0}, mu.Color{0, 0, 0, 255})
	mu.end_window(ctx)
	mu.end(ctx)
	draw(ctx, &c)
	testing.expect_value(t, pixels[7 * 8 + 7], u32(0xffff0000))
	testing.expect_value(t, pixels[0], u32(0))
}

@(test)
test_rounded_frame_corners_transparent :: proc(t: ^testing.T) {
	style := make_font(nil, 12, 120, context.temp_allocator)
	ctx := test_ctx(style)
	ctx.style.colors[.BUTTON] = mu.Color{0, 200, 0, 255}
	ctx.style.colors[.BORDER] = mu.Color{0, 0, 0, 0}
	pixels := make([]u32, 24 * 24, context.temp_allocator)
	c := canvas.canvas_make(pixels, 24, 24, 24)
	mu.begin(ctx)
	testing.expect(t, mu.begin_window(ctx, "t", mu.Rect{0, 0, 24, 24}, {.NO_TITLE, .NO_RESIZE, .NO_CLOSE, .NO_SCROLL, .NO_FRAME}))
	mu.draw_rect(ctx, mu.Rect{0, 0, 24, 24}, mu.Color{0, 0, 0, 0})
	draw_frame(ctx, mu.Rect{2, 2, 20, 20}, .BUTTON)
	mu.end_window(ctx)
	mu.end(ctx)
	draw(ctx, &c)
	testing.expect_value(t, pixels[2 * 24 + 2], u32(0))
	testing.expect_value(t, pixels[12 * 24 + 12] >> 8 & 0xff, u32(200))
}

@(test)
test_fallback_width_monotonic :: proc(t: ^testing.T) {
	style := make_font(nil, 10, 120, context.temp_allocator)
	testing.expect(t, width(style, "abcd") > width(style, "ab"), "wider string measures wider")
	testing.expect_value(t, height(style), i32(12))
}
