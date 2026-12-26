#+build linux
package preferences

import "core:testing"
import dbus "onaz:platform/linux/dbus"

OWNER :: ":1.42"

// variant_body encodes leading strings and then one u32-sized variant.
@(private)
variant_body :: proc(strs: []string, signature: string, value: u32) -> dbus.Writer {
	w := dbus.writer_make(context.allocator)
	for s in strs {
		dbus.w_string(&w, s)
	}
	dbus.w_variant(&w, signature)
	dbus.w_u32(&w, value)
	return w
}

@(private = "file")
reply :: proc(s: ^Portal_State, signature: string, value: u32, sender := OWNER) -> (Portal_Step, bool) {
	s.call = 7
	body := variant_body(nil, signature, value)
	defer delete(body.buf)
	return portal_message(s, {
		msg_type = dbus.MSG_METHOD_RETURN, reply_serial = u32(7), sender = sender,
		signature = "v", body = body.buf[:],
	})
}

@(private = "file")
changed :: proc(s: ^Portal_State, namespace, key, signature: string, value: u32, sender := OWNER) -> (Portal_Step, bool) {
	body := variant_body({namespace, key}, signature, value)
	defer delete(body.buf)
	return portal_message(s, {
		msg_type = dbus.MSG_SIGNAL, path = PORTAL_PATH, interface = PORTAL_SETTINGS,
		member = "SettingChanged", sender = sender, signature = "ssv", body = body.buf[:],
	})
}

@(private = "file")
expect_step :: proc(t: ^testing.T, step: Portal_Step, reduced: bool, want: Portal_Step, want_reduced := false, loc := #caller_location) {
	testing.expect_value(t, step, want, loc = loc)
	testing.expect_value(t, reduced, want_reduced, loc = loc)
}

@(test)
test_appearance_key :: proc(t: ^testing.T) {
	s: Portal_State
	step, reduced := reply(&s, "u", 1)
	expect_step(t, step, reduced, .Apply, true)
	step, reduced = changed(&s, "org.freedesktop.appearance", "reduced-motion", "u", 0)
	expect_step(t, step, reduced, .Apply, false)
	step, reduced = changed(&s, "org.freedesktop.appearance", "reduced-motion", "u", 1)
	expect_step(t, step, reduced, .Apply, true)
}

@(test)
test_fallback_to_gnome_key :: proc(t: ^testing.T) {
	s := Portal_State{call = 7}
	missing := dbus.Message{msg_type = dbus.MSG_ERROR, reply_serial = u32(7), error_name = PORTAL_NOT_FOUND}
	step, reduced := portal_message(&s, missing)
	expect_step(t, step, reduced, .Fall_Back)
	testing.expect_value(t, s.key, Portal_Key.Gnome)
	step, reduced = reply(&s, "b", 0)
	expect_step(t, step, reduced, .Apply, true)
	step, reduced = changed(&s, "org.gnome.desktop.interface", "enable-animations", "b", 1)
	expect_step(t, step, reduced, .Apply, false)
	// The fallback has no further fallback.
	s.call = 7
	step, reduced = portal_message(&s, missing)
	expect_step(t, step, reduced, .Give_Up)
}

@(test)
test_untrusted_messages_are_refused :: proc(t: ^testing.T) {
	s: Portal_State
	step, reduced := reply(&s, "b", 1)
	expect_step(t, step, reduced, .Give_Up)
	step, reduced = reply(&s, "u", 1)
	expect_step(t, step, reduced, .Apply, true)
	step, reduced = changed(&s, "org.freedesktop.appearance", "reduced-motion", "b", 1)
	expect_step(t, step, reduced, .None)
	step, reduced = changed(&s, "org.gnome.desktop.interface", "reduced-motion", "u", 1)
	expect_step(t, step, reduced, .None)
	step, reduced = changed(&s, "org.freedesktop.appearance", "color-scheme", "u", 1)
	expect_step(t, step, reduced, .None)
	step, reduced = changed(&s, "org.freedesktop.appearance", "reduced-motion", "u", 1, ":1.666")
	expect_step(t, step, reduced, .None)
	// A body cut short, and one with trailing bytes.
	body := variant_body({"org.freedesktop.appearance", "reduced-motion"}, "u", 1)
	defer delete(body.buf)
	msg := dbus.Message{
		msg_type = dbus.MSG_SIGNAL, path = PORTAL_PATH, interface = PORTAL_SETTINGS,
		member = "SettingChanged", sender = OWNER, signature = "ssv", body = body.buf[:len(body.buf) - 1],
	}
	step, reduced = portal_message(&s, msg)
	expect_step(t, step, reduced, .None)
	append(&body.buf, 0)
	msg.body = body.buf[:]
	step, reduced = portal_message(&s, msg)
	expect_step(t, step, reduced, .None)
	// A reply to nothing, and another error.
	step, reduced = portal_message(&s, {msg_type = dbus.MSG_METHOD_RETURN, reply_serial = u32(9), sender = OWNER})
	expect_step(t, step, reduced, .None)
	s.call = 7
	step, reduced = portal_message(&s, {msg_type = dbus.MSG_ERROR, reply_serial = u32(7), error_name = "org.freedesktop.DBus.Error.ServiceUnknown"})
	expect_step(t, step, reduced, .Give_Up)
}

@(test)
test_portal_restart_moves_the_owner :: proc(t: ^testing.T) {
	s: Portal_State
	step, reduced := reply(&s, "u", 0)
	body := dbus.writer_make(context.allocator)
	defer delete(body.buf)
	dbus.w_string(&body, PORTAL_NAME)
	dbus.w_string(&body, OWNER)
	dbus.w_string(&body, ":1.77")
	msg := dbus.Message{
		msg_type = dbus.MSG_SIGNAL, path = BUS_PATH, interface = BUS_NAME,
		member = "NameOwnerChanged", sender = ":1.666", signature = "sss", body = body.buf[:],
	}
	step, reduced = portal_message(&s, msg)
	expect_step(t, step, reduced, .None)
	msg.sender = BUS_NAME
	step, reduced = portal_message(&s, msg)
	expect_step(t, step, reduced, .Read)
	step, reduced = changed(&s, "org.freedesktop.appearance", "reduced-motion", "u", 1, ":1.77")
	expect_step(t, step, reduced, .Apply, true)
}
