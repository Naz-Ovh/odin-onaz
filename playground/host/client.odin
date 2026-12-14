package host

import "onaz:gfx/canvas"
import plat "onaz:platform"
import "onaz:ui"

// Thin playground host on top of onaz:platform. All Wayland
// work (connection, epoll, pools, gestures, cursors, repeat)
// lives in the platform backend; this file only translates
// platform event batches into the host Event stream the
// inspector already consumes, and owns the canvas pixel buffer
// begin returns (copied into the platform by present). One
// thread: request_frame after open and on input, then begin
// once per Frame, draw the full canvas, present, ack. Text
// bytes are copied into the host queue and stay valid until the
// next next/next_timeout call, as before.

MIN_WIDTH :: 640
MIN_HEIGHT :: 420
DEFAULT_WIDTH :: 960
DEFAULT_HEIGHT :: 640

@(private, require_results)
queue_push :: proc(h: ^Host, ev: Event) -> bool {
	if h.queue_count >= HOST_QUEUE_CAP {
		return false
	}
	idx := (h.queue_head + h.queue_count) % HOST_QUEUE_CAP
	h.queue[idx].ev = ev
	h.queue[idx].text_len = 0
	h.queue_count += 1
	return true
}

@(private, require_results)
queue_push_input :: proc(h: ^Host, input: ui.Event) -> bool {
	return queue_push(h, Event{kind = .Input, input = input})
}

@(private, require_results)
queue_push_text :: proc(h: ^Host, text: string) -> bool {
	if h.queue_count >= HOST_QUEUE_CAP {
		return false
	}
	idx := (h.queue_head + h.queue_count) % HOST_QUEUE_CAP
	entry := &h.queue[idx]
	n := min(len(text), HOST_TEXT_CAP)
	copy(entry.text[:], transmute([]byte)text[:n])
	entry.text_len = n
	entry.ev = Event{kind = .Input, input = ui.Text_Input{bytes = entry.text[:n]}}
	h.queue_count += 1
	return true
}

@(private, require_results)
queue_push_ime_preedit :: proc(h: ^Host, text: string, cursor_begin: i32, cursor_end: i32) -> bool {
	if h.queue_count >= HOST_QUEUE_CAP {
		return false
	}
	idx := (h.queue_head + h.queue_count) % HOST_QUEUE_CAP
	entry := &h.queue[idx]
	n := min(len(text), HOST_TEXT_CAP)
	copy(entry.text[:], transmute([]byte)text[:n])
	entry.text_len = n
	entry.ev = Event{kind = .Input, input = ui.Ime_Preedit{bytes = entry.text[:n], cursor_begin = cursor_begin, cursor_end = cursor_end}}
	h.queue_count += 1
	return true
}

// queue_push_ime_commit forwards a commit whole: text
// longer than one queue entry is split into sequential
// Ime_Commit chunks (the core inserts each at the moving
// caret, so the reassembled text lands intact). A commit
// that needs more entries than the queue holds returns
// false after queueing what fit.
@(private, require_results)
queue_push_ime_commit :: proc(h: ^Host, text: string) -> bool {
	if len(text) == 0 {
		if h.queue_count >= HOST_QUEUE_CAP {
			return false
		}
		idx := (h.queue_head + h.queue_count) % HOST_QUEUE_CAP
		entry := &h.queue[idx]
		entry.text_len = 0
		entry.ev = Event{kind = .Input, input = ui.Ime_Commit{bytes = entry.text[:0]}}
		h.queue_count += 1
		return true
	}
	ok := true
	for off := 0; off < len(text); {
		if h.queue_count >= HOST_QUEUE_CAP {
			return false
		}
		n := min(len(text) - off, HOST_TEXT_CAP)
		// Never split a rune across chunks.
		for n > 0 && off + n < len(text) && !utf8_boundary(text, off + n) {
			n -= 1
		}
		if n <= 0 {
			n = min(len(text) - off, HOST_TEXT_CAP)
		}
		idx := (h.queue_head + h.queue_count) % HOST_QUEUE_CAP
		entry := &h.queue[idx]
		copy(entry.text[:], transmute([]byte)text[off:off + n])
		entry.text_len = n
		entry.ev = Event{kind = .Input, input = ui.Ime_Commit{bytes = entry.text[:n]}}
		h.queue_count += 1
		off += n
	}
	return ok
}

