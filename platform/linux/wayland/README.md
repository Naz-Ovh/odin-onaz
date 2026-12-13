# onaz:platform/linux/wayland

Pure-Odin Wayland client wire protocol plus a Linux socket connection.
Adapted from opaste (`clipboard-manager/src/wayland/`); each file carries
an "adapted from opaste" header. No libwayland linking: messages are
built and parsed directly on a Unix socket.

Import as `import "onaz:platform/linux/wayland"` with `-collection:onaz=packages`.

## API

- `wire.odin` (portable): `Message` builder (`message_begin`, `put_uint/
  int/object/new_id/string/array/fd`, `message_finish`), `Event` +
  `Arg_Reader` (`read_uint/int/object/new_id/string/array`),
  `decode_header`. Bounds-checked; malformed input is `Wayland_Error`.
- `connection_linux.odin`: `Connection` (zero value closed), `connect`
  (from `WAYLAND_DISPLAY`/`XDG_RUNTIME_DIR`), `read_events`,
  `next_event`, `wait_readable`, `take_fd`, `flush`, `new_id`, `close`.
  Errors are values: `Error` unions the wire, `linux.Errno`, and
  allocator errors.
- `display_linux.odin`: registry helpers `get_registry`, `sync`, `bind`,
  `read_global`.
- `data_device.odin` (portable): `wl_data_device*` request/event
  opcodes (A3 clipboard/drag-and-drop wire facts).
- `popup.odin` (portable): `xdg_positioner`/`xdg_popup` request,
  event and enum values (A4 popup wire facts).

On non-Linux targets `connection_stub.odin` fails cleanly with
`Wayland_Error.No_Display`; the portable wire codec still works.

## Example

```odin
import "onaz:platform/linux/wayland"

conn: wayland.Connection
if err := wayland.connect(&conn); err != nil {
	return err
}
defer wayland.close(&conn)
registry := wayland.get_registry(&conn) or_return
_ = registry
```