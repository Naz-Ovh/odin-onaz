package platform

import win "core:sys/windows"

// Draw-in-place present on the Windows backend (draw.odin): the
// app draws straight into the window's persistent top-down 32-bpp
// DIB section and a present only BitBlts the damage rects to the
// window DC. Nothing is copied, so a window costs one full-size
// pixel buffer (the DIB) instead of two.
//
// Buffer age is trivial here: the DIB keeps its content between
// frames, so a partial redraw is always correct and stale is
// always empty. full_redraw is set only when the DIB was just
// (re)created — first draw or a physical size change — because
// its pixels are then undefined.

@(require_results)
window_acquire_draw :: proc(p: ^Platform, h: Window_Handle, opts: Draw_Options = {}) -> (Draw_Buffer, Error) {
	if err := check_window(p, h); err != nil {
		return {}, err
	}
	if err := check_draw_options(opts); err != nil {
		return {}, err
	}
	b, idx, lerr := lookup_window(p, h)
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
	// fresh is what full_redraw reports: a DIB that no present
	// has shown yet holds undefined pixels (first draw, size
	// change, or a draw that was cancelled), so this one must
	// repaint everything and its present shows the whole client
	// area.
	fresh := !w.dib_painted
	if !ensure_dib(w) || w.dib_bits == nil || w.dib_w != w.phys_w || w.dib_h != w.phys_h {
		return {}, Platform_Error.Os_Failed
	}
	total := int(w.dib_w) * int(w.dib_h)
	w.draw_active = true
	w.draw_fresh = fresh
	pixels := ([^]u32)(w.dib_bits)[:total]
	prev_pixels: []u32
	prev_stride: i32
	if !fresh {
		prev_pixels = pixels
		prev_stride = w.dib_w
	}
	return Draw_Buffer{
		pixels = pixels,
		width = w.dib_w,
		height = w.dib_h,
		stride = w.dib_w,
		scale_permille = w.scale_permille,
		prev_pixels = prev_pixels,
		prev_stride = prev_stride,
		full_redraw = fresh,
	}, nil
}

// window_present_draw presents the DIB the app drew into: each
// clipped damage rect is BitBlt'd to the window DC (nil/empty or
// fully clipped damage presents the whole surface, as in
// window_present, and so does a DIB no present has shown yet).
// The DIB is the frame, so this copies nothing.
@(require_results)
window_present_draw :: proc(p: ^Platform, h: Window_Handle, damage: []Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if !w.draw_active {
		return Platform_Error.Bad_Input
	}
	if !is_dib_ready(w) {
		w.draw_active = false
		return Platform_Error.Os_Failed
	}
	full := Rect{0, 0, w.dib_w, w.dib_h}
	// A fresh DIB (the acquire asked for a full redraw) has
	// undefined pixels outside what the app painted, so the whole
	// client area is repainted whatever damage was passed.
	sent_any := false
	if !w.draw_fresh {
		for r in damage {
			if _, ok := win_clip_damage_rect(r, w.dib_w, w.dib_h); ok {
				sent_any = true
				break
			}
		}
	}
	dc := win.GetDC(w.hwnd)
	if cast(rawptr)dc == nil {
		w.draw_active = false
		return Platform_Error.Os_Failed
	}
	ok := true
	if !sent_any {
		ok = blit_damage(w, dc, full)
	} else {
		for r in damage {
			if clipped, clipped_ok := win_clip_damage_rect(r, w.dib_w, w.dib_h); clipped_ok {
				if !blit_damage(w, dc, clipped) {
					ok = false
				}
			}
		}
	}
	_ = win.ReleaseDC(w.hwnd, dc)
	w.draw_active = false
	w.draw_fresh = false
	if !ok {
		return Platform_Error.Os_Failed
	}
	w.dib_painted = true
	return nil
}

// window_cancel_draw drops the acquired buffer without a present.
// The DIB keeps whatever was drawn (it is the window's back
// buffer), but nothing reaches the screen until a later present
// covers those pixels, so a cancelled draw costs no redraw.
@(require_results)
window_cancel_draw :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if !w.draw_active {
		return Platform_Error.Bad_Input
	}
	// The DIB keeps what was drawn (it is the window's back
	// buffer), so the fresh flag only mattered for the present
	// that would have followed this draw.
	w.draw_active = false
	w.draw_fresh = false
	return nil
}