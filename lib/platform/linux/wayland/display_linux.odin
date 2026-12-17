// Adapted from opaste (clipboard-manager/src/wayland/display_linux.odin); see README.md.
package wayland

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
// Registry global advertisement; its interface view expires on the next read.
Global :: struct {
	name:      u32,
	interface: string,
	version:   u32,
}
// Queues a registry request.
@(require_results)
get_registry :: proc(c: ^Connection) -> (registry: u32, err: Error) {
	registry = new_id(c) or_return
	m: Message
	message_begin(&m, DISPLAY_ID, DISPLAY_GET_REGISTRY)
	put_new_id(&m, registry)
	err = send(c, &m)
	return
}
// Queues a synchronization request.
@(require_results)
sync :: proc(c: ^Connection) -> (callback: u32, err: Error) {
	callback = new_id(c) or_return
	m: Message
	message_begin(&m, DISPLAY_ID, DISPLAY_SYNC)
	put_new_id(&m, callback)
	err = send(c, &m)
	return
}
// Queues a registry bind request.
@(require_results)
bind :: proc(
	c: ^Connection,
	registry: u32,
	name: u32,
	interface: string,
	version: u32,
) -> (
	id: u32,
	err: Error,
) {
	id = new_id(c) or_return
	m: Message
	message_begin(&m, registry, REGISTRY_BIND)
	put_uint(&m, name)
	put_string(&m, interface)
	put_uint(&m, version)
	put_new_id(&m, id)
	err = send(c, &m)
	return
}
// Decodes a registry global event.
@(require_results)
read_global :: proc(ev: ^Event) -> (g: Global, err: Wayland_Error) {
	g.name = read_uint(&ev.args) or_return
	g.interface = read_string(&ev.args) or_return
	g.version = read_uint(&ev.args) or_return
	return
}
