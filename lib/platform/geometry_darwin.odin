package platform

import AppKit "vendor:darwin/AppKit"

// Geometry sync for the macOS backend: cached logical/
// physical size, backing factor, permille and state
// refresh from the live NSWindow, Configure/Scale_Changed
// emission, and the NSWindowStyleMask choice at open.
// (windowDidResize: / viewDidChangeBackingProperties:
// call sync_on_resize_darwin; window_info reads the
// cache after sync_geometry_darwin.)

// sync_geometry_darwin refreshes cached logical/physical
// size, backing factor, permille and state from the live
// window. Returns true when logical size, scale or state
// changed.
@(private, require_results)
sync_geometry_darwin :: proc "contextless" (w: ^Darwin_Window) -> bool {
	if w == nil || w.window == nil {
		return false
	}
	frame := AppKit.Window_frame(w.window)
	lw := i32(frame.size.width + 0.5)
	lh := i32(frame.size.height + 0.5)
	if lw <= 0 || lh <= 0 {
		return false
	}
	factor := f64(AppKit.Window_backingScaleFactor(w.window))
	if !(factor >= 0.5) {
		factor = 1.0
	}
	pw := logical_to_physical_darwin(lw, factor)
	ph := logical_to_physical_darwin(lh, factor)
	new_permille := permille_of_factor(factor)
	new_state: bit_set[Window_State]
	if AppKit.Window_isZoomed(w.window) {
		new_state += {.Maximized}
	}
	if AppKit.Window_isMiniaturized(w.window) {
		new_state += {.Minimized}
	}
	if w.fullscreen {
		new_state += {.Fullscreen}
	}
	changed := lw != w.logical_w || lh != w.logical_h || pw != w.phys_w || ph != w.phys_h || new_permille != w.scale_permille || new_state != w.state
	w.logical_w = lw
	w.logical_h = lh
	w.phys_w = pw
	w.phys_h = ph
	w.factor = factor
	w.scale_permille = new_permille
	w.state = new_state
	return changed
}

// emit_configure_darwin queues the current cached geometry
// as Configure.
@(private)
emit_configure_darwin :: proc "contextless" (b: ^Darwin_Backend, w: ^Darwin_Window) {
	_ = queue_push_darwin(b, Event(Configure{
		window = w.handle,
		logical_w = w.logical_w,
		logical_h = w.logical_h,
		physical_w = w.phys_w,
		physical_h = w.phys_h,
		scale_permille = w.scale_permille,
		state = w.state,
	}))
}

@(private)
emit_scale_changed_darwin :: proc "contextless" (b: ^Darwin_Backend, w: ^Darwin_Window) {
	_ = queue_push_darwin(b, Event(Scale_Changed{
		window = w.handle,
		logical_w = w.logical_w,
		logical_h = w.logical_h,
		physical_w = w.phys_w,
		physical_h = w.phys_h,
		scale_permille = w.scale_permille,
	}))
}

// sync_on_resize_darwin is the windowDidResize geometry
// path: refresh the cache and emit Configure when the
// logical size, scale, state or physical size changed.
@(private)
sync_on_resize_darwin :: proc "contextless" (b: ^Darwin_Backend, w: ^Darwin_Window) {
	changed := sync_geometry_darwin(w)
	if changed || !w.configured {
		w.configured = true
		emit_configure_darwin(b, w)
	}
}

// style_mask_for_darwin is the NSWindowStyleMask for the
// options (<AppKit/NSWindow.h>): Titled|Closable|
// Miniaturizable always, Resizable unless fixed/not
// resizable, FullSizeContentView for custom titlebars.
@(private, require_results)
style_mask_for_darwin :: proc "contextless" (opts: Window_Options, fixed: bool) -> AppKit.WindowStyleMask {
	mask: AppKit.WindowStyleMask = {.Titled, .Closable, .Miniaturizable}
	if opts.resizable && !fixed {
		mask += {.Resizable}
	}
	if opts.titlebar == .Custom {
		mask += {.FullSizeContentView}
	}
	return mask
}

