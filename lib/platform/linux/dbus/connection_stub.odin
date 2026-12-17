#+build !linux
package dbus

import "base:runtime"

// D-Bus connection failures.
Dbus_Error :: enum u8 {
	None,
	No_Address,
	Bad_Address,
	Unsupported,
	Auth_Failed,
	Hello_Failed,
	Invalid_Message,
	Connection_Lost,
	Timed_Out,

// Remote (bus-side) error reply was received.
	Remote_Error,
	// Invalid argument to a client/server call.
	Invalid_Argument,
}
// A connection or allocation error.
Error :: union #shared_nil {
	Dbus_Error,
	runtime.Allocator_Error,
}
// Connection is the unsupported-platform stub.
Connection :: struct {
	open: bool,
}

// connect always fails on this platform.
@(require_results)
connect :: proc(c: ^Connection, allocator := context.allocator) -> Error {
	_ = allocator
	c^ = {}
	return Dbus_Error.Unsupported
}

// close is a no-op on this platform.
close :: proc(c: ^Connection) {
	c^ = {}
}

// fd returns -1 on this platform.
fd :: proc(c: ^Connection) -> i32 {
	_ = c
	return -1
}

// flush always fails on this platform.
flush :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	_ = c
	_ = timeout_ms
	return Dbus_Error.Unsupported
}

// wait_readable always fails on this platform.
@(require_results)
wait_readable :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	_ = c
	_ = timeout_ms
	return Dbus_Error.Unsupported
}

// auth_and_hello always fails on this platform.
@(require_results)
auth_and_hello :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	_ = c
	_ = timeout_ms
	return Dbus_Error.Unsupported
}

// send_call always fails on this platform.
send_call :: proc(
	c: ^Connection, dest, path, iface, member, sig: string, body: []u8, timeout_ms: i32,
) -> (serial: u32, err: Error) {
	_ = c
	_ = dest
	_ = path
	_ = iface
	_ = member
	_ = sig
	_ = body
	_ = timeout_ms
	return 0, Dbus_Error.Unsupported
}

// poll_read always fails on this platform.
poll_read :: proc(c: ^Connection) -> (int, Error) {
	_ = c
	return 0, Dbus_Error.Unsupported
}

// next_message never yields on this platform.
next_message :: proc(c: ^Connection) -> (Message, bool) {
	_ = c
	return {}, false
}
// Standard D-Bus error names sent by the object server.
ERR_UNKNOWN_OBJECT :: "org.freedesktop.DBus.Error.UnknownObject"
ERR_UNKNOWN_INTERFACE :: "org.freedesktop.DBus.Error.UnknownInterface"
ERR_UNKNOWN_METHOD :: "org.freedesktop.DBus.Error.UnknownMethod"
ERR_UNKNOWN_PROPERTY :: "org.freedesktop.DBus.Error.UnknownProperty"
ERR_INVALID_ARGS :: "org.freedesktop.DBus.Error.InvalidArgs"
ERR_FAILED :: "org.freedesktop.DBus.Error.Failed"

// Reply is the outcome of a method call matched by serial.
Reply :: struct {
	is_error:   bool,
	error_name: string,
	error_text: string,
	message:    Message,
}

// Match_Rule is one AddMatch rule. Empty fields are omitted.
Match_Rule :: struct {
	kind, sender, interface, member, path, path_namespace, destination, arg0, arg1: string,
}

// Object_Handler answers a method call on a registered object.
Object_Handler :: proc(user: rawptr, conn: ^Connection, msg: ^Message) -> bool

// Signal_Handler consumes a signal.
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

// connect_to always fails on this platform.
connect_to :: proc(c: ^Connection, address: string, allocator := context.allocator) -> Error {
	_ = c
	_ = address
	_ = allocator
	return Dbus_Error.Unsupported
}

// connect_system always fails on this platform.
connect_system :: proc(c: ^Connection, allocator := context.allocator) -> Error {
	_ = c
	_ = allocator
	return Dbus_Error.Unsupported
}

// connection_from_fd always fails on this platform.
connection_from_fd :: proc(c: ^Connection, fd_value: i32, allocator := context.allocator) -> Error {
	_ = c
	_ = fd_value
	_ = allocator
	return Dbus_Error.Unsupported
}

// send_message always fails on this platform.
send_message :: proc(c: ^Connection, hdr: Header, body: []u8, timeout_ms: i32) -> (serial: u32, err: Error) {
	_ = c
	_ = hdr
	_ = body
	_ = timeout_ms
	return 0, Dbus_Error.Unsupported
}

