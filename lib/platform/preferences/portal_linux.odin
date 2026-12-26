// What one bus message from the XDG settings portal means. Pure: no I/O.
package preferences

import dbus "onaz:platform/linux/dbus"

PORTAL_NAME :: "org.freedesktop.portal.Desktop"
PORTAL_PATH :: "/org/freedesktop/portal/desktop"
PORTAL_SETTINGS :: "org.freedesktop.portal.Settings"
PORTAL_NOT_FOUND :: "org.freedesktop.portal.Error.NotFound"
BUS_NAME :: "org.freedesktop.DBus"
BUS_PATH :: "/org/freedesktop/DBus"

// A D-Bus bus name is at most 255 bytes.
NAME_CAP :: 255

// Portal_Key is the setting in use: the standard one, then GNOME's.
Portal_Key :: enum u8 {
	Appearance,
	Gnome,
}

// Portal_Setting names one portal setting.
Portal_Setting :: struct {
	namespace: string,
	key:       string,
}

// portal_setting returns the names behind a Portal_Key.
@(require_results)
portal_setting :: proc(key: Portal_Key) -> Portal_Setting {
	switch key {
	case .Appearance:
		return {"org.freedesktop.appearance", "reduced-motion"}
	case .Gnome:
		return {"org.gnome.desktop.interface", "enable-animations"}
	}
	return {}
}

// Portal_State tracks the call in flight and who may announce changes.
Portal_State :: struct {
	key:       Portal_Key,
	call:      u32, // serial of the ReadOne in flight, 0 for none
	owner_len: int,
	owner:     [NAME_CAP]u8,
}

// Portal_Step is what the connection owner has to do after a message.
Portal_Step :: enum u8 {
	None,
	Apply, // reduced holds the new value
	Fall_Back, // state.key changed: subscribe to it and read it
	Read, // the portal restarted
	Give_Up, // no usable answer: close the connection
}

// portal_message routes one bus message; everything in it is untrusted.
@(require_results)
portal_message :: proc(s: ^Portal_State, msg: dbus.Message) -> (step: Portal_Step, reduced: bool) {
	switch msg.msg_type {
	case dbus.MSG_METHOD_RETURN:
		return portal_reply(s, msg)
	case dbus.MSG_ERROR:
		return portal_error(s, msg), false
	case dbus.MSG_SIGNAL:
		return portal_signal(s, msg)
	}
	return .None, false
}

@(private = "file")
answers_call :: proc(s: ^Portal_State, msg: dbus.Message) -> bool {
	serial, has := msg.reply_serial.?
	return has && s.call != 0 && serial == s.call
}

@(private = "file")
portal_reply :: proc(s: ^Portal_State, msg: dbus.Message) -> (Portal_Step, bool) {
	if !answers_call(s, msg) {
		return .None, false
	}
	// Only a unique name can own the portal; the bus stamps the sender.
	sender := msg.sender.? or_else ""
	if len(sender) < 2 || sender[0] != ':' || !set_owner(s, sender) {
		return .None, false
	}
	s.call = 0
	if msg.signature != "v" {
		return .Give_Up, false
	}
	r := dbus.reader_make(msg.body)
	reduced, ok := read_value(&r, s.key)
	if !ok {
		return .Give_Up, false
	}
	return .Apply, reduced
}

@(private = "file")
portal_error :: proc(s: ^Portal_State, msg: dbus.Message) -> Portal_Step {
	if !answers_call(s, msg) {
		return .None
	}
	s.call = 0
	name := msg.error_name.? or_else ""
	if name == PORTAL_NOT_FOUND && s.key == .Appearance {
		s.key = .Gnome
		return .Fall_Back
	}
	return .Give_Up
}

@(private = "file")
portal_signal :: proc(s: ^Portal_State, msg: dbus.Message) -> (Portal_Step, bool) {
	path := msg.path.? or_else ""
	iface := msg.interface.? or_else ""
	member := msg.member.? or_else ""
	sender := msg.sender.? or_else ""
	r := dbus.reader_make(msg.body)
	if iface == BUS_NAME && member == "NameOwnerChanged" {
		if sender != BUS_NAME || path != BUS_PATH || msg.signature != "sss" {
			return .None, false
		}
		name := dbus.r_string(&r)
		_ = dbus.r_string(&r)
		owner := dbus.r_string(&r)
		if !r.ok || name != PORTAL_NAME || !set_owner(s, owner) {
			return .None, false
		}
		return .Read if len(owner) > 0 && s.call == 0 else .None, false
	}
	if iface != PORTAL_SETTINGS || member != "SettingChanged" || path != PORTAL_PATH || msg.signature != "ssv" {
		return .None, false
	}
	// A signal sent straight to us skips the match rule, so check who sent it.
	if s.owner_len == 0 || sender != string(s.owner[:s.owner_len]) {
		return .None, false
	}
	setting := portal_setting(s.key)
	namespace := dbus.r_string(&r)
	key := dbus.r_string(&r)
	if !r.ok || namespace != setting.namespace || key != setting.key {
		return .None, false
	}
	reduced, ok := read_value(&r, s.key)
	if !ok {
		return .None, false
	}
	return .Apply, reduced
}

@(private = "file")
set_owner :: proc(s: ^Portal_State, name: string) -> bool {
	if len(name) > NAME_CAP {
		return false
	}
	s.owner_len = copy(s.owner[:], name)
	return true
}

// read_value decodes the trailing variant: uint32 1 or boolean false reduce.
@(private = "file")
read_value :: proc(r: ^dbus.Reader, key: Portal_Key) -> (reduced: bool, ok: bool) {
	signature := dbus.r_signature(r)
	if !r.ok || signature != ("u" if key == .Appearance else "b") {
		return false, false
	}
	value := dbus.r_u32(r)
	if !r.ok || r.pos != len(r.buf) {
		return false, false
	}
	switch key {
	case .Appearance:
		return value == 1, true
	case .Gnome:
		return value == 0, value <= 1
	}
	return false, false
}
