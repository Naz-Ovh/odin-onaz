// Object serving: registered paths/interfaces with method
// handlers, org.freedesktop.DBus.Properties, and Introspectable.
// serve_message answers one queued method call; dispatch_pending
// and poll_dispatch route everything already received.
package dbus

import "base:runtime"
import "core:strings"

// Object_Handler answers a method call on a registered object.
// Return true when handled (reply already sent via reply_to or
// send_error_reply); false falls through to UnknownMethod.
Object_Handler :: proc(user: rawptr, conn: ^Connection, msg: ^Message) -> bool

// Signal_Handler consumes a signal in route_message. Return true
// when consumed; false leaves it for next_message.
Signal_Handler :: proc(user: rawptr, msg: ^Message) -> bool

// One method signature used for introspection XML.
Method_Sig :: struct {
	name, in_sig, out_sig: string,
}

// One named property of a registered object.
Property :: struct {
	name, sig: string,
	value:    Value,
}

// Registered_Object is one served path+interface pair.
Registered_Object :: struct {
	path, iface: string,
	handler:     Object_Handler,
	user:        rawptr,
	methods:     []Method_Sig,
	props:       [dynamic]Property,
}

// set_signal_handler routes incoming signals to handler.
set_signal_handler :: proc(c: ^Connection, handler: Signal_Handler, user: rawptr) {
	c.signal_handler = handler
	c.signal_user = user
}

ensure_objects :: proc(c: ^Connection) {
	if c.objects == nil {
		c.objects = make([dynamic]Registered_Object, conn_allocator(c))
	}
}

clone_or_err :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	cloned, err := strings.clone(s, allocator)
	if err != nil {
		return "", err
	}
	return cloned, nil
}

free_object_fields :: proc(obj: ^Registered_Object, allocator: runtime.Allocator) {
	if len(obj.path) > 0 {
		delete(obj.path, allocator)
	}
	if len(obj.iface) > 0 {
		delete(obj.iface, allocator)
	}
	for method in obj.methods {
		if len(method.name) > 0 { delete(method.name, allocator) }
		if len(method.in_sig) > 0 { delete(method.in_sig, allocator) }
		if len(method.out_sig) > 0 { delete(method.out_sig, allocator) }
	}
	delete(obj.methods, allocator)
	for prop in obj.props {
		if len(prop.name) > 0 { delete(prop.name, allocator) }
		if len(prop.sig) > 0 { delete(prop.sig, allocator) }
		value_free(prop.value, allocator)
	}
	if obj.props != nil {
		delete(obj.props)
	}
	obj^ = {}
}

// free_objects releases every registered object (called by close).
free_objects :: proc(c: ^Connection) {
	if c.objects == nil {
		c.objects = {}
		return
	}
	allocator := conn_allocator(c)
	for &obj in c.objects {
		free_object_fields(&obj, allocator)
	}
	delete(c.objects)
	c.objects = {}
}

find_object :: proc(c: ^Connection, path, iface: string) -> ^Registered_Object {
	for &obj in c.objects {
		if obj.path == path && obj.iface == iface {
			return &obj
		}
	}
	return nil
}

path_known :: proc(c: ^Connection, path: string) -> bool {
	for obj in c.objects {
		if obj.path == path {
			return true
		}
	}
	return false
}

// register_object serves path+iface. Method signatures are only
// used for introspection; handler still decides every call.
register_object :: proc(c: ^Connection, path, iface: string, handler: Object_Handler, user: rawptr, methods: []Method_Sig = nil) -> Error {
	if len(path) == 0 || len(iface) == 0 {
		return Dbus_Error.Invalid_Argument
	}
	if find_object(c, path, iface) != nil {
		return Dbus_Error.Invalid_Argument
	}
	allocator := conn_allocator(c)
	// Keep the connection allocator for later frees (zero values too).
	if c.allocator.procedure == nil {
		c.allocator = allocator
	}
	ensure_objects(c)
	obj: Registered_Object
	obj.path = clone_or_err(path, allocator) or_return
	obj.iface = clone_or_err(iface, allocator) or_return
	obj.handler = handler
	obj.user = user
	if len(methods) > 0 {
		owned := make([]Method_Sig, len(methods), allocator)
		for method, i in methods {
			owned[i].name = clone_or_err(method.name, allocator) or_return
			owned[i].in_sig = clone_or_err(method.in_sig, allocator) or_return
			owned[i].out_sig = clone_or_err(method.out_sig, allocator) or_return
		}
		obj.methods = owned
	}
	append(&c.objects, obj)
	return nil
}

