package platform

// Draw-in-place present on the macOS backend (draw.odin):
// the app draws straight into the window's persistent
// backing store (the same buffer window_present copies
// into) and a present only publishes it as the layer
// contents. Nothing is copied at present time, so a
// window costs one full-size pixel buffer.
//
// Buffer age is trivial here (same rule as the Windows
// DIB): the backing store keeps its content between
// frames, so a partial redraw is always correct and
// stale is always empty. full_redraw is set only when
// the store was just (re)created - first draw or a
// physical size change - because its pixels are then
// undefined. Mixing with window_present: a copy-in
// present overwrites the store and marks it painted, so
// the next acquire is not fresh (present_darwin.odin).

@(require_results)
window_acquire_draw :: proc(p: ^Platform, h: Window_Handle, opts: Draw_Options = {}) -> (Draw_Buffer, Error) {
	if err := check_window(p, h); err != nil {
		return {}, err
	}
	if err := check_draw_options(opts); err != nil {
		return {}, err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return {}, lerr
	}
	w := &b.windows[idx]
	if !w.configured || w.destroying {
		return {}, Platform_Error.Not_Configured
	}
	if w.draw_active {
		return {}, Platform_Error.Bad_Input
	}
	fresh := !w.draw_painted
	if !ensure_back_buffer(w) || len(w.back_pixels) == 0 {
		return {}, Platform_Error.Os_Failed
	}
	// ensure_back_buffer resets draw_painted on resize;
	// recompute fresh after it so a resized store still
	// reports full_redraw.
	fresh = fresh || !w.draw_painted
	w.draw_active = true
	w.draw_fresh = fresh
	prev_pixels: []u32
	prev_stride: i32
	if !fresh {
		prev_pixels = w.back_pixels
		prev_stride = w.back_w
	}
	return Draw_Buffer{
		pixels = w.back_pixels,
		width = w.back_w,
		height = w.back_h,
		stride = w.back_w,
		scale_permille = w.scale_permille,
		prev_pixels = prev_pixels,
		prev_stride = prev_stride,
		full_redraw = fresh,
	}, nil
}

// window_present_draw publishes the backing store the app
// drew into, invalidating the clipped damage rects
// (nil/empty or fully clipped damage presents the whole
// surface, as in window_present, and so does a store no
// present has shown yet). The store is the frame, so
// this copies nothing.
@(require_results)
window_present_draw :: proc(p: ^Platform, h: Window_Handle, damage: []Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if !w.draw_active {
		return Platform_Error.Bad_Input
	}
	if len(w.back_pixels) == 0 || w.back_w != w.phys_w || w.back_h != w.phys_h {
		w.draw_active = false
		return Platform_Error.Os_Failed
	}
	full := w.draw_fresh || damage_is_full_darwin(damage, w.phys_w, w.phys_h)
	if !publish_back_image(w) {
		w.draw_active = false
		return Platform_Error.Os_Failed
	}
	invalidate_damage(w, damage, full)
	w.draw_active = false
	w.draw_fresh = false
	w.draw_painted = true
	return nil
}

// window_cancel_draw drops the acquired buffer without a
// present. The backing store keeps whatever was drawn
// (it is the window's frame buffer), but nothing reaches
// the screen until a later present covers those pixels,
// so a cancelled draw costs no redraw - same rule as
// Windows.
@(require_results)
window_cancel_draw :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if !w.draw_active {
		return Platform_Error.Bad_Input
	}
	w.draw_active = false
	w.draw_fresh = false
	return nil
}
