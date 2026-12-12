#+build !linux
package wayland

import "base:runtime"

// Display sync request opcode.
DISPLAY_SYNC :: 0
// Display registry request opcode.
DISPLAY_GET_REGISTRY :: 1
// Registry bind request opcode.
REGISTRY_BIND :: 0
// Registry global event opcode.
REGISTRY_GLOBAL :: 0
// Registry global removal event opcode.
REGISTRY_GLOBAL_REMOVE :: 1
// Callback completion event opcode.
CALLBACK_DONE :: 0

// A protocol or allocation error. (Wire types live in portable wire.odin.)
Error :: union #shared_nil {
	Wayland_Error,
	runtime.Allocator_Error,
}
// A zero connection is closed.
Connection :: struct {
	fd:      i32,
	open:    bool,
	next_id: u32,
}
// Registry global advertisement.
Global :: struct {
	name:      u32,
	interface: string,
	version:   u32,
}

// connect always fails on this platform.
@(require_results)
connect :: proc(c: ^Connection, allocator := context.allocator) -> (err: Error) {
	_ = allocator
	c^ = {}
	return Wayland_Error.No_Display
}

// connect_fd marks the stub connection closed.
connect_fd :: proc(c: ^Connection, fd: i32, allocator := context.allocator) {
	_ = allocator
	c^ = {}
	c.fd = fd
}

// close resets the stub connection.
close :: proc(c: ^Connection) {
	c^ = {}
}

// new_id always fails on this platform.
@(require_results)
new_id :: proc(c: ^Connection) -> (u32, Error) {
	_ = c
	return 0, Wayland_Error.No_Display
}

// send always fails on this platform.
@(require_results)
send :: proc(c: ^Connection, m: ^Message) -> Error {
	_ = c
	_ = m
	return Wayland_Error.No_Display
}

// flush always fails on this platform.
@(require_results)
flush :: proc(c: ^Connection) -> Error {
	_ = c
	return Wayland_Error.No_Display
}

// read_events always fails on this platform.
@(require_results)
read_events :: proc(c: ^Connection) -> (received: int, err: Error) {
	_ = c
	return 0, Wayland_Error.No_Display
}

// wait_readable always fails on this platform.
@(require_results)
wait_readable :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	_ = c
	_ = timeout_ms
	return Wayland_Error.No_Display
}

// take_fd always fails on this platform.
@(require_results)
take_fd :: proc(c: ^Connection) -> (i32, Error) {
	_ = c
	return -1, Wayland_Error.No_Display
}

// next_event always reports no event on this platform.
@(require_results)
next_event :: proc(c: ^Connection) -> (ev: Event, ok: bool, err: Error) {
	_ = c
	return {}, false, nil
}

// error_message is empty on this platform.
@(require_results)
error_message :: proc(c: ^Connection) -> string {
	_ = c
	return ""
}

// get_registry always fails on this platform.
@(require_results)
get_registry :: proc(c: ^Connection) -> (registry: u32, err: Error) {
	_ = c
	return 0, Wayland_Error.No_Display
}

// sync always fails on this platform.
@(require_results)
sync :: proc(c: ^Connection) -> (callback: u32, err: Error) {
	_ = c
	return 0, Wayland_Error.No_Display
}

// bind always fails on this platform.
@(require_results)
bind :: proc(c: ^Connection, registry: u32, name: u32, interface: string, version: u32) -> (id: u32, err: Error) {
	_ = c
	_ = registry
	_ = name
	_ = interface
	_ = version
	return 0, Wayland_Error.No_Display
}

// read_global always fails on this platform.
@(require_results)
read_global :: proc(ev: ^Event) -> (g: Global, err: Wayland_Error) {
	_ = ev
	return {}, .Malformed
}
