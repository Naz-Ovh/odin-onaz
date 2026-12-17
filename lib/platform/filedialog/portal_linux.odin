package filedialog

// Linux backend: xdg-desktop-portal FileChooser over the
// onaz:platform/linux/dbus session-bus connection. The call
// is sent async (send_call, no reply wait): the method reply
// carries the Request object path, the pick arrives later as
// a Request.Response signal on that path, and both are
// matched in backend_poll. Some daemons defer the method
// reply until their backend dialog is up, so waiting for it
// in dialogs_start would block the caller; the async send
// never does. Signature: the spec (parent, title, options)
// form. Parenting uses Request.parent_portal
// verbatim ("" = no parent); onaz:platform exposes no
// wl_surface/xdg-foreign handle to build one from. The bus
// socket joins platform.external_wait_register when a
// Platform is bound (EXTERNAL_TOKEN), so Response signals
// arrive in the host's normal wait_events batch.

import "base:runtime"
import "core:strings"
import "core:time"

import dbus "onaz:platform/linux/dbus"
import plat "onaz:platform"

// Stashed_Response holds a Response signal that arrived
// before its method reply named the request path.
Stashed_Response :: struct {
	used:   bool,
	path:   string,
	status: Status,
	paths:  []string,
}

// Linux_State is the backend state behind Dialogs.state.
Linux_State :: struct {
	conn:    dbus.Connection,
	open:    bool,
	matched: bool,
	stash:   [MAX_PENDING]Stashed_Response,
}

backend_init :: proc(d: ^Dialogs) -> Error {
	st := new(Linux_State, d.allocator)
	if st == nil {
		return runtime.Allocator_Error.Out_Of_Memory
	}
	d.state = st
	return Dialog_Error.None
}

backend_destroy :: proc(d: ^Dialogs) {
	st := linux_state(d)
	if st == nil {
		return
	}
	if d.owner != nil && d.wake_registered {
		_ = plat.external_wait_unregister(d.owner, d.wake_id)
		d.wake_registered = false
	}
	for i in 0 ..< MAX_PENDING {
		free_stash_entry(d, &st.stash[i])
	}
	if st.open {
		dbus.close(&st.conn)
	}
	free(st, d.allocator)
	d.state = nil
}

free_stash_entry :: proc(d: ^Dialogs, e: ^Stashed_Response) {
	if !e.used {
		return
	}
	if len(e.path) > 0 {
		delete(e.path, d.allocator)
	}
	for p in e.paths {
		if len(p) > 0 {
			delete(p, d.allocator)
		}
	}
	if len(e.paths) > 0 {
		delete(e.paths, d.allocator)
	}
	e^ = {}
}

@(private, require_results)
linux_state :: proc(d: ^Dialogs) -> ^Linux_State {
	return cast(^Linux_State)d.state
}

// ensure_conn opens the session bus once and subscribes to
// portal Response signals once.
@(require_results)
ensure_conn :: proc(d: ^Dialogs, st: ^Linux_State) -> Error {
	if st.open {
		return Dialog_Error.None
	}
	if err := dbus.connect(&st.conn, d.allocator); err != nil {
		return Dialog_Error.Bus_Failed
	}
	if err := dbus.auth_and_hello(&st.conn, 5000); err != nil {
		dbus.close(&st.conn)
		return Dialog_Error.Bus_Failed
	}
	st.open = true
	if !st.matched {
		rule := dbus.Match_Rule{
			kind      = "signal",
			interface = PORTAL_REQUEST_IFACE,
			member    = "Response",
		}
		if err := dbus.add_match_rule(&st.conn, rule, 5000); err != nil {
			return Dialog_Error.Bus_Failed
		}
		st.matched = true
	}
	// Join the host event loop: the portal socket becomes an
	// external wait of the Platform, token EXTERNAL_TOKEN.
	if d.owner != nil && !d.wake_registered {
		fd := dbus.fd(&st.conn)
		if fd >= 0 {
			id, werr := plat.external_wait_register(
				d.owner, plat.External_Handle(uintptr(fd)), EXTERNAL_TOKEN)
			if werr == nil {
				d.wake_id = id
				d.wake_registered = true
			}
		}
	}
	return Dialog_Error.None
}

backend_start :: proc(d: ^Dialogs, slot: int, req: Request) -> Error {
	st := linux_state(d)
	if st == nil {
		return Dialog_Error.Os_Failed
	}
	if err := ensure_conn(d, st); err != nil {
		return err
	}
	body := portal_call_body(req, context.temp_allocator)
	serial, err := dbus.send_call(
		&st.conn, PORTAL_DEST, PORTAL_PATH, PORTAL_IFACE,
		portal_method(req.kind), "ssa{sv}", body, 5000)
	if err != nil {
		return Dialog_Error.Bus_Failed
	}
	d.slots[slot].serial = serial
	return Dialog_Error.None
}

backend_poll :: proc(d: ^Dialogs) {
	st := linux_state(d)
	if st == nil || !st.open {
		return
	}
	_, _ = dbus.poll_read(&st.conn)
	for {
		msg, has := dbus.next_message(&st.conn)
		if !has {
			break
		}
		handle_portal_message(d, st, msg)
	}
}

