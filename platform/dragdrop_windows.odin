package platform

import win "core:sys/windows"

// Windows W5: custom-titlebar frame/shadow, cursor shapes, file
// drag-and-drop in and caption double-click. Pure conversion and
// hit-test math lives in drop_convert.odin (testable on Linux);
// this file is the Win32 calls that use it. File suffix selects
// the Windows backend at compile time.

// WVR_REDRAW (winuser.h, WM_NCCALCSIZE return): the whole window
// is redrawn. WVR_VALIDRECTS (0x0400) cannot be combined with
// other flags, so the maximized inset path returns WVR_REDRAW.
WVR_REDRAW :: win.LRESULT(0x0300)

// max_drop_paths is the per-drop path cap (matches
// WIN_MAX_DROP_PATHS in window_windows.odin).
max_drop_paths :: 16

// frame_metrics returns the sizing-frame thickness plus padded
// border at the window DPI, the same metrics WM_GETMINMAXINFO
// uses for the maximized position adjustment.
@(private, require_results)
frame_metrics :: proc "contextless" (hwnd: win.HWND, dpi: u32) -> (i32, i32) {
	d := dpi
	if d == 0 {
		d = win.GetDpiForWindow(hwnd)
	}
	if d == 0 {
		d = 96
	}
	fx := win.GetSystemMetricsForDpi(win.SM_CXSIZEFRAME, win.UINT(d)) + win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, win.UINT(d))
	fy := win.GetSystemMetricsForDpi(win.SM_CYSIZEFRAME, win.UINT(d)) + win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, win.UINT(d))
	return i32(fx), i32(fy)
}

// ensure_frame_extended extends the DWM frame 1px into the
// client area of a custom-titlebar window once, so the drop
// shadow and resize border survive WM_NCCALCSIZE removing the
// standard frame (Windows Vista+ behaviour; see
// handle_nccalcsize). Failure is benign (no shadow) and not
// retried. Native-titlebar windows keep the default frame.
@(private)
ensure_frame_extended :: proc "contextless" (w: ^Windows_Window) {
	if w.frame_extended || w.titlebar != .Custom || !hwnd_is_valid(w.hwnd) {
		return
	}
	w.frame_extended = true
	margins := win.MARGINS{cxLeftWidth = 1, cxRightWidth = 1, cyTopHeight = 1, cyBottomHeight = 1}
	_ = DwmExtendFrameIntoClientArea(w.hwnd, &margins)
}

// handle_nccalcsize removes the standard frame of a custom
// titlebar window. Non-maximized: return 0 with rgrc[0] untouched
// (client = whole window rect; from Vista the extended DWM frame
// is unaffected and keeps the shadow). Maximized: Windows places
// the window rect one frame outside the work area, so inset
// rgrc[0] by the frame metrics (nccalcsize_client_rect) and
// return WVR_REDRAW - without this the maximized client starts
// one frame down/right of the work area (the 1px sliver bug).
@(private, require_results)
handle_nccalcsize :: proc "contextless" (hwnd: win.HWND, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM) -> win.LRESULT {
	if w_param == 0 {
		return win.DefWindowProcW(hwnd, win.WM_NCCALCSIZE, w_param, l_param)
	}
	if .Maximized not_in w.state && win.IsZoomed(hwnd) == false {
		return 0
	}
	if l_param == 0 {
		return WVR_REDRAW
	}
	params := cast(^win.NCCALCSIZE_PARAMS)cast(rawptr)uintptr(l_param)
	r := params.rgrc[0]
	fx, fy := frame_metrics(hwnd, w.dpi)
	r0 := Rect{x = i32(r.left), y = i32(r.top), w = i32(r.right - r.left), h = i32(r.bottom - r.top)}
	inset := nccalcsize_client_rect(r0, true, fx, fy)
	params.rgrc[0].left = win.LONG(inset.x)
	params.rgrc[0].top = win.LONG(inset.y)
	params.rgrc[0].right = win.LONG(inset.x + inset.w)
	params.rgrc[0].bottom = win.LONG(inset.y + inset.h)
	return WVR_REDRAW
}

// handle_nchittest_custom maps a WM_NCHITTEST screen point to an
// HT* code for a custom titlebar: the point is tested in
// window-relative coordinates (lParam is screen coords; the
// window top-left is subtracted) minus the maximized frame inset
// (hit_code_for_screen_point). Drag-rect presses become
// HTCAPTION, so DefWindowProc runs the modal move/size loops and
// caption double-click; Aero snap (Win+arrows, drag to edges)
// keeps working because the system still owns the frame loop.
@(private, require_results)
handle_nchittest_custom :: proc "contextless" (hwnd: win.HWND, w: ^Windows_Window, l_param: win.LPARAM) -> win.LRESULT {
	px, py := lparam_xy(u32(l_param))
	wrect: win.RECT
	ox, oy: i32 = 0, 0
	if win.GetWindowRect(hwnd, &wrect) != false {
		ox = i32(wrect.left)
		oy = i32(wrect.top)
	}
	fx, fy := frame_metrics(hwnd, w.dpi)
	maximized := .Maximized in w.state || win.IsZoomed(hwnd) != false
	hit := hit_code_for_screen_point(px - ox, py - oy, w.phys_w, w.phys_h, w.drag_rect, w.drag_valid, resize_edge_px(w.dpi), w.resizable, maximized, fx, fy)
	return win.LRESULT(hit)
}

