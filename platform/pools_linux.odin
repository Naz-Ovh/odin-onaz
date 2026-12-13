package platform

import "core:sys/linux"
import "onaz:platform/linux/wayland"

// Shm pool ownership for one surface, built on this package's
// Frame_Buffers tracker. A retired pool is destroyed only after every
// slot is Free (pool_reclaimable), so a buffer the compositor may still
// hold is never reused or unmapped early; destroying every pool is
// reserved for teardown. present_pixels is the contract copy-in present
// on the same acquire -> submit -> attach -> commit path as the old host.

FRAME_POOLS_MAX :: 3
FRAME_BUFFERS_PER_POOL :: 2
FRAME_SLOTS :: FRAME_POOLS_MAX * FRAME_BUFFERS_PER_POOL

// POOL_STALE_MAX bounds tracked stale rects per pool slot (the
// regions where a slot may differ from the last presented
// caller buffer). Overflow marks the slot fully stale, which
// forces a full copy on its next present.
POOL_STALE_MAX :: 16

// POOL_COPY_RECTS_MAX bounds the effective copy/damage rect
// list built per present (caller damage plus stale rects).
POOL_COPY_RECTS_MAX :: POOL_STALE_MAX + 64

Pool_Entry :: struct {
	id:           Pool_Id,
	pool:         u32,
	buffers:      [FRAME_BUFFERS_PER_POOL]u32,
	submitted:    [FRAME_BUFFERS_PER_POOL]Buffer_Handle,
	slot_free:    [FRAME_BUFFERS_PER_POOL]bool,
	pixels:       rawptr,
	pixel_bytes:  uint,
	pixel_width:  i32,
	pixel_height: i32,
	memfd:        linux.Fd,
	memfd_open:   bool,
	// Present bookkeeping (PF2): identity of the caller buffer
	// the slots were last filled from, plus per-slot stale
	// rects (slot contents may differ from the last presented
	// caller buffer there). A slot with stale_full set is
	// always re-copied in full before use.
	src_pixels:  rawptr,
	src_w:       i32,
	src_h:       i32,
	src_stride:  i32,
	stale:       [FRAME_BUFFERS_PER_POOL][POOL_STALE_MAX]Rect,
	stale_n:     [FRAME_BUFFERS_PER_POOL]int,
	stale_full:  [FRAME_BUFFERS_PER_POOL]bool,
}

@(private, require_results)
pool_entry_by_id :: proc(w: ^Linux_Window, id: Pool_Id) -> int {
	if id == 0 {
		return -1
	}
	for &entry, i in w.pools {
		if entry.id == id {
			return i
		}
	}
	return -1
}

@(private, require_results)
free_pool_entry :: proc(w: ^Linux_Window) -> int {
	for &entry, i in w.pools {
		if entry.id == 0 {
			return i
		}
	}
	return -1
}

@(private, require_results)
buffer_entry_for_object :: proc(w: ^Linux_Window, object: u32) -> (idx: int, slot: int, found: bool) {
	if object == 0 {
		return -1, -1, false
	}
	for &entry, i in w.pools {
		for wid, s in entry.buffers {
			if wid == object {
				return i, s, true
			}
		}
	}
	return -1, -1, false
}

@(private)
current_entry :: proc(w: ^Linux_Window) -> ^Pool_Entry {
	if w.current_idx < 0 || w.current_idx >= FRAME_POOLS_MAX {
		return nil
	}
	entry := &w.pools[w.current_idx]
	if entry.id == 0 || entry.pixels == nil {
		return nil
	}
	return entry
}

// buffer_free mirrors the tracker for the present gate: a slot of
// the current pool with no submitted (Held) buffer.
@(private, require_results)
buffer_free :: proc(w: ^Linux_Window) -> bool {
	entry := current_entry(w)
	if entry == nil {
		return false
	}
	for &free in entry.slot_free {
		if free {
			return true
		}
	}
	return false
}

