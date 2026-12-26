package platform

import "onaz:platform/linux/wayland"

// Draw-in-place present on the Linux backend (draw.odin): the app
// draws into the pool's shm buffer itself, so a window costs one
// full-size pixel buffer instead of two (a caller frame plus the
// copy in the pool).
//
// window_acquire_draw reserves the next free slot of the current
// pool through Frame_Buffers (Drawing) and hands out its mapped
// pixels; window_present_draw submits that same buffer, damages
// the app's damage union the slot's stale rects and commits it
// (attach -> damage -> frame callback -> commit), with no copy at
// all. window_cancel_draw returns the slot unpresented, marked
// fully stale because the app may have written any pixel.
//
// Buffer age reuses PF2's per-slot stale tracking
// (pools_linux.odin): a slot's stale rects are the damage of the
// frames presented since that slot was last drawn, and a present
// records its damage as stale on every other slot. That is what
// makes a partial redraw correct with two alternating buffers.
//
// The commit tail (send_attach, send_frame_and_commit) is shared
// with the copy path in pools_linux.odin.

// send_attach attaches one pool slot to the surface (the damage
// and frame callback follow).
@(private, require_results)
send_attach :: proc(b: ^Linux_Backend, w: ^Linux_Window, entry: ^Pool_Entry, slot: int) -> bool {
	m: wayland.Message
	wayland.message_begin(&m, w.surface, WL_SURFACE_REQUEST_ATTACH)
	wayland.put_object(&m, entry.buffers[slot])
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	return wayland.send(&b.conn, &m) == nil
}

// send_frame_and_commit asks for the next frame callback, commits
// the surface and flushes, so the present is paced correctly by
// the compositor and the app gets a Frame when it may draw again.
@(private, require_results)
send_frame_and_commit :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	id, ok := create_child(b, w.surface, WL_SURFACE_REQUEST_FRAME, 0, false)
	if !ok {
		return false
	}
	w.callback = id
	w.frame_pending = true
	w.callback_ready = false
	w.ever_presented = true
	_ = send_presentation_feedback(b, w)
	if !request_empty(b, w.surface, WL_SURFACE_REQUEST_COMMIT) {
		return false
	}
	return wayland.flush(&b.conn) == nil
}

// pool_slot_pixels is one slot's mapped pixels as a tight
// premultiplied ARGB frame. Bounds: create_pool_os capped the
// pixel count (<= 268435455) before mapping both slots and
// slot < FRAME_BUFFERS_PER_POOL, so base+count stays inside the
// mapping.
@(private, require_results)
pool_slot_pixels :: proc(entry: ^Pool_Entry, slot: int) -> []u32 {
	count := int(entry.pixel_width) * int(entry.pixel_height)
	base := slot * count
	return ([^]u32)(entry.pixels)[base:][:count]
}

// pool_stale_copy copies a slot's stale rects (clipped) into the
// caller's storage. full=true means the caller must redraw the
// whole surface: the slot is stale everywhere or the storage is
// too small (never truncate a required redraw).
@(private, require_results)
pool_stale_copy :: proc(entry: ^Pool_Entry, slot: int, out: []Rect) -> (n: int, full: bool) {
	if slot < 0 || slot >= FRAME_BUFFERS_PER_POOL {
		return 0, true
	}
	if entry.stale_full[slot] || len(out) < entry.stale_n[slot] {
		return 0, true
	}
	for i in 0..<entry.stale_n[slot] {
		if cr, ok := clip_damage_rect(entry.stale[slot][i], entry.pixel_width, entry.pixel_height); ok {
			out[n] = cr
			n += 1
		}
	}
	return n, false
}

