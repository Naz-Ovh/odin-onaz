# onaz:platform/linux/dbus

Pure-Odin D-Bus wire protocol and bus connection (no libdbus), plus a
general client/server layer. The wire codec is ported from the Rust
tray's own `dbus_wire.rs`; the connection flow (address parse, AUTH
EXTERNAL, Hello) mirrors `crates/fdm-tray/src/tray/linux.rs`.

Import as `import "onaz:platform/linux/dbus"` with `-collection:onaz=packages`.

## API

- `wire.odin` (portable, little-endian only): `Writer` (`w_u8/i32/u32/
  bool/string/signature/variant/array/struct/bytes_array`), `Reader`
  (`r_u8/i32/u32/bool/string/signature`, `*_array`, `skip_variant`),
  `encode_message(Header, body)`, `decode_message(buf) ->
  (Message, consumed, Decode_Status)` with Incomplete vs Invalid.
  Oversized fields/bodies and malformed headers are Invalid.
- `wire_types.odin` + `wire_value.odin` (portable): remaining
  primitives (`w_i16/u16/i64/u64/f64/unix_fd`, matching `r_*`),
  `w_array_begin/w_array_end`, signature validation
  (`valid_signature`, `valid_complete_type`, bounded at 32 deep),
  and the owned `Value` tree with `read_value`/`write_value` for
  every type (arrays, dicts `a{..}`, structs, variants), plus
  `value_clone`/`value_free` (free only Values from read/clone,
  with the same allocator).
- `connection_linux.odin`: `Connection` (zero value closed, fixed
  buffers, queue with pooled copies), `connect` (session bus),
  `auth_and_hello`, `send_call`, `flush`, `wait_readable`,
  `poll_read`, `next_message`, `fd`, `close`.
- `client_linux.odin`: `call_method`/`wait_reply` (serial-matched
  replies; errors map to `Reply{is_error, error_name, error_text}`),
  `send_message`/`send_signal`/`reply_to`/`send_error_reply`,
  `Match_Rule` + `match_rule_string` + `add_match`/`add_match_rule`/
  `remove_match`, `request_name`/`release_name`,
  `connect_system`/`connect_to` (full bus address),
  `connection_from_fd` (adopt a connected socket, e.g. socketpair).
- `server_linux.odin`: `register_object` (path+interface, method
  handler, introspection method list), `register_property`
  (deep-cloned values), `org.freedesktop.DBus.Properties`
  Get/GetAll/Set with `PropertiesChanged` emission
  (`notify_property_changed`), Introspectable XML, Unknown*
  error replies, `set_signal_handler`, `dispatch_pending`/
  `poll_dispatch` routing (signals to the handler, calls to the
  server, everything else stashed for `next_message`).
- `connection_stub.odin` (`#+build !linux`): same API, operations
  fail with `Dbus_Error.Unsupported`. The portable wire codec works
  on all platforms.

Drain the queue fully after each `poll_read` (pooled copies wrap).
Live session-bus coverage is opt-in: `-define:DBUS_LIVE_TESTS=true`.
