package platform

import win "core:sys/windows"

// Present path: the caller premultiplied ARGB buffer is copied
// (damage rows only) into a per-window top-down 32-bpp DIB
// section, then BitBlt per clipped damage rect from the memory
// DC. Alpha bytes ride along in the DIB but BitBlt ignores them
// (opaque SRCCOPY), matching the contract premultiplied model
// on an opaque window. The DIB is recreated lazily when the
// physical size changes.

@(private, require_results)
win_clip_damage_rect :: proc "contextless" (r: Rect, pw, ph: i32) -> (Rect, bool) {
	if r.w <= 0 || r.h <= 0 {
		return {}, false
	}
	x0 := max(r.x, i32(0))
	y0 := max(r.y, i32(0))
	x1 := min(r.x + r.w, pw)
	y1 := min(r.y + r.h, ph)
	if x1 <= x0 || y1 <= y0 {
		return {}, false
	}
	return {x0, y0, x1 - x0, y1 - y0}, true
}

@(private)
destroy_dib :: proc "contextless" (w: ^Windows_Window) {
	// No DIB, no painted frame: the next draw-in-place acquire
	// reports full_redraw (draw_windows.odin).
	w.dib_painted = false
	if cast(rawptr)w.dib == nil {
		w.dib_bits = nil
		w.dib_w = 0
		w.dib_h = 0
		return
	}
	dib_obj := cast(win.HGDIOBJ)w.dib
	if cast(rawptr)w.mem_dc != nil {
		_ = win.SelectObject(w.mem_dc, dib_obj)
	}
	_ = win.DeleteObject(dib_obj)
	w.dib = {}
	w.dib_bits = nil
	w.dib_w = 0
	w.dib_h = 0
}

@(private, require_results)
is_dib_ready :: proc "contextless" (w: ^Windows_Window) -> bool {
	return cast(rawptr)w.dib != nil && cast(rawptr)w.mem_dc != nil && w.dib_bits != nil && w.dib_w == w.phys_w && w.dib_h == w.phys_h && w.phys_w > 0 && w.phys_h > 0
}

@(private, require_results)
ensure_dib :: proc(w: ^Windows_Window) -> bool {
	if is_dib_ready(w) {
		return true
	}
	destroy_dib(w)
	if w.phys_w <= 0 || w.phys_h <= 0 {
		return false
	}
	total := i64(w.phys_w) * i64(w.phys_h)
	if total <= 0 || total > 0x7FFF_FFFF {
		return false
	}
	if cast(rawptr)w.mem_dc == nil {
		w.mem_dc = win.CreateCompatibleDC(nil)
		if cast(rawptr)w.mem_dc == nil {
			return false
		}
	}
	bmi: win.BITMAPINFO
	bmi.bmiHeader.biSize = win.DWORD(size_of(win.BITMAPINFOHEADER))
	bmi.bmiHeader.biWidth = win.LONG(w.phys_w)
	bmi.bmiHeader.biHeight = -win.LONG(w.phys_h)
	bmi.bmiHeader.biPlanes = 1
	bmi.bmiHeader.biBitCount = 32
	bmi.bmiHeader.biCompression = win.BI_RGB
	bits: rawptr
	dib := win.CreateDIBSection(w.mem_dc, &bmi, win.DIB_RGB_COLORS, &bits, nil, 0)
	if cast(rawptr)dib == nil || bits == nil {
		return false
	}
	old := win.SelectObject(w.mem_dc, cast(win.HGDIOBJ)dib)
	_ = old
	w.dib = dib
	w.dib_bits = bits
	w.dib_w = w.phys_w
	w.dib_h = w.phys_h
	return true
}

// copy_damage_to_dib copies one clipped rect from the caller
// buffer into the DIB section. Bounds proof: check_pixel_buffer
// validated stride*height in i64, buffer dims equal the DIB
// dims (checked in window_present), and the rect was clipped to
// those dims, so every index stays inside both buffers.
@(private)
copy_damage_to_dib :: proc(w: ^Windows_Window, buf: Pixel_Buffer, r: Rect) {
	total := int(w.dib_w) * int(w.dib_h)
	bits := cast([^]u32)w.dib_bits
	all := bits[:total]
	for row in r.y ..< r.y + r.h {
		src_off := int(row) * int(buf.stride) + int(r.x)
		dst_off := int(row) * int(w.dib_w) + int(r.x)
		copy(all[dst_off:][:int(r.w)], buf.pixels[src_off:][:int(r.w)])
	}
}

@(private, require_results)
blit_damage :: proc(w: ^Windows_Window, dc: win.HDC, r: Rect) -> bool {
	return win.BitBlt(dc, win.INT(r.x), win.INT(r.y), win.INT(r.w), win.INT(r.h), w.mem_dc, win.INT(r.x), win.INT(r.y), win.SRCCOPY) != false
}

// window_present copies the caller-owned premultiplied ARGB
// buffer into the DIB section and BitBlts each clipped damage
// rect (nil/empty damage, or damage that clips away entirely,
// presents the whole surface, mirroring Linux). The buffer
// must equal the physical size of the latest Configure.
@(require_results)
window_present :: proc(p: ^Platform, h: Window_Handle, buf: Pixel_Buffer, damage: []Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_pixel_buffer(buf); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	_ = b
	w := &b.windows[idx]
	if !w.configured || w.destroying {
		return Platform_Error.Not_Configured
	}
	if buf.width != w.phys_w || buf.height != w.phys_h {
		return Platform_Error.Bad_Buffer
	}
	if !ensure_dib(w) {
		return Platform_Error.Os_Failed
	}
	full := Rect{0, 0, w.phys_w, w.phys_h}
	use_full := len(damage) == 0
	sent_any := false
	if !use_full {
		for r in damage {
			if _, ok := win_clip_damage_rect(r, w.phys_w, w.phys_h); ok {
				sent_any = true
				break
			}
		}
		use_full = !sent_any
	}
	if use_full {
		copy_damage_to_dib(w, buf, full)
	} else {
		for r in damage {
			if clipped, ok := win_clip_damage_rect(r, w.phys_w, w.phys_h); ok {
				copy_damage_to_dib(w, buf, clipped)
			}
		}
	}
	dc := win.GetDC(w.hwnd)
	if cast(rawptr)dc == nil {
		return Platform_Error.Os_Failed
	}
	ok := true
	if use_full {
		ok = blit_damage(w, dc, full)
	} else {
		for r in damage {
			if clipped, clipped_ok := win_clip_damage_rect(r, w.phys_w, w.phys_h); clipped_ok {
				if !blit_damage(w, dc, clipped) {
					ok = false
				}
			}
		}
	}
	_ = win.ReleaseDC(w.hwnd, dc)
	if !ok {
		return Platform_Error.Os_Failed
	}
	return nil
}