// load_cursor_for returns (and caches) the stock cursor for a
// kind via LoadCursorW/MAKEINTRESOURCEW; a failed load other
// than .Default falls back to the arrow, and .Default loads the
// arrow (used only when the hidden default is re-shown on other
// kinds / leave paths that call SetCursor).
@(private, require_results)
load_cursor_for :: proc "contextless" (b: ^Windows_Backend, kind: Cursor_Kind) -> win.HCURSOR {
	idx := int(kind)
	if idx < 0 || idx >= len(b.cursors) {
		return {}
	}
	if !b.cursor_loaded[idx] {
		b.cursor_loaded[idx] = true
		name := cast(win.LPCWSTR)win.MAKEINTRESOURCEW(int(cursor_resource_ids(kind)))
		b.cursors[idx] = win.LoadCursorW(nil, name)
	}
	if cast(rawptr)b.cursors[idx] == nil && kind != .Default {
		return load_cursor_for(b, .Default)
	}
	return b.cursors[idx]
}

// apply_cursor sets the effective cursor now (WM_SETCURSOR and
// window_set_cursor): edge resize kinds win over the wanted kind
// in custom mode while the pointer is over a resize edge; every
// kind (.Default is the arrow, as on Linux) SetCursors its stock
// shape. The pointer is never hidden: the contract has no hidden
// kind, and ShowCursor's display counter would drift if toggled
// per WM_SETCURSOR.
@(private)
apply_cursor :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	kind := w.cursor_want
	if w.titlebar == .Custom && hwnd_is_valid(w.hwnd) {
		pt: win.POINT
		if win.GetCursorPos(&pt) != false && win.ScreenToClient(w.hwnd, &pt) != false {
			hit := hit_test_client(pt.x, pt.y, w.phys_w, w.phys_h, w.drag_rect, w.drag_valid, resize_edge_px(w.dpi), w.resizable && !w.fixed, .Maximized in w.state)
			if edge_kind, is_edge := hit_code_cursor_kind(hit); is_edge {
				kind = edge_kind
			}
		}
	}
	cursor := load_cursor_for(b, kind)
	if cast(rawptr)cursor != nil {
		_ = win.SetCursor(cursor)
	}
}

// caption_double_click toggles maximize on a caption
// double-click (WM_NCLBUTTONDBLCLK over the drag region): the
// system sends this only for HTCAPTION hits. A fixed-size window
// declines, mirroring window_toggle_maximize.
@(private)
caption_double_click :: proc "contextless" (w: ^Windows_Window) {
	if w.fixed {
		return
	}
	if win.IsZoomed(w.hwnd) != false {
		_ = win.ShowWindow(w.hwnd, win.SW_RESTORE)
	} else {
		_ = win.ShowWindow(w.hwnd, win.SW_MAXIMIZE)
	}
}

// handle_drop_batch converts one WM_DROPFILES batch into a
// File_Drop event, the same event Linux emits from
// text/uri-list (dragdrop_linux.odin). Checked lengths throughout:
// the count comes from DragQueryFileW(-1); each path's length is
// queried before copying and capped at the drop buffer (1024
// wide units) with an explicit overflow guard on need+1; a path
// longer than the buffer is truncated at a whole UTF-8 rune
// (drop_utf16_to_utf8), never a partial sequence, and a path that
// converts to zero bytes is skipped. At most max_drop_paths (16)
// paths are taken. DragFinish always runs. The drop point is
// client-relative (HDROP points are already client coordinates).
@(private)
handle_drop_batch :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM) {
	drop := cast(win.HDROP)cast(rawptr)uintptr(w_param)
	pt: win.POINT
	_ = win.DragQueryPoint(drop, &pt)
	defer win.DragFinish(drop)
	total := win.DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
	if total == 0 {
		return
	}
	collected: [max_drop_paths]string
	count := 0
	for i: win.UINT = 0; i < total && count < max_drop_paths; i += 1 {
		need := win.DragQueryFileW(drop, i, nil, 0)
		if need == 0 {
			continue
		}
		// need+1 with an explicit overflow guard (need is UINT;
		// a hostile count near 2^32 must not wrap into a short copy).
		if need == 0xFFFF_FFFF {
			continue
		}
		want := need + 1
		cap_units := win.UINT(len(b.drop_name_buf))
		if want > cap_units {
			want = cap_units
		}
		wide_dst := cast(win.LPWSTR)raw_data(b.drop_name_buf[:])
		got := win.DragQueryFileW(drop, i, wide_dst, want)
		n := int(got)
		if n > len(b.drop_name_buf) {
			n = len(b.drop_name_buf)
		}
		if n == 0 {
			continue
		}
		s := scratch_utf16(b, b.drop_name_buf[:n])
		if len(s) == 0 {
			continue
		}
		collected[count] = s
		count += 1
	}
	if count == 0 {
		return
	}
	slot := b.drop_path_head % len(b.drop_path_sets)
	b.drop_path_head += 1
	for i in 0 ..< count {
		b.drop_path_sets[slot][i] = collected[i]
	}
	_ = queue_push(b, Event(File_Drop{window = w.handle, x = pt.x, y = pt.y, paths = b.drop_path_sets[slot][:count]}))
}
