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