package platform

// Draw-in-place present: the app draws straight into the
// window's next presentable buffer instead of keeping a full-size
// frame of its own and copying it in.
//
//     buf, err := window_acquire_draw(p, h, {stale = stale_buf[:]})
//     // redraw buf.pixels (buf.stale as well when !buf.full_redraw)
//     err = window_present_draw(p, h, damage)
//
// buf.pixels is the compositor-facing buffer itself:
// premultiplied ARGB in physical pixels, rows tight
// (stride == width), at the size and scale of the latest
// Configure. One buffer is in flight per window; acquiring a
// second one before present is Bad_Input, and
// window_cancel_draw returns it unpresented.
//
// Buffer age is the app's correctness problem, so the contract
// reports it: buf.stale lists the rects where this buffer may
// differ from what the compositor last showed (the damage of the
// frames presented since this buffer was last drawn), and the app
// must redraw them too; buf.full_redraw means redraw every pixel
// (a never-drawn buffer, a buffer abandoned with
// window_cancel_draw, or stale rects that did not fit the caller
// storage). window_present_draw damages the app's damage union
// those stale rects, so a partial redraw never shows an older
// frame. Empty damage means the whole surface changed, as in
// window_present, and so does a present after a full_redraw
// acquire: a full repaint is never shown partially.
//
// The copy-in path (window_present with a Pixel_Buffer) keeps
// working unchanged; mixing both on one window is allowed and
// correct (a draw-in-place present clears the copy path's source
// identity, so the next copy present fills in full).

Draw_Buffer :: struct {
	pixels:         []u32,
	width:          i32,
	height:         i32,
	stride:         i32,
	// scale_permille is the scale the buffer was allocated at
	// (1000 = 1x), so the app can map logical to buffer pixels
	// without a second window_info call.
	scale_permille: i32,
	// stale is the rect list the app must redraw as well; it is
	// empty when the buffer is fully up to date and stays valid
	// until the next acquire/cancel/present on this window.
	stale:       []Rect,
	// prev_pixels/prev_stride reference the last-presented frame
	// pixels when available (nil/0 when unavailable or full_redraw).
	prev_pixels: []u32,
	prev_stride: i32,
	// full_redraw means draw every pixel; stale is then empty.
	full_redraw: bool,
}

Draw_Options :: struct {
	// stale is caller storage for the stale rect list. Nil or
	// shorter than the buffer's stale count sets full_redraw
	// instead of truncating: a partial redraw is never silently
	// wrong.
	stale: []Rect,
}

@(private, require_results)
check_draw_options :: proc(opts: Draw_Options) -> Error {
	for r in opts.stale {
		if err := check_rect(r); err != nil {
			return err
		}
	}
	return Platform_Error.None
}