// pool_present_bookkeep_direct records a draw-in-place present:
// the presented slot now matches what the compositor shows
// (clean), every other slot may differ from it by changed (or is
// fully stale when changed is empty, i.e. the whole surface
// changed). The caller buffer identity is cleared because a
// draw-in-place present has none, so a following copy present
// fills its slot in full.
@(private)
pool_present_bookkeep_direct :: proc(entry: ^Pool_Entry, slot: int, changed: []Rect) {
	for s in 0..<FRAME_BUFFERS_PER_POOL {
		if s == slot {
			entry.stale_n[s] = 0
			entry.stale_full[s] = false
			continue
		}
		if len(changed) == 0 {
			entry.stale_full[s] = true
			entry.stale_n[s] = 0
			continue
		}
		for r in changed {
			stale_add(entry.stale[s][:], &entry.stale_n[s], &entry.stale_full[s], r)
		}
	}
	entry.src_pixels = nil
}

// draw_entry resolves the pool being drawn from its id; nil means
// the pool is gone (retired and reclaimed) and the slot cannot be
// presented any more.
@(private, require_results)
draw_entry :: proc(w: ^Linux_Window) -> ^Pool_Entry {
	if w.draw_pool == 0 || w.draw_slot < 0 || w.draw_slot >= FRAME_BUFFERS_PER_POOL {
		return nil
	}
	idx := pool_entry_by_id(w, w.draw_pool)
	if idx < 0 {
		return nil
	}
	entry := &w.pools[idx]
	if entry.id == 0 || entry.pixels == nil {
		return nil
	}
	return entry
}

@(private)
draw_reset :: proc(w: ^Linux_Window) {
	w.draw_active = false
	w.draw_pool = 0
	w.draw_slot = 0
	w.draw_handle = {}
	w.draw_stale_n = 0
	w.draw_full = false
}

// draw_drop_slot returns the drawing slot to the pool as fully
// stale (the app may have written any pixel) and cancels its
// Frame_Buffers handle.
@(private)
draw_drop_slot :: proc(w: ^Linux_Window) {
	if entry := draw_entry(w); entry != nil {
		slot := w.draw_slot
		entry.stale_full[slot] = true
		entry.stale_n[slot] = 0
		entry.slot_free[slot] = true
	}
	// The handle was never submitted, so this only moves Drawing
	// back to Free (or drops it if the pool was retired).
	_ = cancel(&w.frames, w.draw_handle)
	draw_reset(w)
}

// draw_present_damage is the damage a draw-in-place present
// sends: full when the acquire asked for a full redraw (a slot
// holding no part of the last frame, so the app redrew every
// pixel) or when the window never presented, else the app's
// damage union the slot's stale rects.
@(private, require_results)
draw_present_damage :: proc(w: ^Linux_Window, entry: ^Pool_Entry, damage: []Rect, out: []Rect) -> (n: int, full: bool) {
	if w.draw_full || !w.ever_presented {
		return 0, true
	}
	return draw_damage_union(w, entry, damage, out)
}

// draw_damage_union builds the rects this present damages: the
// app's damage plus the slot's stale rects (already clipped at
// acquire). full=true means the whole surface changed (empty
// damage, overflow past the caller's capacity, or nothing left
// after clipping), matching window_present.
@(private, require_results)
draw_damage_union :: proc(w: ^Linux_Window, entry: ^Pool_Entry, damage: []Rect, out: []Rect) -> (n: int, full: bool) {
	if len(damage) == 0 {
		return 0, true
	}
	for r in damage {
		cr, ok := clip_damage_rect(r, entry.pixel_width, entry.pixel_height)
		if !ok {
			continue
		}
		if n >= len(out) {
			return 0, true
		}
		out[n] = cr
		n += 1
	}
	for i in 0..<w.draw_stale_n {
		cr, ok := clip_damage_rect(w.draw_stale[i], entry.pixel_width, entry.pixel_height)
		if !ok {
			continue
		}
		if n >= len(out) {
			return 0, true
		}
		out[n] = cr
		n += 1
	}
	if n == 0 {
		return 0, true
	}
	return n, false
}

