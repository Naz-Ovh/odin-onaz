package host

import "core:sys/linux"
import plat "onaz:platform"
import "onaz:platform/linux/wayland"

// Shm pool ownership for the single surface, built on
// onaz:platform. A retired pool is destroyed only after every
// slot is Free (pool_reclaimable), so a buffer the compositor may
// still hold is never reused or unmapped early. Destroying every
// pool is reserved for teardown, when no release can arrive.

FRAME_POOLS_MAX :: 3
FRAME_BUFFERS_PER_POOL :: 2
FRAME_SLOTS :: FRAME_POOLS_MAX * FRAME_BUFFERS_PER_POOL

Pool_Entry :: struct {
	id:           plat.Pool_Id,
	pool:         u32,
	buffers:      [FRAME_BUFFERS_PER_POOL]u32,
	submitted:    [FRAME_BUFFERS_PER_POOL]plat.Buffer_Handle,
	slot_free:    [FRAME_BUFFERS_PER_POOL]bool,
	pixels:       rawptr,
	pixel_bytes:  uint,
	pixel_width:  i32,
	pixel_height: i32,
	memfd:        linux.Fd,
	memfd_open:   bool,
}

@(private, require_results)
pool_entry_by_id :: proc(h: ^Host, id: plat.Pool_Id) -> int {
	if id == 0 {
		return -1
	}
	for &entry, i in h.pools {
		if entry.id == id {
			return i
		}
	}
	return -1
}

@(private, require_results)
free_pool_entry :: proc(h: ^Host) -> int {
	for &entry, i in h.pools {
		if entry.id == 0 {
			return i
		}
	}
	return -1
}

@(private, require_results)
buffer_entry_for_object :: proc(h: ^Host, object: u32) -> (idx: int, slot: int, found: bool) {
	if object == 0 {
		return -1, -1, false
	}
	for &entry, i in h.pools {
		for wid, s in entry.buffers {
			if wid == object {
				return i, s, true
			}
		}
	}
	return -1, -1, false
}

@(private)
current_entry :: proc(h: ^Host) -> ^Pool_Entry {
	if h.current_idx < 0 || h.current_idx >= FRAME_POOLS_MAX {
		return nil
	}
	entry := &h.pools[h.current_idx]
	if entry.id == 0 || entry.pixels == nil {
		return nil
	}
	return entry
}

