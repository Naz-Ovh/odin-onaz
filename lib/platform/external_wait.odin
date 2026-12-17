package platform

// External waits: one idle wait, many sources.
//
// An app whose idle wait must cover more than the window system
// (FDM's UI blocks on its IPC socket next to the compositor)
// registers that object once: on Linux the fd joins the same epoll
// instance wait_events blocks in, on Windows the HANDLE joins the
// MsgWaitForMultipleObjectsEx object list. No polling, no helper
// thread: wait_events returns External_Ready{id, token} in the
// same batch as window events, in arrival order, when the object
// is readable/signalled.
//
// Readiness is level-triggered, so the object stays ready until
// the app drains it: an app that read only part of the data gets
// another External_Ready on the next wait. Readiness coalesces
// per object within one batch (one External_Ready per registered
// object, like Wake), and the caller's token is echoed back so one
// app-side handler can serve several objects. The platform never
// reads, resets, duplicates or closes the object; the app owns it
// and calls external_wait_unregister before closing it. A closed
// object left registered is not an error: Linux drops it from the
// epoll set, Windows reports the wait failure as Os_Failed.
//
// Registration needs the backend's wait machinery: on Linux the
// epoll fds are opened on demand, so an app can register its IPC
// socket before the first window_open and block in one wait from
// then on. EXT_MAX_WAITS bounds the table per Platform; a full
// table is Limit_Reached.

// EXT_MAX_WAITS bounds registered external waits per Platform.
// It fits MsgWaitForMultipleObjectsEx's object list together with
// the wake event (MAXIMUM_WAIT_OBJECTS is 64) and keeps the epoll
// tag block small.
EXT_MAX_WAITS :: 16

// External_Handle is one OS pollable object widened to uintptr so
// this contract stays portable: Linux passes a file descriptor,
// Windows an event HANDLE. Zero is invalid, and the object stays
// the app's to close.
External_Handle :: distinct uintptr

// External_Wait_Id identifies one external_wait_register call. It
// never repeats for the life of the Platform (a removed slot gets a
// fresh id on reuse), so a stale id from a copied event never
// unregisters a newer object.
External_Wait_Id :: distinct u32

// External_Wait is one table slot: the id, the caller token and
// whether the slot is in use.
External_Wait :: struct {
	id:    External_Wait_Id,
	token: u64,
	used:  bool,
}

// External_Waits is the portable registration table. It stores no
// OS object: every backend keeps its own parallel array of fds or
// HANDLEs at the same slot index.
External_Waits :: struct {
	next_id: u32,
	slots:   [EXT_MAX_WAITS]External_Wait,
	count:   int,
}

@(private, require_results)
check_external_handle :: proc(h: External_Handle) -> Error {
	if h == 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.None
}

// external_wait_add claims the lowest free slot with a fresh id.
@(private, require_results)
external_wait_add :: proc(w: ^External_Waits, token: u64) -> (slot: int, id: External_Wait_Id, ok: bool) {
	if w == nil || w.count >= EXT_MAX_WAITS {
		return -1, 0, false
	}
	for i in 0..<EXT_MAX_WAITS {
		if w.slots[i].used {
			continue
		}
		w.next_id += 1
		if w.next_id == 0 {
			w.next_id = 1
		}
		w.slots[i] = {id = External_Wait_Id(w.next_id), token = token, used = true}
		w.count += 1
		return i, w.slots[i].id, true
	}
	return -1, 0, false
}

@(private, require_results)
external_wait_find :: proc(w: ^External_Waits, id: External_Wait_Id) -> (slot: int, ok: bool) {
	if w == nil || id == 0 {
		return -1, false
	}
	for i in 0..<EXT_MAX_WAITS {
		if w.slots[i].used && w.slots[i].id == id {
			return i, true
		}
	}
	return -1, false
}

// external_wait_remove frees one slot and returns its token (for
// backends that log or reuse it).
@(private, require_results)
external_wait_remove :: proc(w: ^External_Waits, id: External_Wait_Id) -> (slot: int, token: u64, ok: bool) {
	found, ok2 := external_wait_find(w, id)
	if !ok2 {
		return -1, 0, false
	}
	token = w.slots[found].token
	w.slots[found] = {}
	if w.count > 0 {
		w.count -= 1
	}
	return found, token, true
}

// external_slot_for_index maps a 0-based index among the
// registered waits (the order a backend passes them to the OS wait,
// lowest slot first) to its table slot. Holes are skipped, so this
// is the inverse of the handle/object array a backend builds.
@(private, require_results)
external_slot_for_index :: proc(w: ^External_Waits, index: int) -> (slot: int, ok: bool) {
	if w == nil || index < 0 {
		return -1, false
	}
	seen := 0
	for i in 0..<EXT_MAX_WAITS {
		if !w.slots[i].used {
			continue
		}
		if seen == index {
			return i, true
		}
		seen += 1
	}
	return -1, false
}