@(private)
destroy_pool_os :: proc(b: ^Linux_Backend, entry: ^Pool_Entry) {
	for wid in entry.buffers {
		if wid != 0 {
			_ = request_empty(b, wid, WL_BUFFER_REQUEST_DESTROY)
		}
	}
	if entry.pool != 0 {
		_ = request_empty(b, entry.pool, WL_SHM_POOL_REQUEST_DESTROY)
	}
	if entry.pixels != nil {
		_ = linux.munmap(entry.pixels, entry.pixel_bytes)
	}
	if entry.memfd_open {
		_ = linux.close(entry.memfd)
	}
	entry^ = {}
}

// destroy_all_pools is the teardown path: the window surface or
// the connection is going away, so no release will be presented
// again.
@(private)
destroy_all_pools :: proc(b: ^Linux_Backend, w: ^Linux_Window) {
	for &entry in w.pools {
		destroy_pool_os(b, &entry)
	}
	w.frames = {}
	w.current_idx = -1
}

@(private, require_results)
reclaim_pool_if_drained :: proc(b: ^Linux_Backend, w: ^Linux_Window, idx: int) -> bool {
	entry := &w.pools[idx]
	if entry.id == 0 || !pool_reclaimable(&w.frames, entry.id) {
		return false
	}
	pid := entry.id
	destroy_pool_os(b, entry)
	_ = pool_reclaim(&w.frames, pid)
	if w.current_idx == idx {
		w.current_idx = -1
	}
	return true
}

@(private)
reclaim_drained_pools :: proc(b: ^Linux_Backend, w: ^Linux_Window) {
	for i in 0 ..< FRAME_POOLS_MAX {
		_ = reclaim_pool_if_drained(b, w, i)
	}
}

// create_pool_os builds one two-buffer shm pool at the pending
// size and scale. On error the partial entry is destroyed.
@(private, require_results)
create_pool_os :: proc(b: ^Linux_Backend, entry: ^Pool_Entry, logical_w, logical_h: i32, scale120: u32) -> bool {
	width, height := physical_size_for(logical_w, logical_h, scale120)
	if width <= 0 || height <= 0 || i64(width) * i64(height) > 268435455 {
		return false
	}
	size := i64(width) * i64(height) * 4
	fd, fe := linux.memfd_create("onaz-platform", {.CLOEXEC})
	if fe != nil {
		return false
	}
	entry.memfd = fd
	entry.memfd_open = true
	pool_ok := false
	defer if !pool_ok {
		destroy_pool_os(b, entry)
	}
	if e := linux.ftruncate(fd, size * 2); e != nil {
		return false
	}
	p, me := linux.mmap(0, uint(size * 2), {.READ, .WRITE}, {.SHARED}, fd, 0)
	if me != nil {
		return false
	}
	entry.pixels = p
	entry.pixel_bytes = uint(size * 2)
	entry.pixel_width = width
	entry.pixel_height = height
	entry.slot_free = {true, true}
	entry.src_pixels = nil
	entry.stale_full = {true, true}
	entry.stale_n = {}
	pool_id, ie := wayland.new_id(&b.conn)
	if ie != nil {
		return false
	}
	entry.pool = pool_id
	dup, de := linux.dup(fd)
	if de != nil {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, b.shm, WL_SHM_REQUEST_CREATE_POOL)
	wayland.put_new_id(&m, pool_id)
	if !wayland.put_fd(&m, i32(dup)) {
		_ = linux.close(dup)
		return false
	}
	wayland.put_int(&m, i32(size * 2))
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	for i in 0 ..< FRAME_BUFFERS_PER_POOL {
		buf_id, be := wayland.new_id(&b.conn)
		if be != nil {
			return false
		}
		entry.buffers[i] = buf_id
		wayland.message_begin(&m, entry.pool, WL_SHM_POOL_REQUEST_CREATE_BUFFER)
		wayland.put_new_id(&m, entry.buffers[i])
		wayland.put_int(&m, i32(size) * i32(i))
		wayland.put_int(&m, width)
		wayland.put_int(&m, height)
		wayland.put_int(&m, width * 4)
		wayland.put_uint(&m, SHM_FORMAT_ARGB8888)
		if wayland.send(&b.conn, &m) != nil {
			return false
		}
	}
	pool_ok = true
	return true
}