// buffer_free mirrors the tracker for the paint gate: a slot with
// no submitted (Held) buffer and no Drawing buffer. submit and
// release keep it in step with onaz:platform.
@(private, require_results)
buffer_free :: proc(h: ^Host) -> bool {
	entry := current_entry(h)
	if entry == nil || h.drawing_handle.token != 0 {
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
destroy_pool_os :: proc(h: ^Host, entry: ^Pool_Entry) {
	for wid in entry.buffers {
		if wid != 0 {
			_ = request_empty(h, wid, WL_BUFFER_REQUEST_DESTROY)
		}
	}
	if entry.pool != 0 {
		_ = request_empty(h, entry.pool, WL_SHM_POOL_REQUEST_DESTROY)
	}
	if entry.pixels != nil {
		_ = linux.munmap(entry.pixels, entry.pixel_bytes)
	}
	if entry.memfd_open {
		_ = linux.close(entry.memfd)
	}
	entry^ = {}
}

// destroy_all_pools is the teardown path: surface or connection
// is going away, so no release will be presented again.
@(private)
destroy_all_pools :: proc(h: ^Host) {
	for &entry in h.pools {
		destroy_pool_os(h, &entry)
	}
	h.frames = {}
	h.current_idx = -1
	h.drawing_handle = {}
}

@(private, require_results)
reclaim_pool_if_drained :: proc(h: ^Host, idx: int) -> bool {
	entry := &h.pools[idx]
	if entry.id == 0 || !plat.pool_reclaimable(&h.frames, entry.id) {
		return false
	}
	pid := entry.id
	destroy_pool_os(h, entry)
	_ = plat.pool_reclaim(&h.frames, pid)
	if h.current_idx == idx {
		h.current_idx = -1
	}
	return true
}

@(private)
reclaim_drained_pools :: proc(h: ^Host) {
	for i in 0 ..< FRAME_POOLS_MAX {
		_ = reclaim_pool_if_drained(h, i)
	}
}

// create_pool_os builds one two-buffer shm pool at the pending
// size and scale. On error the partial entry is destroyed.
@(private, require_results)
create_pool_os :: proc(h: ^Host, entry: ^Pool_Entry, logical_w, logical_h: i32, scale120: u32) -> bool {
	if logical_w <= 0 || logical_h <= 0 || scale120 == 0 || scale120 > 120 * 16 {
		return false
	}
	wide_width := (i64(logical_w) * i64(scale120) + 60) / 120
	wide_height := (i64(logical_h) * i64(scale120) + 60) / 120
	if wide_width <= 0 || wide_height <= 0 || wide_width > 268435455 ||
	   wide_height > 268435455 || wide_width * wide_height > 268435455 {
		return false
	}
	width := i32(wide_width)
	height := i32(wide_height)
	size := wide_width * wide_height * 4
	fd, fe := linux.memfd_create("onaz-playground-host", {.CLOEXEC})
	if fe != nil {
		return false
	}
	entry.memfd = fd
	entry.memfd_open = true
	pool_ok := false
	defer if !pool_ok {
		destroy_pool_os(h, entry)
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
	pool_id, ie := wayland.new_id(&h.conn)
	if ie != nil {
		return false
	}
	entry.pool = pool_id
	dup, de := linux.dup(fd)
	if de != nil {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, h.shm, WL_SHM_REQUEST_CREATE_POOL)
	wayland.put_new_id(&m, entry.pool)
	if !wayland.put_fd(&m, i32(dup)) {
		_ = linux.close(dup)
		return false
	}
	wayland.put_int(&m, i32(size * 2))
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	for i in 0 ..< FRAME_BUFFERS_PER_POOL {
		buf_id, be := wayland.new_id(&h.conn)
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
		if wayland.send(&h.conn, &m) != nil {
			return false
		}
	}
	pool_ok = true
	return true
}

// rebuffer_now moves to a fresh pool at the pending size/scale.
// done=false means storage or entries are exhausted: the caller
// defers the configure ack and retries after a release drains a
// retired pool. fatal=true means the host must close.
@(private, require_results)
rebuffer_now :: proc(h: ^Host) -> (done: bool, fatal: bool) {
	if h.closed {
		return true, false
	}
	if h.current_idx >= 0 && h.current_idx < FRAME_POOLS_MAX {
		old := &h.pools[h.current_idx]
		if old.id != 0 {
			rerr := plat.retire_pool(&h.frames, old.id)
			if rerr != .None && rerr != .Already_Retired {
				return false, true
			}
		}
	}
	reclaim_drained_pools(h)
	idx := free_pool_entry(h)
	if idx < 0 {
		return false, false
	}
	pid, perr := plat.pool_begin(&h.frames)
	if perr == .Storage_Exhausted {
		return false, false
	}
	if perr != .None {
		return false, true
	}
	entry := &h.pools[idx]
	entry.id = pid
	if !create_pool_os(h, entry, h.pending_width, h.pending_height, h.pending_scale) {
		_ = plat.retire_pool(&h.frames, pid)
		_ = plat.pool_reclaim(&h.frames, pid)
		entry^ = {}
		reclaim_drained_pools(h)
		return false, true
	}
	h.current_idx = idx
	h.width = h.pending_width
	h.height = h.pending_height
	h.scale = h.pending_scale
	return true, false
}

// complete_pending finishes a deferred configure: rebuffer at
// the latest pending size/scale, then ack the latest serial. The
// pre-configure frame callback is stale and dropped, and a frame
// at the new size is wanted so the runner redraws after resize
// even without an input event.
@(private, require_results)
complete_pending :: proc(h: ^Host) -> (done: bool, fatal: bool) {
	if h.closed {
		h.ack_pending = false
		h.size_pending = false
		h.scale_pending = false
		return true, false
	}
	if h.configured && !h.ack_pending && !h.scale_pending {
		return true, false
	}
	ok2, fat := rebuffer_now(h)
	if fat || !ok2 {
		return ok2, fat
	}
	if h.ack_pending {
		if !request_uint(h, h.role, XDG_SURFACE_REQUEST_ACK_CONFIGURE, h.ack_serial) {
			return false, true
		}
		h.ack_pending = false
	}
	h.configured = true
	h.size_pending = false
	h.scale_pending = false
	h.callback = 0
	h.frame_pending = false
	h.callback_ready = true
	h.frame_wanted = true
	return true, false
}

// handle_buffer_release records one compositor release using the
// handle retained at submit time, reclaims a drained pool, and
// retries deferred configure work. Ownership stays Held until
// this release or teardown; it is never cancelled after submit.
@(private, require_results)
handle_buffer_release :: proc(h: ^Host, idx: int, slot: int) -> bool {
	entry := &h.pools[idx]
	hh := entry.submitted[slot]
	if hh.token != 0 {
		_ = plat.release(&h.frames, hh)
		entry.submitted[slot] = {}
		entry.slot_free[slot] = true
	}
	_ = reclaim_pool_if_drained(h, idx)
	if h.ack_pending || h.scale_pending {
		_, fatal := complete_pending(h)
		return !fatal
	}
	return true
}