// utf8_boundary reports whether off is a rune boundary.
utf8_boundary :: proc(s: string, off: int) -> bool {
	if off <= 0 || off >= len(s) {
		return true
	}
	return s[off] < 0x80 || s[off] >= 0xc0
}

@(private, require_results)
queue_push_move :: proc(h: ^Host, move: ui.Pointer_Move) -> bool {
	if h.queue_count > 0 {
		tail := &h.queue[(h.queue_head + h.queue_count - 1) % HOST_QUEUE_CAP]
		if _, is_move := tail.ev.input.(ui.Pointer_Move); is_move {
			tail.ev.input = move
			return true
		}
	}
	return queue_push_input(h, move)
}

@(private, require_results)
queue_pop :: proc(h: ^Host) -> (Event, bool) {
	if h.queue_count == 0 {
		return {}, false
	}
	ev := h.queue[h.queue_head].ev
	h.queue_head = (h.queue_head + 1) % HOST_QUEUE_CAP
	h.queue_count -= 1
	return ev, true
}

@(private, require_results)
host_valid :: proc(h: ^Host) -> bool {
	return h != nil && h.opened && h.platform != nil && h.window != 0
}

// sync_cached_from_info refreshes the negotiated-mode and
// maximized caches from the platform window info.
@(private)
sync_cached_from_info :: proc(h: ^Host) {
	if !host_valid(h) {
		return
	}
	info, err := plat.window_info(h.platform, h.window)
	if err == nil {
		h.custom_cached = info.custom_titlebar
		h.maximized_cached = .Maximized in info.state
	}
}

// ensure_pixels (re)allocates the canvas buffer at a physical
// size. While a frame is being drawn the new size is deferred
// until present, so the canvas being painted is never freed
// under the caller.
@(private, require_results)
ensure_pixels :: proc(h: ^Host, pw, ph: i32) -> bool {
	if pw <= 0 || ph <= 0 {
		return false
	}
	if h.drawing {
		h.pend_phys_w = pw
		h.pend_phys_h = ph
		h.phys_pending = true
		return true
	}
	if h.pixels != nil && h.phys_w == pw && h.phys_h == ph {
		return true
	}
	count := i64(pw) * i64(ph)
	if count <= 0 || count > 268435455 {
		return false
	}
	fresh := make([]u32, int(count), h.allocator)
	if fresh == nil {
		return false
	}
	if h.pixels != nil {
		delete(h.pixels, h.allocator)
	}
	h.pixels = fresh
	h.phys_w = pw
	h.phys_h = ph
	h.phys_pending = false
	return true
}