// rebuffer_now moves to a fresh pool at the pending size/scale.
// done=false means storage or entries are exhausted: the caller
// defers the configure ack and retries after a release drains a
// retired pool. fatal=true means the window must be torn down.
@(private, require_results)
rebuffer_now :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> (done: bool, fatal: bool) {
	if w.closed {
		return true, false
	}
	if w.current_idx >= 0 && w.current_idx < FRAME_POOLS_MAX {
		old := &w.pools[w.current_idx]
		if old.id != 0 {
			rerr := retire_pool(&w.frames, old.id)
			if rerr != .None && rerr != .Already_Retired {
				return false, true
			}
		}
	}
	reclaim_drained_pools(b, w)
	idx := free_pool_entry(w)
	if idx < 0 {
		return false, false
	}
	pid, perr := pool_begin(&w.frames)
	if perr == .Storage_Exhausted {
		return false, false
	}
	if perr != .None {
		return false, true
	}
	entry := &w.pools[idx]
	entry.id = pid
	if !create_pool_os(b, entry, w.pending_width, w.pending_height, w.pending_scale) {
		_ = retire_pool(&w.frames, pid)
		_ = pool_reclaim(&w.frames, pid)
		entry^ = {}
		reclaim_drained_pools(b, w)
		return false, true
	}
	w.current_idx = idx
	w.width = w.pending_width
	w.height = w.pending_height
	w.scale = w.pending_scale
	return true, false
}

// note_completed_size queues the Configure (logical size changed)
// or Scale_Changed (scale only) event for a finished rebuffer.
// The first completion always queues a Configure.
@(private)
note_completed_size :: proc(b: ^Linux_Backend, w: ^Linux_Window) {
	logical_changed := w.last_logical_w != w.width || w.last_logical_h != w.height
	scale_changed := w.last_scale != w.scale
	pw, ph := w.width, w.height
	if entry := current_entry(w); entry != nil {
		pw, ph = entry.pixel_width, entry.pixel_height
	}
	if logical_changed || w.last_scale == 0 {
		_ = queue_push(b, Event(Configure{
			window = w.handle, logical_w = w.width, logical_h = w.height,
			physical_w = pw, physical_h = ph,
			scale_permille = scale_permille_for(w.scale),
			state = window_state_bits(w),
		}))
	} else if scale_changed {
		_ = queue_push(b, Event(Scale_Changed{
			window = w.handle, logical_w = w.width, logical_h = w.height,
			physical_w = pw, physical_h = ph,
			scale_permille = scale_permille_for(w.scale),
		}))
	}
	w.last_logical_w = w.width
	w.last_logical_h = w.height
	w.last_scale = w.scale
}

@(private, require_results)
window_state_bits :: proc(w: ^Linux_Window) -> bit_set[Window_State] {
	result: bit_set[Window_State]
	if w.maximized {
		result += {.Maximized}
	}
	if w.minimized {
		result += {.Minimized}
	}
	if w.fullscreen {
		result += {.Fullscreen}
	}
	return result
}