// unregister_object removes and frees one registration.
unregister_object :: proc(c: ^Connection, path, iface: string) -> bool {
	for obj, i in c.objects {
		if obj.path == path && obj.iface == iface {
			free_object_fields(&c.objects[i], conn_allocator(c))
			ordered_remove(&c.objects, i)
			return true
		}
	}
	return false
}

find_prop :: proc(obj: ^Registered_Object, name: string) -> ^Property {
	for &prop in obj.props {
		if prop.name == name {
			return &prop
		}
	}
	return nil
}

// register_property defines (or replaces) a property with a
// complete-type signature; the value is deep-cloned.
register_property :: proc(c: ^Connection, path, iface, name, sig: string, value: Value) -> Error {
	if len(name) == 0 || !valid_complete_type(sig) {
		return Dbus_Error.Invalid_Argument
	}
	obj := find_object(c, path, iface)
	if obj == nil {
		return Dbus_Error.Invalid_Argument
	}
	allocator := conn_allocator(c)
	if existing := find_prop(obj, name); existing != nil {
		value_free(existing.value, allocator)
		existing.value = value_clone(value, allocator)
		return nil
	}
	if obj.props == nil {
		obj.props = make([dynamic]Property, allocator)
	}
	prop: Property
	prop.name = clone_or_err(name, allocator) or_return
	prop.sig = clone_or_err(sig, allocator) or_return
	prop.value = value_clone(value, allocator)
	append(&obj.props, prop)
	return nil
}

msg_str :: proc(m: Maybe(string)) -> string {
	if m == nil {
		return ""
	}
	return m.?
}

xml_escape_into :: proc(b: ^strings.Builder, s: string) {
	for ch in transmute([]u8)s {
		switch ch {
		case '<': strings.write_string(b, "&lt;")
		case '>': strings.write_string(b, "&gt;")
		case '&': strings.write_string(b, "&amp;")
		case '"': strings.write_string(b, "&quot;")
		case 39:
			strings.write_string(b, "&apos;")
		case:
			strings.write_byte(b, ch)
		}
	}
}

write_sig_args :: proc(b: ^strings.Builder, sig, direction: string) {
	idx := 0
	for idx < len(sig) {
		n := complete_type_len(transmute([]u8)sig[idx:])
		if n <= 0 { break }
		strings.write_string(b, "<arg type=\"")
		xml_escape_into(b, sig[idx:idx + n])
		strings.write_string(b, "\" direction=\"")
		strings.write_string(b, direction)
		strings.write_string(b, "\"/>")
		idx += n
	}
}