@(private, require_results)
process_batch :: proc(h: ^Host, batch: []plat.Event) -> bool {
	for ev in batch {
		switch e in ev {
		case plat.Configure:
			h.configured = true
			h.maximized_cached = .Maximized in e.state
			if !ensure_pixels(h, e.physical_w, e.physical_h) {
				return false
			}
		case plat.Scale_Changed:
			h.configured = true
			if !ensure_pixels(h, e.physical_w, e.physical_h) {
				return false
			}
		case plat.Frame:
			_ = queue_push(h, Event{kind = .Frame})
		case plat.Pointer_Enter:
			_ = queue_push_move(h, ui.Pointer_Move{x = e.x, y = e.y, buttons = held_mask(e.buttons)})
		case plat.Pointer_Leave:
			// Cancel, never a synthesized up: an up at the leave
			// point could wrongly activate the pressed node. Move
			// off-surface first so hover clears too (as before).
			_ = queue_push_input(h, ui.Pointer_Move{x = -100, y = -100, buttons = 0})
			_ = queue_push_input(h, ui.Cancel{})
		case plat.Pointer_Move:
			_ = queue_push_move(h, ui.Pointer_Move{x = e.x, y = e.y, buttons = held_mask(e.buttons)})
		case plat.Pointer_Button:
			if button, known := ui_button_number(e.button); known {
				if e.pressed {
					_ = queue_push_input(h, ui.Pointer_Down{x = e.x, y = e.y, button = button, serial = u32(e.serial), time_ms = e.time_ms, mods = ui_mods_for(e.mods)})
				} else {
					_ = queue_push_input(h, ui.Pointer_Up{x = e.x, y = e.y, button = button, serial = u32(e.serial), time_ms = e.time_ms, mods = ui_mods_for(e.mods)})
				}
			}
		case plat.Pointer_Wheel:
			_ = queue_push_input(h, ui.Pointer_Wheel{x = e.x, y = e.y, dx = e.dx, dy = e.dy, mods = ui_mods_for(e.mods)})
		case plat.Key:
			if code, known := ui_key_code_for(e.code, e.mods); known {
				_ = queue_push_input(h, ui.Key{
					code = code, down = e.pressed,
					shift = .Shift in e.mods, ctrl = .Ctrl in e.mods, alt = .Alt in e.mods, meta = .Meta in e.mods, mods = ui_mods_for(e.mods),
				})
			}
		case plat.Text_Input:
			if len(e.text) > 0 {
				_ = queue_push_text(h, e.text)
			}
		case plat.Focus_Changed:
			_ = queue_push_input(h, ui.Window_Focus{gained = e.gained})
		case plat.Close_Request:
			_ = queue_push(h, Event{kind = .Quit})
		case plat.Ime_Preedit:
			_ = queue_push_ime_preedit(h, e.text, e.cursor_begin, e.cursor_end)
		case plat.Ime_Commit:
			_ = queue_push_ime_commit(h, e.text)
		case plat.File_Drop, plat.Clipboard_Data, plat.Wake, plat.External_Ready:
			// Not produced by the A2 backend (IME/clipboard/drop
			// are later tasks; Wake and External_Ready only matter
			// to direct platform users) — nothing to forward.
		}
	}
	return true
}

// open connects through onaz:platform, creates the toplevel and
// waits (bounded, about a second) for the first Configure, as
// the old host did. Uses context.allocator (freed by close).
@(require_results)
open :: proc(h: ^Host, title: string, width, height: i32, options: Window_Options = {titlebar = .Custom, resizable = true}) -> bool {
	if h == nil || h.opened {
		return false
	}
	h^ = {}
	h.allocator = context.allocator
	h.custom_cached = true
	h.resizable = options.resizable
	cw, ch := clamp_configure_size(width, height, DEFAULT_WIDTH, DEFAULT_HEIGHT, MIN_WIDTH, MIN_HEIGHT)
	p, perr := plat.platform_init(h.allocator)
	if perr != nil || p == nil {
		h^ = {}
		return false
	}
	h.platform = p
	h.opened = true
	opts: plat.Window_Options
	opts.titlebar = .Custom if options.titlebar == .Custom else .Native
	opts.resizable = options.resizable
	if options.resizable {
		opts.min_w = MIN_WIDTH
		opts.min_h = MIN_HEIGHT
	} else {
		opts.min_w = cw
		opts.min_h = ch
		opts.max_w = cw
		opts.max_h = ch
	}
	win, werr := plat.window_open(p, title, cw, ch, opts, h.allocator)
	if werr != nil || win == 0 {
		close(h)
		return false
	}
	h.window = win
	// Old default drag region until the inspector provides its
	// own after the first draw (canvas pixels = physical pixels).
	set_drag_region(h, {0, 0, 180, 40})
	for attempt in 0 ..< 20 {
		_ = attempt
		batch, berr := plat.wait_events(p, 50)
		if berr != nil {
			close(h)
			return false
		}
		if len(batch) == 0 {
			continue
		}
		if !process_batch(h, batch) {
			close(h)
			return false
		}
		if h.configured {
			break
		}
	}
	if !h.configured {
		close(h)
		return false
	}
	sync_cached_from_info(h)
	if h.pixels == nil {
		info, ierr := plat.window_info(p, win)
		if ierr != nil || !ensure_pixels(h, info.physical_w, info.physical_h) {
			close(h)
			return false
		}
	}
	return true
}