// complete_pending finishes a deferred configure: rebuffer at
// the latest pending size/scale, then ack the latest serial. The
// pre-configure frame callback is stale and dropped, and a frame
// at the new size is wanted so the app redraws after a resize
// even without an input event.
@(private, require_results)
complete_pending :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> (done: bool, fatal: bool) {
	if w.closed {
		w.ack_pending = false
		w.size_pending = false
		w.scale_pending = false
		return true, false
	}
	if w.configured && !w.ack_pending && !w.scale_pending && !w.size_pending {
		return true, false
	}
	if !w.ack_pending && !w.scale_pending && !w.configured {
		return true, false
	}
	ok2, fat := rebuffer_now(b, w)
	if fat || !ok2 {
		return ok2, fat
	}
	if w.ack_pending {
		if !request_uint(b, w.role, XDG_SURFACE_REQUEST_ACK_CONFIGURE, w.ack_serial) {
			return false, true
		}
		w.ack_pending = false
	}
	first := !w.configured
	w.configured = true
	w.size_pending = false
	w.scale_pending = false
	w.callback = 0
	w.frame_pending = false
	w.callback_ready = true
	w.frame_wanted = true
	note_completed_size(b, w)
	_ = first
	return true, false
}

// handle_buffer_release records one compositor release using the
// handle retained at submit time, reclaims a drained pool, and
// retries deferred configure work. Ownership stays Held until
// this release or teardown; it is never cancelled after submit.
@(private, require_results)
handle_buffer_release :: proc(b: ^Linux_Backend, w: ^Linux_Window, idx: int, slot: int) -> bool {
	entry := &w.pools[idx]
	hh := entry.submitted[slot]
	if hh.token != 0 {
		_ = release(&w.frames, hh)
		entry.submitted[slot] = {}
		entry.slot_free[slot] = true
	}
	_ = reclaim_pool_if_drained(b, w, idx)
	if w.ack_pending || w.scale_pending {
		_, fatal := complete_pending(b, w)
		return !fatal
	}
	return true
}

@(private, require_results)
send_window_geometry :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	if w.role == 0 || w.width <= 0 || w.height <= 0 {
		return true
	}
	return request_quad(b, w.role, XDG_SURFACE_REQUEST_SET_WINDOW_GEOMETRY, 0, 0, w.width, w.height)
}

@(private, require_results)
preflight_present :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	if w.viewport != 0 {
		if !request_pair(b, w.viewport, WP_VIEWPORT_REQUEST_SET_DESTINATION, w.width, w.height) {
			return false
		}
	} else if b.surface_version >= 3 {
		scale := w.scale / 120
		if scale == 0 {
			scale = 1
		}
		if !request_uint(b, w.surface, WL_SURFACE_REQUEST_SET_BUFFER_SCALE, scale) {
			return false
		}
	}
	return send_window_geometry(b, w)
}