// build_introspection renders the node XML for one path.
build_introspection :: proc(c: ^Connection, path: string, allocator := context.temp_allocator) -> string {
	leaf := path
	if idx := strings.last_index_byte(path, '/'); idx >= 0 && idx + 1 < len(path) {
		leaf = path[idx + 1:]
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, "<node name=\"")
	xml_escape_into(&b, leaf)
	strings.write_string(&b, "\">")
	strings.write_string(&b, "<interface name=\"org.freedesktop.DBus.Introspectable\"><method name=\"Introspect\"><arg type=\"s\" direction=\"out\"/></method></interface>")
	strings.write_string(&b, "<interface name=\"org.freedesktop.DBus.Properties\">")
	strings.write_string(&b, "<method name=\"Get\"><arg type=\"s\" direction=\"in\"/><arg type=\"s\" direction=\"in\"/><arg type=\"v\" direction=\"out\"/></method>")
	strings.write_string(&b, "<method name=\"GetAll\"><arg type=\"s\" direction=\"in\"/><arg type=\"a{sv}\" direction=\"out\"/></method>")
	strings.write_string(&b, "<method name=\"Set\"><arg type=\"s\" direction=\"in\"/><arg type=\"s\" direction=\"in\"/><arg type=\"v\" direction=\"in\"/></method>")
	strings.write_string(&b, "</interface>")
	for obj in c.objects {
		if obj.path != path {
			continue
		}
		strings.write_string(&b, "<interface name=\"")
		xml_escape_into(&b, obj.iface)
		strings.write_string(&b, "\">")
		for method in obj.methods {
			strings.write_string(&b, "<method name=\"")
			xml_escape_into(&b, method.name)
			strings.write_string(&b, "\">")
			write_sig_args(&b, method.in_sig, "in")
			write_sig_args(&b, method.out_sig, "out")
			strings.write_string(&b, "</method>")
		}
		for prop in obj.props {
			strings.write_string(&b, "<property name=\"")
			xml_escape_into(&b, prop.name)
			strings.write_string(&b, "\" type=\"")
			xml_escape_into(&b, prop.sig)
			strings.write_string(&b, "\" access=\"readwrite\"/>")
		}
		strings.write_string(&b, "</interface>")
	}
	strings.write_string(&b, "</node>")
	return strings.to_string(b)
}

// emit_properties_changed sends PropertiesChanged for one property.
emit_properties_changed :: proc(c: ^Connection, path, iface, name: string, value: Value, sig: string) -> Error {
	w := writer_make(context.temp_allocator)
	w_string(&w, iface)
	len_pos, start := w_array_begin(&w, 8)
	w_align(&w, 8)
	w_string(&w, name)
	boxed := new(Value, context.temp_allocator)
	boxed^ = value
	if !write_value(&w, "v", Variant_Value{sig = sig, val = boxed}) {
		return Dbus_Error.Invalid_Argument
	}
	w_array_end(&w, len_pos, start)
	w_array(&w, 4, proc(w_: ^Writer) {})
	return send_signal(c, "", path, "org.freedesktop.DBus.Properties", "PropertiesChanged", "sa{sv}as", writer_bytes(&w), 0)
}

// notify_property_changed broadcasts the current property value.
notify_property_changed :: proc(c: ^Connection, path, iface, name: string) -> Error {
	obj := find_object(c, path, iface)
	if obj == nil {
		return Dbus_Error.Invalid_Argument
	}
	prop := find_prop(obj, name)
	if prop == nil {
		return Dbus_Error.Invalid_Argument
	}
	return emit_properties_changed(c, path, iface, name, prop.value, prop.sig)
}

prop_variant_value :: proc(prop: ^Property) -> Value {
	boxed := new(Value, context.temp_allocator)
	boxed^ = prop.value
	return Variant_Value{sig = prop.sig, val = boxed}
}

serve_introspect :: proc(c: ^Connection, msg: ^Message, path: string) -> bool {
	if !path_known(c, path) {
		_ = send_error_reply(c, msg, ERR_UNKNOWN_OBJECT, "unknown object path")
		return true
	}
	w := writer_make(context.temp_allocator)
	w_string(&w, build_introspection(c, path, context.temp_allocator))
	_ = reply_to(c, msg, "s", writer_bytes(&w))
	return true
}

prop_error :: proc(c: ^Connection, msg: ^Message, name, text: string) -> bool {
	_ = send_error_reply(c, msg, name, text)
	return true
}

