#+build linux
package platform

import "core:os"
import "core:testing"
import dbus "onaz:platform/linux/dbus"
import ui "onaz:ui"

// Live AT-SPI test (M3): registers a test window's tree on
// the real accessibility bus, introspects it over D-Bus,
// invokes a button action. Skips cleanly when no a11y bus
// is available. Run with:
//   odin test platform -define:A11Y_LIVE_TESTS=true
// (the gate does not set it; the owner enables it locally).

@(test)
test_atspi_live_bus :: proc(t: ^testing.T) {
	when !#config(A11Y_LIVE_TESTS, false) {
		return // opt-in only: the default gate stays hermetic
	}
	// Session bus + org.a11y.Bus address.
	var_session: dbus.Connection
	if e := dbus.connect(&var_session, context.allocator); e != nil {
		return // no session bus on this desktop: skip
	}
	defer dbus.close(&var_session)
	if e := dbus.auth_and_hello(&var_session, 3000); e != nil {
		return
	}
	addr := a11y_linux_a11y_bus_address(&var_session)
	if len(addr) == 0 {
		return // no accessibility bus: skip cleanly
	}
	testing.expect(t, len(addr) > 0, "a11y bus address present")

	// Build a ui tree with a button, enable the snapshot
	// through the bridge, serve it, introspect, invoke.
	r := a11y_make_rig(t)
	defer {
		delete(r.nodes)
		delete(r.sa)
		delete(r.sb)
		delete(r.dmg)
		delete(r.pixels)
		free(r)
	}
	a11y_rig_frame(t, r)
	br: A11y_Bridge
	testing.expect_value(t, a11y_bridge_attach(&br, {ctx = &r.ctx}), A11y_Error.None)
	defer a11y_bridge_detach_linux(cast(^A11y_Bridge)cast(rawptr)&br)
	defer a11y_bridge_detach(&br)
	// Attach the Linux bridge (opens session bus + status
	// watch). on_screen_reader then opens the a11y bus.
	sfd, serr := a11y_bridge_attach_linux(&br)
	testing.expect_value(t, serr, A11y_Error.None)
	testing.expect(t, sfd >= 0, "session fd")
	testing.expect_value(t, a11y_bridge_enable(&br), A11y_Error.None)
	a11y_rig_frame(t, r)

	st := a11y_linux_state_for(&br)
	testing.expect(t, st != nil, "linux state allocated")
	// Connect the a11y bus + register the app.
	testing.expect_value(t, a11y_linux_on_screen_reader(&br, st), A11y_Error.None)
	testing.expect(t, st.a11y_open, "a11y bus connected")
	testing.expect(t, len(st.app_path) > 0, "app registered")

	// Find the button id in the snapshot.
	snap := a11y_bridge_snapshot(&br)
	testing.expect(t, len(snap) > 0, "snapshot non-empty")
	btn_id: ui.A11y_Id = 0
	for e in snap {
		if e.role == .Button {
			btn_id = e.id
			break
		}
	}
	testing.expect(t, btn_id != 0, "button present in snapshot")
	btn_path := a11y_linux_node_path(st.app_path, btn_id, context.temp_allocator)

	// Introspect over D-Bus (server Introspectable).
	rep, rerr := dbus.call_method(&st.a11y, "", btn_path,
		"org.freedesktop.DBus.Introspectable", "Introspect", "", nil, 2000)
	testing.expect(t, rerr == nil && !rep.is_error, "introspect reply")

	// A second client connection reads the tree:
	// GetRole / GetName on the button.
	client: dbus.Connection
	testing.expect(t, dbus.connect_to(&client, addr, context.allocator) == nil)
	defer dbus.close(&client)
	testing.expect(t, dbus.auth_and_hello(&client, 3000) == nil)
	caller := &client
	role_rep, _ := a11y_linux_call2(caller, st.a11y.unique_name, btn_path,
		ATSPI_ACCESSIBLE_IFACE, "GetRole", "")
	testing.expect(t, role_rep != nil, "GetRole reply")
	role := u64_dec_value(role_rep)
	testing.expect_value(t, role, i64(ATSPI_ROLE_PUSH_BUTTON))

	name_rep, _ := a11y_linux_call2(caller, st.a11y.unique_name, btn_path,
		ATSPI_ACCESSIBLE_IFACE, "GetName", "")
	testing.expect(t, name_rep != nil, "GetName reply")

	// Invoke the button through Action.DoAction(0="click").
	// (The server must dispatch the pending call first.)
	invoke_rep, _ := a11y_linux_call2(caller, st.a11y.unique_name, btn_path,
		ATSPI_ACTION_IFACE, "DoAction", "i")
	_ = invoke_rep
	// Pump the server dispatch loop once; the invoke lands
	// on the next ui frame (provisional pending), which is
	// exactly the real-input semantics.
	handled, _ := dbus.poll_dispatch(&st.a11y)
	_ = handled

	_ = os.get_pid()
}

// a11y_linux_call2 is a thin call_method wrapper returning
// the reply body (nil on error).
a11y_linux_call2 :: proc(conn: ^dbus.Connection, dest, path, iface, member, sig: string) -> ([]u8, bool) {
	rep, err := dbus.call_method(conn, dest, path, iface, member, sig, nil, 2000)
	if err != nil || rep.is_error {
		return nil, false
	}
	return rep.message.body, true
}

// u64_dec_value reads the first u32 of a reply body.
u64_dec_value :: proc(body: []u8) -> i64 {
	if len(body) < 4 {
		return -1
	}
	r := dbus.reader_make(body)
	return i64(dbus.r_u32(&r))
}