// close releases the pixel buffer and the platform window. A
// zero or unopened host is a no-op.
close :: proc(h: ^Host) {
	if h == nil || !h.opened {
		return
	}
	if h.pixels != nil {
		delete(h.pixels, h.allocator)
	}
	if h.platform != nil {
		if h.window != 0 {
			plat.window_close(h.platform, h.window)
		}
		plat.platform_destroy(h.platform)
	}
	h^ = {}
}

// wake_delay_ms converts an absolute monotonic deadline
// (ui animation next-frame time) into a next_timeout delay:
// 0 when the deadline is due, clamped to max(i32).
wake_delay_ms :: proc(at_ms: u64, now_ms: u64) -> i32 {
	if at_ms <= now_ms {
		return 0
	}
	d := at_ms - now_ms
	if d > u64(max(i32)) {
		return max(i32)
	}
	return i32(d)
}

// request_frame_at asks the platform for a frame now when
// the ui deadline is due (or within one frame), else leaves
// the wake to next_timeout(wake_delay_ms(at, now)) so an
// idle host still blocks with no polling: the deadline only
// ever arms from an active animation. Returns true when a
// platform frame was requested.
@(require_results)
request_frame_at :: proc(h: ^Host, at_ms: u64, now_ms: u64) -> bool {
	if !host_valid(h) {
		return false
	}
	if wake_delay_ms(at_ms, now_ms) > 16 {
		return false
	}
	request_frame(h)
	return true
}

// request_frame asks the platform for one Frame delivery. Safe
// to call repeatedly; the platform paces it by frame callback.
request_frame :: proc(h: ^Host) {
	if host_valid(h) {
		_ = plat.window_request_frame(h.platform, h.window)
	}
}

// next blocks indefinitely; see next_timeout.
@(require_results)
next :: proc(h: ^Host) -> (Event, bool) {
	return next_timeout(h, -1)
}

// next_timeout blocks until input, a deliverable Frame, Quit, or
// timeout_ms elapses with nothing ready. A negative timeout_ms
// blocks indefinitely (idle, 0% CPU); a non-negative timeout_ms
// bounds each platform wait, and an expiry with no ready event
// returns a Timer event so the caller can tick one-shot
// deadlines (e.g. inspector.next_wake_ms) and re-arm. A false
// return is fatal; the caller closes the host.
@(require_results)
next_timeout :: proc(h: ^Host, timeout_ms: i32) -> (Event, bool) {
	if h == nil || !h.opened || h.platform == nil || h.window == 0 {
		return {}, false
	}
	for {
		if ev, ok := queue_pop(h); ok {
			return ev, true
		}
		batch, werr := plat.wait_events(h.platform, timeout_ms)
		if werr != nil {
			return {}, false
		}
		if len(batch) == 0 {
			if timeout_ms >= 0 {
				return Event{kind = .Timer}, true
			}
			continue
		}
		if !process_batch(h, batch) {
			return {}, false
		}
	}
}

// begin returns a canvas over the host pixel buffer at the
// latest configured physical size, for one full render.
@(require_results)
begin :: proc(h: ^Host) -> (canvas.Canvas, bool) {
	if !host_valid(h) || h.drawing || !h.configured || h.pixels == nil || h.phys_w <= 0 || h.phys_h <= 0 {
		return {}, false
	}
	h.drawing = true
	return canvas.canvas_make(h.pixels, h.phys_w, h.phys_h, h.phys_w), true
}

// present copies the buffer drawn by begin into the platform
// and commits it (full-surface damage).
@(require_results)
present :: proc(h: ^Host) -> bool {
	return present_damage(h, nil)
}

