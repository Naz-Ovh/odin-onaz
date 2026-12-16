# onaz:net/sftp

Pure-Odin, sans-I/O SFTP version 3 client and server protocol engine.
The core turns SSH channel payload bytes into SFTP packets and back. It
owns no sockets, threads, clocks or files, so the same code runs over a
blocking channel driver, a `net/loop` async channel, or a recorded byte
stream.

## Layout

| File | Responsibility |
| --- | --- |
| `wire.odin` | SFTP v3 constants, types, packet framing, strict big-endian reader/writer, `Attrs`, `Name_Iter`. |
| `client.odin` | Pipelined `Client` with generational slot table, all v3 request writers, all `@openssh.com` extension writers, `Transfer_Scheduler`. |
| `server.odin` | Sans-I/O `Server` request parser and reply writers (`server_write_*`). |
| `fs_server.odin`, `fs_path.odin`, `fs_ext.odin` | Optional portable `core:os` file-backed server adapter with positional `read_at`/`write_at`, generational handle table and optional sandbox root. |
| `sftp_test.odin`, `sftp_fs_test.odin` | In-memory client/server round trips, 64-deep pipelined transfer, fs server operations, extension coverage, corrupt-packet and parser fuzzing. |

Protocol cores (`wire.odin`, `client.odin`, `server.odin`) import no
`core:net`, no `foreign` bindings and no OS packages. They can hand off
to any byte-stream channel, including `onaz:net/ssh` subsystems.

## Low-level API

The low tier is caller-buffer driven and allocates only at
`client_init`/`fs_server_init` time:

- `client_write_init(c, send_buf)` writes `SSH_FXP_INIT` and enters the
  awaiting-version state.
- `client_feed(c, recv_buf)` consumes one complete server packet and
  returns a `Reply_Event`. Every slice/string in the event is borrowed
  from `recv_buf` and stays valid until the next feed call.
- Request writers (`write_open`, `write_read`, `write_write`, the stat,
  directory, rename and symlink family, plus every `@openssh.com`
  extension) write one complete packet straight into `send_buf` and
  return `(written, request_id, err)`.
- `server_feed(s, recv_buf, send_buf)` parses one client packet. The
  `SSH_FXP_INIT` handshake is answered automatically with a
  `SSH_FXP_VERSION` packet in `send_buf`; every other packet returns a
  `Server_Request` whose strings, handles, data and extension payload
  borrow `recv_buf`.
- Reply builders (`server_write_status`, `server_write_handle`,
  `server_write_data`, `server_write_attrs`, `server_write_name_single`,
  `server_write_names_begin`/`entry`/`end`, `server_write_limits`,
  `server_write_extended_reply`) write directly into `send_buf`.

Supported extensions: `posix-rename`, `statvfs`, `fstatvfs`,
`hardlink`, `fsync`, `lsetstat`, `limits`, `expand-path`,
`copy-data`, `home-directory` and `users-groups-by-id`.

## O(1) slot pipeline design

The client owns one preallocated `Request_Slot` array sized by
`pipeline_depth` at `client_init`, plus a preallocated free-index stack.

- Reserving a request pops a slot index in O(1), bumps that slot's
  16-bit generation (skipping zero), stores `user_tag`, and encodes the
  request ID as `id = (generation << 16) | slot_index`.
- A reply is matched by indexing `slots[id & 0xFFFF]` directly and
  checking that the slot is in use and its generation equals `id >> 16`.
  No linear scan or hash table is needed.
- Closed slots return to the free stack. An old or stale ID fails the
  generation check and reports `Error.Unknown_Request_Id`.
- Every writer and every `client_feed` call performs zero heap
  allocation. `user_tag` rides in the slot so events carry caller
  metadata without copying buffers.
- `Transfer_Scheduler` starts with one in-flight request and grows its
  window by one per reply up to `pipeline_depth`, matching OpenSSH's
  slow-start transfer ramp without allocating.

All length fields (packet length, string/handle lengths, name counts,
attribute flags and extension lists) are bounds checked before slicing or
looping, and packet lengths are capped by `max_packet_size`.
`MAX_PACKET_SIZE` is the hard ceiling (`256 KiB`).

## Portable file server adapter

`fs_server_init` configures an optional sandbox directory. When
`root_dir` is set, client paths are interpreted as virtual paths under
that root; `..` that would escape the root is rejected with
`Permission_Denied`. File I/O uses positional `os.read_at` and
`os.write_at`, never `lseek` followed by a write. Handles encode

`(slot_index: u32, generation: u32)` and are looked up through a
generational table, so a closed handle cannot be reused by a newer open.

`fs_server.odin` is split with `fs_path.odin` (path normalization,
attribute conversion, handle helpers) and `fs_ext.odin` (extension
handlers) to stay within the package line cap. The adapter is optional;
applications can implement their own storage handlers against the
`Server_Request` / `server_write_*` API.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| `odin check` (vet flags) | pass 2026-12-17 | pass 2026-12-17 | pass 2026-12-17 | host check plus `-target:windows_amd64` and `-target:darwin_arm64` checks |
| Unit tests | pass 2026-12-17 | not run | not run | 4 tests: init/extensions/scheduler, 64-deep pipelined upload+download, fs server v3+extensions, corrupt packets/fuzz |
| Fuzz: packet parser | pass 2026-12-17 | n/a | n/a | deterministic in-test loop: 2000 raw + 1500 framed random inputs to both client and server parsers, zero panics |
| Interop: OpenSSH `sftp-server` | not run | not run | not run | `/usr/lib/openssh/sftp-server` is not installed on this host |
| Benchmark vs OpenSSH sftp | not run | not run | not run | not yet measured |