// window_acquire_draw reserves the window's next presentable
// buffer and hands out its pixels (see draw.odin for the contract).
// It blocks only while every pool slot is held by the compositor,
// pumping releases into the next event batch, like window_present.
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
	if !w.configured || w.closed || w.size_pending || w.ack_pending || w.scale_pending {
		return {}, Platform_Error.Not_Configured
	}
	if w.draw_active {
		return {}, Platform_Error.Bad_Input
	}
	if current_entry(w) == nil {
		return {}, Platform_Error.Not_Configured
	}
	if !wait_buffer_free(b, w) {
		return {}, Platform_Error.Os_Failed
	}
	entry := current_entry(w)
	if entry == nil {
		return {}, Platform_Error.Not_Configured
	}
	hh, ferr := acquire(&w.frames)
	if ferr != .None || hh.pool != entry.id || hh.slot >= FRAME_BUFFERS_PER_POOL {
		if ferr == .None {
			_ = cancel(&w.frames, hh)
		}
		return {}, Platform_Error.Os_Failed
	}
	slot := int(hh.slot)
	n, full := pool_stale_copy(entry, slot, opts.stale)
	// Reserve the slot now: a second acquire must not hand out the
	// same memory, and no frame is deliverable for it mid-draw.
	entry.slot_free[slot] = false
	w.draw_active = true
	w.draw_pool = entry.id
	w.draw_slot = slot
	w.draw_handle = hh
	w.draw_stale_n = n
	w.draw_full = full
	prev_pixels: []u32
	prev_stride: i32
	if !full && entry.last_presented_slot >= 0 && int(entry.last_presented_slot) < FRAME_BUFFERS_PER_POOL {
		prev_pixels = pool_slot_pixels(entry, int(entry.last_presented_slot))
		prev_stride = entry.pixel_width
	}
	return Draw_Buffer{
		pixels = pool_slot_pixels(entry, slot),
		width = entry.pixel_width,
		height = entry.pixel_height,
		stride = entry.pixel_width,
		scale_permille = scale_permille_for(w.scale),
		stale = w.draw_stale[:n],
		prev_pixels = prev_pixels,
		prev_stride = prev_stride,
		full_redraw = full,
	}, nil
}

// window_present_draw presents the buffer from
// window_acquire_draw with the rects the app redrew, union the
// slot's stale rects, and commits it. No copy happens: the frame
// the app drew is the frame the compositor gets.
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
	entry := draw_entry(w)
	cur := current_entry(w)
	if entry == nil || cur == nil || cur.id != entry.id || w.closed {
		// The pool was retired underneath the draw (resize or
		// close): the slot is at the old size and must not be
		// presented.
		draw_drop_slot(w)
		return Platform_Error.Not_Configured
	}
	slot := w.draw_slot
	rects: [POOL_COPY_RECTS_MAX]Rect
	n, full := draw_present_damage(w, entry, damage, rects[:])
	if !preflight_present(b, w) {
		draw_drop_slot(w)
		return Platform_Error.Os_Failed
	}
	if submit(&w.frames, w.draw_handle) != .None {
		// Nothing reached the wire; give the slot back fully stale
		// so the next acquire redraws it (a retire can only happen
		// if a resize raced this draw).
		draw_drop_slot(w)
		return Platform_Error.Os_Failed
	}
	pool_present_bookkeep_direct(entry, slot, rects[:n] if !full else nil)
	entry.last_presented_slot = i32(slot)
	entry.submitted[slot] = w.draw_handle
	entry.slot_free[slot] = false
	draw_reset(w)
	if !send_attach(b, w, entry, slot) {
		return Platform_Error.Os_Failed
	}
	if full {
		if !send_present_damage(b, w, entry, nil) {
			return Platform_Error.Os_Failed
		}
	} else if !send_present_damage(b, w, entry, rects[:n]) {
		return Platform_Error.Os_Failed
	}
	if !send_frame_and_commit(b, w) {
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_cancel_draw returns the acquired buffer unpresented. The
// slot is marked fully stale, so the next acquire of it asks for a
// full redraw: the app may have written any pixel.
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
	draw_drop_slot(w)
	return nil
}