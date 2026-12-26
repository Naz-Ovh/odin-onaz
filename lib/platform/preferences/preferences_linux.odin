// Linux: the XDG settings portal over a session-bus socket that joins the
// platform's external waits. Only connecting blocks, and only briefly;
// every answer is read when the socket is ready.
package preferences

import "base:runtime"
import "onaz:platform"
import dbus "onaz:platform/linux/dbus"

// Budget for the bus daemon's auth and Hello, and for a full send buffer.
CONNECT_TIMEOUT_MS :: 100
SEND_TIMEOUT_MS :: 20

// Backend owns the connection, which exists only while it is in use.
Backend :: struct {
	conn:    ^dbus.Connection,
	wait_id: platform.External_Wait_Id, // kept after a drop: a queued event is still ours
	portal:  Portal_State,
}

// start connects to the session bus and asks the portal without waiting.
@(require_results)
start :: proc(w: ^Watcher, p: ^platform.Platform, allocator := context.allocator) -> Error {
	if w == nil || p == nil {
		return .Bad_Input
	}
	if w.backend.conn != nil {
		return .None
	}
	conn, aerr := new(dbus.Connection, allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	if dbus.connect(conn, allocator) != nil {
		free(conn, allocator)
		return .Unavailable
	}
	if dbus.auth_and_hello(conn, CONNECT_TIMEOUT_MS) != nil {
		dbus.close(conn)
		free(conn, allocator)
		return .Unavailable
	}
	return attach(w, p, conn, allocator)
}

// attach takes over an authenticated connection; on failure it is freed.
@(private, require_results)
attach :: proc(w: ^Watcher, p: ^platform.Platform, conn: ^dbus.Connection, allocator: runtime.Allocator) -> Error {
	w.platform = p
	w.allocator = allocator
	w.backend = {conn = conn}
	handle := platform.External_Handle(uintptr(dbus.fd(conn)))
	id, werr := platform.external_wait_register(p, handle, 0)
	if werr != nil {
		drop(w)
		full := werr == platform.Error(platform.Platform_Error.Limit_Reached)
		return .Limit_Reached if full else .Os_Failed
	}
	w.backend.wait_id = id
	if !watch_owner(w) || !watch_setting(w) || !read_setting(w) {
		drop(w)
		return .Unavailable
	}
	return .None
}

// handle reads the bus when ev is the watcher's own.
handle :: proc(w: ^Watcher, ev: platform.External_Ready) -> (mine: bool, changed: bool) {
	if w == nil || w.backend.wait_id == 0 || ev.id != w.backend.wait_id {
		return false, false
	}
	conn := w.backend.conn
	if conn == nil {
		return true, false
	}
	before := w.value
	_, err := dbus.poll_read(conn)
	// A full buffer with no whole message would stay readable forever.
	if err != nil || conn.in_len >= dbus.IN_CAP {
		drop(w)
		return true, false
	}
	for {
		msg := dbus.next_message(conn) or_break
		step, reduced := portal_message(&w.backend.portal, msg)
		ok := true
		switch step {
		case .None:
		case .Apply:
			w.value.reduced_motion = reduced
		case .Fall_Back:
			ok = watch_setting(w) && read_setting(w)
		case .Read:
			ok = read_setting(w)
		case .Give_Up:
			ok = false
		}
		if !ok {
			drop(w)
			break
		}
	}
	return true, w.value != before
}

// stop unregisters and frees; call it before the platform is destroyed.
stop :: proc(w: ^Watcher) {
	if w == nil {
		return
	}
	drop(w)
	w^ = {}
}

// drop closes the connection and keeps the last value read.
@(private = "file")
drop :: proc(w: ^Watcher) {
	conn := w.backend.conn
	if conn == nil {
		return
	}
	if w.backend.wait_id != 0 {
		// Nothing to do on failure: closing the fd also leaves the epoll set.
		_ = platform.external_wait_unregister(w.platform, w.backend.wait_id)
	}
	dbus.close(conn)
	free(conn, w.allocator)
	w.backend.conn = nil
}

@(private = "file")
watch_owner :: proc(w: ^Watcher) -> bool {
	return add_match(w, {
		kind = "signal", sender = BUS_NAME, interface = BUS_NAME,
		member = "NameOwnerChanged", path = BUS_PATH, arg0 = PORTAL_NAME,
	})
}

// watch_setting subscribes to the one setting in use, so no other wakes us.
@(private = "file")
watch_setting :: proc(w: ^Watcher) -> bool {
	setting := portal_setting(w.backend.portal.key)
	return add_match(w, {
		kind = "signal", sender = PORTAL_NAME, interface = PORTAL_SETTINGS,
		member = "SettingChanged", path = PORTAL_PATH,
		arg0 = setting.namespace, arg1 = setting.key,
	})
}

// add_match sends AddMatch without waiting for the bus to answer.
@(private = "file")
add_match :: proc(w: ^Watcher, rule: dbus.Match_Rule) -> bool {
	text := dbus.match_rule_string(rule, w.allocator) or_return
	defer delete(text, w.allocator)
	body := dbus.writer_make(w.allocator)
	defer delete(body.buf)
	dbus.w_string(&body, text)
	_, err := dbus.send_call(
		w.backend.conn, BUS_NAME, BUS_PATH, BUS_NAME, "AddMatch", "s",
		dbus.writer_bytes(&body), SEND_TIMEOUT_MS)
	return err == nil
}

@(private = "file")
read_setting :: proc(w: ^Watcher) -> bool {
	setting := portal_setting(w.backend.portal.key)
	body := dbus.writer_make(w.allocator)
	defer delete(body.buf)
	dbus.w_string(&body, setting.namespace)
	dbus.w_string(&body, setting.key)
	serial, err := dbus.send_call(
		w.backend.conn, PORTAL_NAME, PORTAL_PATH, PORTAL_SETTINGS, "ReadOne", "ss",
		dbus.writer_bytes(&body), SEND_TIMEOUT_MS)
	if err != nil {
		return false
	}
	w.backend.portal.call = serial
	return true
}