// present_damage is present with caller damage: only the given
// rects (physical pixels, the regions repainted since the last
// present) are copied into the platform pool buffer and
// damaged. Nil/empty damage (or more rects than the conversion
// cap) falls back to a full-surface present, which is always
// correct. The rects must cover every pixel changed in the
// buffer since the last present (the inspector supplies its
// painted ui damage; see inspector.painted_damage).
@(require_results)
present_damage :: proc(h: ^Host, damage: []canvas.Rect) -> bool {
	if !host_valid(h) || !h.drawing || h.pixels == nil {
		return false
	}
	h.drawing = false
	pw, ph := h.phys_w, h.phys_h
	buf := plat.Pixel_Buffer{pixels = h.pixels, width = pw, height = ph, stride = pw}
	rects: [64]plat.Rect
	dmg: []plat.Rect
	if len(damage) > 0 && len(damage) <= len(rects) {
		for r, i in damage {
			rects[i] = plat.Rect{x = r.x, y = r.y, w = r.w, h = r.h}
		}
		dmg = rects[:len(damage)]
	}
	err := plat.window_present(h.platform, h.window, buf, dmg)
	if h.phys_pending {
		_ = ensure_pixels(h, h.pend_phys_w, h.pend_phys_h)
	}
	return err == nil
}

// set_cursor records the hover kind and applies it now when the
// pointer is inside (the platform owns native/drawn shapes and
// the edge/grabbing overrides). True on no-op, false only on a
// fatal platform error.
@(require_results)
set_cursor :: proc(h: ^Host, kind: ui.Cursor_Kind) -> bool {
	if h == nil {
		return false
	}
	if !h.opened {
		return true
	}
	if !host_valid(h) {
		return true
	}
	return plat.window_set_cursor(h.platform, h.window, plat_cursor_for_ui(kind)) == nil
}

// custom_titlebar reports the actual negotiated mode: true
// when no server decoration is active.
@(require_results)
custom_titlebar :: proc(h: ^Host) -> bool {
	if h == nil || !h.opened {
		return false
	}
	sync_cached_from_info(h)
	return h.custom_cached
}

// maximized reports the last compositor configure state.
@(require_results)
maximized :: proc(h: ^Host) -> bool {
	if h == nil || !h.opened {
		return false
	}
	sync_cached_from_info(h)
	return h.maximized_cached
}

// minimize asks the compositor to minimize. Fixed windows can
// minimize.
@(require_results)
minimize :: proc(h: ^Host) -> bool {
	if !host_valid(h) {
		return false
	}
	return plat.window_minimize(h.platform, h.window) == nil
}

// toggle_maximize flips maximized state; false when fixed-size
// or unsupported.
@(require_results)
toggle_maximize :: proc(h: ^Host) -> bool {
	if !host_valid(h) || !h.resizable {
		return false
	}
	return plat.window_toggle_maximize(h.platform, h.window) == nil
}

// set_drag_region sets the custom-titlebar drag rectangle in
// canvas pixels, from the inspector after a draw. Negative
// extents clamp to zero (no drag region).
set_drag_region :: proc(h: ^Host, rect: canvas.Rect) {
	if h == nil {
		return
	}
	r := rect
	if r.w < 0 {
		r.w = 0
	}
	if r.h < 0 {
		r.h = 0
	}
	h.drag_rect = r
	if host_valid(h) {
		_ = plat.window_set_drag_region(h.platform, h.window, plat.Rect{x = r.x, y = r.y, w = r.w, h = r.h})
	}
}

// sync_ime_area tells the platform where the IME candidate
// window belongs (U4): enabled follows text focus, rect is
// the physical-pixel caret rect from ui.ime_caret_rect.
// Unchanged values are not resent (the main loop calls this
// after every frame). Disabling turns text input off so the
// compositor/IME releases the surface.
sync_ime_area :: proc(h: ^Host, rect: canvas.Rect, enabled: bool) {
	if !host_valid(h) {
		return
	}
	if h.ime_synced && h.ime_enabled == enabled && (!enabled || h.ime_rect == rect) {
		return
	}
	h.ime_synced = true
	h.ime_enabled = enabled
	h.ime_rect = rect
	_ = plat.window_set_text_input(h.platform, h.window, enabled)
	if enabled && rect.w > 0 && rect.h > 0 {
		_ = plat.window_set_ime_area(h.platform, h.window, plat.Rect{x = rect.x, y = rect.y, w = rect.w, h = rect.h})
	}
}
