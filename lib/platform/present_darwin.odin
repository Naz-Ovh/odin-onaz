package platform

import cffi "core:c"

import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import CA "vendor:darwin/QuartzCore"
import AppKit "vendor:darwin/AppKit"

// Present path: the caller premultiplied ARGB buffer is
// copied (rows in full; damage only selects which rects
// AppKit re-displays) into a per-window backing store, a
// CGImage is created over it (<CoreGraphics/CGImage.h>:
// CGImageCreate with CGDataProviderCreateWithData) and set
// as the layer contents of the layer-backed content view
// (<QuartzCore/CALayer.h>: setContents:). Damage rects are
// passed to setNeedsDisplayInRect: in AppKit (bottom-left
// logical) coordinates so only those regions repaint;
// nil/empty or fully-clipped damage presents the whole
// surface, mirroring Linux/Windows.
//
// Pixel format: contract pixels are premultiplied ARGB
// (0xAARRGGBB) in memory order A,R,G,B per pixel on
// little-endian hosts. CGImage with
// kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst
// reads exactly that layout (<CoreGraphics/CGImage.h>).
// The backing store is owned by the window and outlives
// the CGImage (the provider does not copy); it is freed
// only after the layer contents are replaced or cleared,
// on resize/close (see clear_layer_contents).

@(private, require_results)
darwin_bitmap_info :: proc "contextless" () -> CG.BitmapInfo {
	// kCGBitmapByteOrder32Little (0x2000) |
	// kCGImageAlphaPremultipliedFirst (2).
	return CG.BitmapInfo(0x2000 | 2)
}

// ensure_back_buffer (re)allocates the present backing
// store at the window's physical size. Returns false on
// allocation failure or absurd sizes.
@(private, require_results)
ensure_back_buffer :: proc(w: ^Darwin_Window) -> bool {
	if w.phys_w <= 0 || w.phys_h <= 0 {
		return false
	}
	if w.back_w == w.phys_w && w.back_h == w.phys_h && len(w.back_pixels) > 0 {
		return true
	}
	total := i64(w.phys_w) * i64(w.phys_h)
	if total <= 0 || total > 0x7FFF_FFFF {
		return false
	}
	clear_layer_contents(w)
	if len(w.back_pixels) > 0 {
		delete(w.back_pixels)
		w.back_pixels = nil
	}
	buf := make([]u32, int(total))
	if buf == nil {
		return false
	}
	w.back_pixels = buf
	w.back_w = w.phys_w
	w.back_h = w.phys_h
	w.draw_painted = false
	return true
}

// clear_layer_contents detaches the current CGImage from
// the layer (must run before the backing store is freed).
@(private)
clear_layer_contents :: proc(w: ^Darwin_Window) {
	if w.view == nil {
		return
	}
	if layer := view_layer(w.view); layer != nil {
		CA.Layer_setContents(layer, nil)
	}
}

// copy_damage_to_back copies one clipped rect from the
// caller buffer into the backing store. Bounds proof:
// check_pixel_buffer validated stride*height in i64,
// buffer dims equal the backing dims (checked in
// window_present), and the rect was clipped to those dims,
// so every index stays inside both buffers.
@(private)
copy_damage_to_back :: proc(w: ^Darwin_Window, buf: Pixel_Buffer, r: Rect) {
	for row in r.y ..< r.y + r.h {
		src_off := int(row) * int(buf.stride) + int(r.x)
		dst_off := int(row) * int(w.back_w) + int(r.x)
		copy(w.back_pixels[dst_off:][:int(r.w)], buf.pixels[src_off:][:int(r.w)])
	}
}

// publish_back_image creates a CGImage over the whole
// backing store and installs it as the layer contents at
// the backing scale. Returns false on CG failure.
@(private, require_results)
publish_back_image :: proc(w: ^Darwin_Window) -> bool {
	if w.view == nil || len(w.back_pixels) == 0 || w.back_w <= 0 || w.back_h <= 0 {
		return false
	}
	layer := view_layer(w.view)
	if layer == nil {
		return false
	}
	provider := CG.DataProviderCreateWithData(nil, rawptr(raw_data(w.back_pixels)), cffi.size_t(len(w.back_pixels) * 4), nil)
	if provider == nil {
		return false
	}
	defer CG.DataProviderRelease(provider)
	space := CG.ColorSpaceCreateDeviceRGB()
	if space == nil {
		return false
	}
	defer CG.ColorSpaceRelease(space)
	image := CG.ImageCreate(
		cffi.size_t(w.back_w), cffi.size_t(w.back_h),
		8, 32, cffi.size_t(w.back_w * 4),
		space, darwin_bitmap_info(),
		provider, nil, false, .Default,
	)
	if image == nil {
		return false
	}
	defer CG.ImageRelease(image)
	CA.Layer_setContentsScale(layer, CG.Float(w.factor))
	layer_set_contents_image(layer, image)
	return true
}

// invalidate_damage maps clipped physical damage rects to
// AppKit logical rects (bottom-left origin) and marks them
// for redisplay. A full present invalidates the bounds.
@(private)
invalidate_damage :: proc(w: ^Darwin_Window, damage: []Rect, full: bool) {
	if w.view == nil {
		return
	}
	if full {
		AppKit.View_setNeedsDisplay(w.view, true)
		return
	}
	for r in damage {
		if clipped, ok := clip_damage_darwin(r, w.phys_w, w.phys_h); ok {
			rect := physical_rect_to_appkit(w, clipped)
			AppKit.View_setNeedsDisplayInRect(w.view, rect)
		}
	}
}

// physical_rect_to_appkit converts one physical (top-left)
// rect to an AppKit logical (bottom-left) rect.
@(private, require_results)
physical_rect_to_appkit :: proc "contextless" (w: ^Darwin_Window, r: Rect) -> NS.Rect {
	f := w.factor
	if !(f >= 0.5) {
		f = 1.0
	}
	phys_h := logical_to_physical_darwin(w.logical_h, f)
	bottom_phys := phys_h - (r.y + r.h)
	y := f64(bottom_phys) / f
	return NS.Rect{{f64(r.x) / f, y}, {f64(r.w) / f, f64(r.h) / f}}
}

// window_present copies the caller-owned premultiplied
// ARGB buffer into the backing store and publishes it as
// the layer contents, invalidating the clipped damage
// rects (nil/empty damage, or damage that clips away
// entirely, presents the whole surface, mirroring
// Linux/Windows). The buffer must equal the physical size
// of the latest Configure.
@(require_results)
window_present :: proc(p: ^Platform, h: Window_Handle, buf: Pixel_Buffer, damage: []Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_pixel_buffer(buf); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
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
	if !ensure_back_buffer(w) {
		return Platform_Error.Os_Failed
	}
	full := damage_is_full_darwin(damage, w.phys_w, w.phys_h)
	if full {
		copy_damage_to_back(w, buf, {0, 0, w.phys_w, w.phys_h})
		// A copy-in present replaces whatever draw-in-place
		// showed; the backing store now holds this frame.
		w.draw_painted = true
	} else {
		for r in damage {
			if clipped, ok := clip_damage_darwin(r, w.phys_w, w.phys_h); ok {
				copy_damage_to_back(w, buf, clipped)
			}
		}
	}
	if !publish_back_image(w) {
		return Platform_Error.Os_Failed
	}
	invalidate_damage(w, damage, full)
	return nil
}