// send_signal always fails on this platform.
send_signal :: proc(c: ^Connection, dest, path, iface, member, sig: string, body: []u8, timeout_ms: i32) -> Error {
	_ = c
	_ = dest
	_ = path
	_ = iface
	_ = member
	_ = sig
	_ = body
	_ = timeout_ms
	return Dbus_Error.Unsupported
}

// reply_to always fails on this platform.
reply_to :: proc(c: ^Connection, req: ^Message, sig: string, body: []u8) -> Error {
	_ = c
	_ = req
	_ = sig
	_ = body
	return Dbus_Error.Unsupported
}

// send_error_reply always fails on this platform.
send_error_reply :: proc(c: ^Connection, req: ^Message, name, text: string) -> Error {
	_ = c
	_ = req
	_ = name
	_ = text
	return Dbus_Error.Unsupported
}

// call_method always fails on this platform.
call_method :: proc(c: ^Connection, dest, path, iface, member, sig: string, body: []u8, timeout_ms: i32) -> (Reply, Error) {
	_ = c
	_ = dest
	_ = path
	_ = iface
	_ = member
	_ = sig
	_ = body
	_ = timeout_ms
	return {}, Dbus_Error.Unsupported
}

// wait_reply always fails on this platform.
wait_reply :: proc(c: ^Connection, serial: u32, timeout_ms: i32) -> (Reply, Error) {
	_ = c
	_ = serial
	_ = timeout_ms
	return {}, Dbus_Error.Unsupported
}

// match_rule_string cannot render on this platform.
match_rule_string :: proc(rule: Match_Rule, allocator := context.temp_allocator) -> (string, bool) {
	_ = rule
	_ = allocator
	return "", false
}

// add_match always fails on this platform.
add_match :: proc(c: ^Connection, rule: string, timeout_ms: i32) -> Error {
	_ = c
	_ = rule
	_ = timeout_ms
	return Dbus_Error.Unsupported
}

// add_match_rule always fails on this platform.
add_match_rule :: proc(c: ^Connection, rule: Match_Rule, timeout_ms: i32) -> Error {
	_ = c
	_ = rule
	_ = timeout_ms
	return Dbus_Error.Unsupported
}

// remove_match always fails on this platform.
remove_match :: proc(c: ^Connection, rule: string, timeout_ms: i32) -> Error {
	_ = c
	_ = rule
	_ = timeout_ms
	return Dbus_Error.Unsupported
}

// request_name always fails on this platform.
request_name :: proc(c: ^Connection, name: string, timeout_ms: i32) -> (u32, Error) {
	_ = c
	_ = name
	_ = timeout_ms
	return 0, Dbus_Error.Unsupported
}

// release_name always fails on this platform.
release_name :: proc(c: ^Connection, name: string, timeout_ms: i32) -> (u32, Error) {
	_ = c
	_ = name
	_ = timeout_ms
	return 0, Dbus_Error.Unsupported
}

// set_signal_handler is a no-op on this platform.
set_signal_handler :: proc(c: ^Connection, handler: Signal_Handler, user: rawptr) {
	_ = c
	_ = handler
	_ = user
}

// register_object always fails on this platform.
register_object :: proc(c: ^Connection, path, iface: string, handler: Object_Handler, user: rawptr, methods: []Method_Sig = nil) -> Error {
	_ = c
	_ = path
	_ = iface
	_ = handler
	_ = user
	_ = methods
	return Dbus_Error.Unsupported
}

// unregister_object never finds anything on this platform.
unregister_object :: proc(c: ^Connection, path, iface: string) -> bool {
	_ = c
	_ = path
	_ = iface
	return false
}

// register_property always fails on this platform.
register_property :: proc(c: ^Connection, path, iface, name, sig: string, value: Value) -> Error {
	_ = c
	_ = path
	_ = iface
	_ = name
	_ = sig
	_ = value
	return Dbus_Error.Unsupported
}

// notify_property_changed always fails on this platform.
notify_property_changed :: proc(c: ^Connection, path, iface, name: string) -> Error {
	_ = c
	_ = path
	_ = iface
	_ = name
	return Dbus_Error.Unsupported
}

// serve_message never handles on this platform.
serve_message :: proc(c: ^Connection, msg: ^Message) -> bool {
	_ = c
	_ = msg
	return false
}

// dispatch_pending handles nothing on this platform.
dispatch_pending :: proc(c: ^Connection) -> int {
	_ = c
	return 0
}

// poll_dispatch always fails on this platform.
poll_dispatch :: proc(c: ^Connection) -> (handled: int, err: Error) {
	_ = c
	return 0, Dbus_Error.Unsupported
}