serve_properties :: proc(c: ^Connection, msg: ^Message, path: string) -> bool {
	member := msg_str(msg.member)
	r := reader_make(msg.body)
	iface_name := r_string(&r)
	if member == "Get" || member == "Set" {
		prop_name := r_string(&r)
		if !r.ok {
			return prop_error(c, msg, ERR_INVALID_ARGS, "bad properties request")
		}
		obj := find_object(c, path, iface_name)
		if obj == nil {
			if path_known(c, path) {
				return prop_error(c, msg, ERR_UNKNOWN_INTERFACE, "unknown interface")
			}
			return prop_error(c, msg, ERR_UNKNOWN_OBJECT, "unknown object path")
		}
		prop := find_prop(obj, prop_name)
		if member == "Get" {
			if prop == nil {
				return prop_error(c, msg, ERR_INVALID_ARGS, "unknown property")
			}
			w := writer_make(context.temp_allocator)
			if !write_value(&w, "v", prop_variant_value(prop)) {
				return prop_error(c, msg, ERR_FAILED, "value not encodable")
			}
			_ = reply_to(c, msg, "v", writer_bytes(&w))
			return true
		}
		// Set: variant signature must match, then store and notify.
		sig := r_signature(&r)
		if prop == nil || !r.ok || sig != prop.sig {
			return prop_error(c, msg, ERR_INVALID_ARGS, "property signature mismatch")
		}
		value, vok := read_value(&r, sig, context.temp_allocator)
		if !vok {
			return prop_error(c, msg, ERR_INVALID_ARGS, "bad property value")
		}
		allocator := conn_allocator(c)
		value_free(prop.value, allocator)
		prop.value = value_clone(value, allocator)
		_ = emit_properties_changed(c, path, iface_name, prop_name, prop.value, prop.sig)
		_ = reply_to(c, msg, "", nil)
		return true
	}
	if member == "GetAll" {
		if !r.ok {
			return prop_error(c, msg, ERR_INVALID_ARGS, "bad properties request")
		}
		obj := find_object(c, path, iface_name)
		if obj == nil {
			if path_known(c, path) {
				return prop_error(c, msg, ERR_UNKNOWN_INTERFACE, "unknown interface")
			}
			return prop_error(c, msg, ERR_UNKNOWN_OBJECT, "unknown object path")
		}
		w := writer_make(context.temp_allocator)
		len_pos, start := w_array_begin(&w, 8)
		for &prop in obj.props {
			w_align(&w, 8)
			w_string(&w, prop.name)
			if !write_value(&w, "v", prop_variant_value(&prop)) {
				return prop_error(c, msg, ERR_FAILED, "value not encodable")
			}
		}
		w_array_end(&w, len_pos, start)
		_ = reply_to(c, msg, "a{sv}", writer_bytes(&w))
		return true
	}
	if path_known(c, path) {
		return prop_error(c, msg, ERR_UNKNOWN_METHOD, "unknown properties method")
	}
	return prop_error(c, msg, ERR_UNKNOWN_OBJECT, "unknown object path")
}

// serve_message answers one method call from the queue (Introspect,
// Properties, or the registered object handler).
serve_message :: proc(c: ^Connection, msg: ^Message) -> bool {
	if msg.msg_type != MSG_METHOD_CALL {
		return false
	}
	path := msg_str(msg.path)
	iface := msg_str(msg.interface)
	member := msg_str(msg.member)
	if iface == "org.freedesktop.DBus.Introspectable" && member == "Introspect" {
		return serve_introspect(c, msg, path)
	}
	if iface == "org.freedesktop.DBus.Properties" {
		return serve_properties(c, msg, path)
	}
	obj := find_object(c, path, iface)
	if obj != nil {
		handler := obj.handler
		user := obj.user
		if handler != nil && handler(user, c, msg) {
			return true
		}
		return prop_error(c, msg, ERR_UNKNOWN_METHOD, "unknown method")
	}
	if path_known(c, path) {
		return prop_error(c, msg, ERR_UNKNOWN_INTERFACE, "unknown interface")
	}
	return prop_error(c, msg, ERR_UNKNOWN_OBJECT, "unknown object path")
}

// dispatch_pending routes every already-queued message. Returns
// how many were consumed by a signal handler or the object server.
dispatch_pending :: proc(c: ^Connection) -> int {
	handled := 0
	for {
		msg, has := pop_queue(c)
		if !has { break }
		if route_message(c, &msg) {
			handled += 1
		} else {
			stash_message(c, msg)
		}
	}
	return handled
}

// poll_dispatch reads available bytes, then routes the queue.
poll_dispatch :: proc(c: ^Connection) -> (handled: int, err: Error) {
	_, perr := poll_read(c)
	handled = dispatch_pending(c)
	return handled, perr
}
