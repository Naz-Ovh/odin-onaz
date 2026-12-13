# onaz:platform/linux/dbus

Pure-Odin D-Bus wire protocol and session-bus connection (no libdbus).
The wire codec is ported from the Rust tray's own `dbus_wire.rs`; the
connection flow (address parse, AUTH EXTERNAL, Hello, AddMatch) mirrors
`crates/fdm-tray/src/tray/linux.rs`.

Import as `import "onaz:platform/linux/dbus"` with `-collection:onaz=packages`.

## API

- `wire.odin` (portable, little-endian only): `Writer` (`w_u8/i32/u32/
  bool/string/signature/variant/array/struct/bytes_array`), `Reader`
  (`r_u8/i32/u32/bool/string/signature`, `*_array`, `skip_variant`),
  `encode_message(Header, body)`, `decode_message(buf) ->
  (Message, consumed, Decode_Status)` with Incomplete vs Invalid.
- `connection_linux.odin`: `Connection` (zero value closed, fixed
  buffers, message queue with pooled string/body copies),
  `connect` (parses `DBUS_SESSION_BUS_ADDRESS` `unix:path=` /
  `unix:abstract=`, XDG_RUNTIME_DIR fallback), `auth_and_hello`
  (EXTERNAL auth + Hello within a timeout budget), `send_call`,
  `flush`, `wait_readable`, `poll_read`, `next_message`, `fd`, `close`.
  Errors are `Dbus_Error` values in the `Error` union; nothing prints.
- `connection_stub.odin` (`#+build !linux`): same API, every operation
  fails with `Dbus_Error.Unsupported`. The portable wire codec works
  on all platforms.

Drain the queue fully after each `poll_read` (pooled copies wrap).