@(private, require_results)
clip_damage_rect :: proc(r: Rect, pw, ph: i32) -> (Rect, bool) {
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

// copy_into_pool copies the caller buffer into one pool slot,
// row by row honouring stride. Bounds: buf was validated by
// check_pixel_buffer (stride*height fits in checked i64) and its
// dims equal the pool dims; create_pool_os capped the pixel
// count and mapped both buffers, so base+count stays inside.
@(private)
copy_into_pool :: proc(entry: ^Pool_Entry, slot: int, buf: Pixel_Buffer) {
	count := int(entry.pixel_width) * int(entry.pixel_height)
	base := int(slot) * count
	all := ([^]u32)(entry.pixels)[:count * FRAME_BUFFERS_PER_POOL]
	dst := all[base:][:count]
	for row in 0 ..< int(entry.pixel_height) {
		src_row := int(row) * int(buf.stride)
		dst_row := row * int(entry.pixel_width)
		copy(dst[dst_row:], buf.pixels[src_row:][:int(entry.pixel_width)])
	}
}

// copy_rect_into_pool copies one clipped rect from the caller
// buffer into a pool slot (rows honour the caller stride).
// Bounds: buf was validated by check_pixel_buffer and its dims
// equal the pool dims; the rect is clipped to the pool here.
@(private)
copy_rect_into_pool :: proc(entry: ^Pool_Entry, slot: int, buf: Pixel_Buffer, r: Rect) {
	cr, ok := clip_damage_rect(r, entry.pixel_width, entry.pixel_height)
	if !ok {
		return
	}
	count := int(entry.pixel_width) * int(entry.pixel_height)
	base := int(slot) * count
	dst_all := ([^]u32)(entry.pixels)[:count * FRAME_BUFFERS_PER_POOL]
	for row in 0..<int(cr.h) {
		y := cr.y + i32(row)
		src_off := int(y) * int(buf.stride) + int(cr.x)
		dst_off := base + int(y) * int(entry.pixel_width) + int(cr.x)
		copy(dst_all[dst_off:][:int(cr.w)], buf.pixels[src_off:][:int(cr.w)])
	}
}

@(private, require_results)
pool_rect_contains :: proc(a, b: Rect) -> bool {
	return i64(b.x) >= i64(a.x) && i64(b.y) >= i64(a.y) &&
		i64(b.x) + i64(b.w) <= i64(a.x) + i64(a.w) &&
		i64(b.y) + i64(b.h) <= i64(a.y) + i64(a.h)
}

@(private, require_results)
pool_rect_overlaps :: proc(a, b: Rect) -> bool {
	x0 := max(i64(a.x), i64(b.x))
	y0 := max(i64(a.y), i64(b.y))
	x1 := min(i64(a.x) + i64(a.w), i64(b.x) + i64(b.w))
	y1 := min(i64(a.y) + i64(a.h), i64(b.y) + i64(b.h))
	return x1 > x0 && y1 > y0
}

@(private, require_results)
pool_rect_bbox :: proc(a, b: Rect) -> Rect {
	x0 := min(i64(a.x), i64(b.x))
	y0 := min(i64(a.y), i64(b.y))
	x1 := max(i64(a.x) + i64(a.w), i64(b.x) + i64(b.w))
	y1 := max(i64(a.y) + i64(a.h), i64(b.y) + i64(b.h))
	return {i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
}

// stale_add merges r into one slot stale list; overflow sets full.
@(private)
stale_add :: proc(list: []Rect, n: ^int, full: ^bool, r: Rect) {
	if full^ || r.w <= 0 || r.h <= 0 {
		return
	}
	for i in 0..<n^ {
		if pool_rect_contains(list[i], r) {
			return
		}
	}
	cur := r
	merged := true
	for merged {
		merged = false
		for i in 0..<n^ {
			if pool_rect_overlaps(list[i], cur) {
				cur = pool_rect_bbox(list[i], cur)
				n^ -= 1
				list[i] = list[n^]
				merged = true
				break
			}
		}
	}
	if n^ < len(list) {
		list[n^] = cur
		n^ += 1
	} else {
		full^ = true
	}
}

// pool_src_matches reports whether buf is the caller buffer
// (identity and shape) the pool slots were last filled from.
@(private, require_results)
pool_src_matches :: proc(entry: ^Pool_Entry, buf: Pixel_Buffer) -> bool {
	if entry.src_pixels == nil || len(buf.pixels) == 0 {
		return false
	}
	return entry.src_pixels == rawptr(&buf.pixels[0]) &&
		entry.src_w == buf.width && entry.src_h == buf.height &&
		entry.src_stride == buf.stride
}

// pool_present_bookkeep records a successful present of buf
// into slot whose caller-side changes since the previous
// successful present were the clipped changed rects (empty
// slice means the whole surface changed). The presented slot
// now matches buf everywhere; every other slot gains the
// changed rects as stale (or goes fully stale when the source
// buffer identity changed or the whole surface changed).
@(private)
pool_present_bookkeep :: proc(entry: ^Pool_Entry, slot: int, buf: Pixel_Buffer, changed: []Rect) {
	src_changed := !pool_src_matches(entry, buf)
	if src_changed {
		for s in 0..<FRAME_BUFFERS_PER_POOL {
			if s != slot {
				entry.stale_full[s] = true
			}
			entry.stale_n[s] = 0
		}
	}
	if len(changed) == 0 {
		for s in 0..<FRAME_BUFFERS_PER_POOL {
			if s != slot {
				entry.stale_full[s] = true
				entry.stale_n[s] = 0
			}
		}
	} else {
		for s in 0..<FRAME_BUFFERS_PER_POOL {
			if s == slot {
				continue
			}
			for r in changed {
				stale_add(entry.stale[s][:], &entry.stale_n[s], &entry.stale_full[s], r)
			}
		}
	}
	entry.stale_n[slot] = 0
	entry.stale_full[slot] = false
	entry.src_pixels = rawptr(&buf.pixels[0])
	entry.src_w = buf.width
	entry.src_h = buf.height
	entry.src_stride = buf.stride
}

// pool_effective_rects builds the rects a present into slot
// must copy (and damage): the caller damage union the slots
// stale rects. full=true means copy/damage the whole surface
// (empty caller damage, a fully stale slot, a new source
// buffer, or overflow past out capacity).
@(private, require_results)
pool_effective_rects :: proc(entry: ^Pool_Entry, slot: int, buf: Pixel_Buffer, damage: []Rect, out: []Rect) -> (n: int, full: bool) {
	if len(damage) == 0 || entry.stale_full[slot] || !pool_src_matches(entry, buf) {
		return 0, true
	}
	if len(damage) + entry.stale_n[slot] > len(out) {
		return 0, true
	}
	pw, ph := entry.pixel_width, entry.pixel_height
	for r in damage {
		if cr, ok := clip_damage_rect(r, pw, ph); ok {
			out[n] = cr
			n += 1
		}
	}
	for i in 0..<entry.stale_n[slot] {
		if cr, ok := clip_damage_rect(entry.stale[slot][i], pw, ph); ok {
			out[n] = cr
			n += 1
		}
	}
	if n == 0 {
		return 0, true
	}
	return n, false
}

// send_damage_buffer sends one damage_buffer request (whole
// surface when rect is the full pool size, else the clipped
// rect already computed by the caller).
@(private, require_results)
send_damage_buffer :: proc(b: ^Linux_Backend, w: ^Linux_Window, r: Rect) -> bool {
	m: wayland.Message
	wayland.message_begin(&m, w.surface, WL_SURFACE_REQUEST_DAMAGE_BUFFER)
	wayland.put_int(&m, r.x)
	wayland.put_int(&m, r.y)
	wayland.put_int(&m, r.w)
	wayland.put_int(&m, r.h)
	return wayland.send(&b.conn, &m) == nil
}

// send_present_damage damages the whole surface for nil/empty
// damage, else each clipped rect (falling back to whole-surface
// when every rect clips away).
@(private, require_results)
send_present_damage :: proc(b: ^Linux_Backend, w: ^Linux_Window, entry: ^Pool_Entry, damage: []Rect) -> bool {
	full := Rect{0, 0, entry.pixel_width, entry.pixel_height}
	if len(damage) == 0 {
		return send_damage_buffer(b, w, full)
	}
	sent := false
	for r in damage {
		cr, ok := clip_damage_rect(r, entry.pixel_width, entry.pixel_height)
		if !ok {
			continue
		}
		if !send_damage_buffer(b, w, cr) {
			return false
		}
		sent = true
	}
	if !sent {
		return send_damage_buffer(b, w, full)
	}
	return true
}

// present_pixels is the contract present: validate against the
// configured physical size, acquire a pool buffer (pumping
// releases while none is free), copy the caller buffer in, mark
// Held BEFORE attach/commit may hit the wire, then attach,
// damage, frame callback and commit.
@(private, require_results)
present_pixels :: proc(b: ^Linux_Backend, idx: int, buf: Pixel_Buffer, damage: []Rect) -> Error {
	w := &b.windows[idx]
	if !w.configured || w.closed || w.size_pending || w.ack_pending || w.scale_pending {
		return Platform_Error.Not_Configured
	}
	entry := current_entry(w)
	if entry == nil {
		return Platform_Error.Not_Configured
	}
	if buf.width != entry.pixel_width || buf.height != entry.pixel_height {
		return Platform_Error.Bad_Buffer
	}
	if !wait_buffer_free(b, w) {
		return Platform_Error.Os_Failed
	}
	entry = current_entry(w)
	if entry == nil || buf.width != entry.pixel_width || buf.height != entry.pixel_height {
		return Platform_Error.Bad_Buffer
	}
	hh, ferr := acquire(&w.frames)
	if ferr != .None || hh.pool != entry.id || hh.slot >= FRAME_BUFFERS_PER_POOL {
		if ferr == .None {
			_ = cancel(&w.frames, hh)
		}
		return Platform_Error.Os_Failed
	}
	slot := int(hh.slot)
	// Copy only what this slot is missing: the caller damage
	// union the slots stale rects (see pool_present_bookkeep).
	// A fully stale slot, a new source buffer or empty damage
	// copies the whole surface. The clipped caller damage is
	// also the change set recorded for the other slot on
	// success; oversized damage falls back to a full copy.
	copy_rects: [POOL_COPY_RECTS_MAX]Rect
	changed: [POOL_COPY_RECTS_MAX]Rect
	changed_n := 0
	for r in damage {
		if cr, ok := clip_damage_rect(r, entry.pixel_width, entry.pixel_height); ok {
			if changed_n < len(changed) {
				changed[changed_n] = cr
				changed_n += 1
			}
		}
	}
	eff_n, eff_full := pool_effective_rects(entry, slot, buf, damage, copy_rects[:])
	if eff_full {
		copy_into_pool(entry, slot, buf)
	} else {
		for i in 0..<eff_n {
			copy_rect_into_pool(entry, slot, buf, copy_rects[i])
		}
	}
	if !preflight_present(b, w) {
		_ = cancel(&w.frames, hh)
		entry.slot_free[slot] = true
		entry.stale_full[slot] = true
		reclaim_drained_pools(b, w)
		return Platform_Error.Os_Failed
	}
	serr := submit(&w.frames, hh)
	if serr != .None {
		entry.stale_full[slot] = true
		if serr == .Pool_Retired {
			_ = cancel(&w.frames, hh)
			entry.slot_free[slot] = true
			reclaim_drained_pools(b, w)
		}
		return Platform_Error.Os_Failed
	}
	pool_present_bookkeep(entry, slot, buf, changed[:changed_n] if !eff_full else nil)
	entry.submitted[slot] = hh
	entry.slot_free[slot] = false
	m: wayland.Message
	wayland.message_begin(&m, w.surface, WL_SURFACE_REQUEST_ATTACH)
	wayland.put_object(&m, entry.buffers[slot])
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	if wayland.send(&b.conn, &m) != nil {
		return Platform_Error.Os_Failed
	}
	// Damage exactly what was copied into this slot, so the
	// compositor re-reads every pixel that changed in it.
	if eff_full {
		if !send_present_damage(b, w, entry, nil) {
			return Platform_Error.Os_Failed
		}
	} else if !send_present_damage(b, w, entry, copy_rects[:eff_n]) {
		return Platform_Error.Os_Failed
	}
	id, ok := create_child(b, w.surface, WL_SURFACE_REQUEST_FRAME, 0, false)
	if !ok {
		return Platform_Error.Os_Failed
	}
	w.callback = id
	w.frame_pending = true
	w.callback_ready = false
	w.ever_presented = true
	if !request_empty(b, w.surface, WL_SURFACE_REQUEST_COMMIT) {
		return Platform_Error.Os_Failed
	}
	if wayland.flush(&b.conn) != nil {
		return Platform_Error.Os_Failed
	}
	return nil
}