// handle_portal_message routes one bus message: method
// replies by serial, Response signals by request path.
handle_portal_message :: proc(d: ^Dialogs, st: ^Linux_State, msg: dbus.Message) {
	switch msg.msg_type {
	case dbus.MSG_METHOD_RETURN:
		handle_method_return(d, st, msg)
	case dbus.MSG_ERROR:
		handle_call_error(d, st, msg)
	case dbus.MSG_SIGNAL:
		handle_response_signal(d, st, msg)
	case:
	}
}

slot_by_serial :: proc(d: ^Dialogs, serial: u32) -> int {
	for i in 0 ..< MAX_PENDING {
		s := &d.slots[i]
		if s.used && !s.done && s.serial == serial && serial != 0 {
			return i
		}
	}
	return -1
}

handle_method_return :: proc(d: ^Dialogs, st: ^Linux_State, msg: dbus.Message) {
	if msg.reply_serial == nil {
		return
	}
	idx := slot_by_serial(d, msg.reply_serial.?)
	if idx < 0 {
		return
	}
	path, ok := portal_decode_call_reply(msg.body)
	if !ok {
		complete_slot(d, idx, .Failed, nil, "")
		return
	}
	cloned, cerr := strings.clone(path, d.allocator)
	if cerr != nil {
		complete_slot(d, idx, .Failed, nil, "")
		return
	}
	if len(d.slots[idx].request_path) > 0 {
		delete(d.slots[idx].request_path, d.allocator)
	}
	d.slots[idx].request_path = cloned
	apply_stash(d, st, idx, cloned)
}

// apply_stash completes idx from a Response that arrived
// before its method reply.
apply_stash :: proc(d: ^Dialogs, st: ^Linux_State, idx: int, path: string) {
	for i in 0 ..< MAX_PENDING {
		e := &st.stash[i]
		if e.used && e.path == path {
			status := e.status
			paths := e.paths
			if len(e.path) > 0 {
				delete(e.path, d.allocator)
			}
			e^ = {}
			complete_slot(d, idx, status, paths, "")
			return
		}
	}
}

handle_call_error :: proc(d: ^Dialogs, st: ^Linux_State, msg: dbus.Message) {
	_ = st
	if msg.reply_serial == nil {
		return
	}
	idx := slot_by_serial(d, msg.reply_serial.?)
	if idx < 0 {
		return
	}
	complete_slot(d, idx, .Failed, nil, "")
}

handle_response_signal :: proc(d: ^Dialogs, st: ^Linux_State, msg: dbus.Message) {
	if msg.interface == nil || msg.interface.? != PORTAL_REQUEST_IFACE {
		return
	}
	if msg.member == nil || msg.member.? != "Response" || msg.path == nil {
		return
	}
	path := msg.path.?
	idx := -1
	for i in 0 ..< MAX_PENDING {
		s := &d.slots[i]
		if s.used && !s.done && s.request_path == path {
			idx = i
			break
		}
	}
	status, paths, ok := portal_decode_response(msg.body, d.allocator)
	if idx >= 0 {
		if !ok {
			complete_slot(d, idx, status, nil, "")
			return
		}
		complete_slot(d, idx, status, paths, "")
		return
	}
	if !ok {
		return
	}
	// No named slot yet: stash by path until the reply lands.
	for i in 0 ..< MAX_PENDING {
		e := &st.stash[i]
		if e.used {
			continue
		}
		cloned, cerr := strings.clone(path, d.allocator)
		if cerr != nil {
			free_paths(d, paths)
			return
		}
		e.used = true
		e.path = cloned
		e.status = status
		e.paths = paths
		return
	}
	free_paths(d, paths)
}

free_paths :: proc(d: ^Dialogs, paths: []string) {
	for p in paths {
		if len(p) > 0 {
			delete(p, d.allocator)
		}
	}
	if len(paths) > 0 {
		delete(paths, d.allocator)
	}
}

backend_cancel :: proc(d: ^Dialogs, slot: int) -> bool {
	st := linux_state(d)
	if st == nil || !st.open {
		return false
	}
	path := d.slots[slot].request_path
	if len(path) == 0 {
		return false
	}
	reply, err := dbus.call_method(&st.conn, PORTAL_DEST, path, PORTAL_REQUEST_IFACE, "Close", "", nil, 3000)
	return err == nil && !reply.is_error
}

// backend_wait blocks in poll(2) on the bus socket (via
// dbus.wait_readable) until the handle completes or the
// timeout lapses: an OS wait, not a sleep loop. Method
// replies are drained by the same poll path, so a daemon
// that answers late still completes the wait.
backend_wait :: proc(d: ^Dialogs, h: Handle, timeout_ms: i32) -> bool {
	st := linux_state(d)
	if st == nil || !st.open {
		backend_poll(d)
		s, found := dialogs_status(d, h)
		return found && s != .Pending
	}
	start := time.now()
	for {
		backend_poll(d)
		s, found := dialogs_status(d, h)
		if found && s != .Pending {
			return true
		}
		if !found {
			return false
		}
		remaining := wait_remaining_ms(start, timeout_ms)
		if remaining == 0 {
			return false
		}
		slice := remaining
		if slice > 250 {
			slice = 250
		}
		_ = dbus.wait_readable(&st.conn, slice)
	}
}

wait_remaining_ms :: proc "contextless" (start: time.Time, timeout_ms: i32) -> i32 {
	if timeout_ms < 0 {
		return 250
	}
	elapsed := i64(time.since(start) / time.Millisecond)
	rem := i64(timeout_ms) - elapsed
	if rem < 0 {
		return 0
	}
	return i32(rem)
}
