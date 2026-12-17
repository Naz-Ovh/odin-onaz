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
| `driver_ssh.odin` | Blocking SSH subsystem driver: `SSH_Session` client pump over `onaz:net/ssh` channel with reusable buffers, `limits@openssh.com` discovery and `ssh_serve_fs` server loop. |
| `transfer.odin` | High-tier pipelined `upload_file`, `download_file` with resume, `upload_dir_recursive` and `download_dir_recursive`, built only on the public low tier. |
| `sftp_test.odin`, `sftp_fs_test.odin`, `driver_ssh_test.odin` | In-memory round trips, fs server operations, fuzzing, and loopback TCP SFTP-over-SSH upload/download/resume/recursive tests. |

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

## SSH subsystem driver

`driver_ssh.odin` connects the sans-I/O core to an accepted or dialed
`onaz:net/ssh` `Conn`:

- `SSH_Session` owns `conn`, `ch`, `client`, reusable `recv_buf`
  and `send_buf`, and negotiated `limits`. `ssh_session_open` opens an
  SSH session channel, requests subsystem `"sftp"`, runs
  `SSH_FXP_INIT`/`VERSION` and queries `limits@openssh.com` when the
  server advertises it. `ssh_session_close` closes the channel and frees
  all memory.
- The channel is treated as a byte stream: incoming channel data is
  accumulated into the receive buffer and window-adjusted as consumed;
  outgoing packets are chunked by the remote window and maximum packet
  size with no per-packet heap allocation.
- Low tier: `session_send_bytes` and `session_flush_send` push bytes,
  `session_pump_once` returns one `Reply_Event` whose slices borrow the
  session receive buffer until the next call, and synchronous wrappers
  cover `session_open_file`, `session_opendir`,
  `session_close_handle`, `session_stat`, `session_lstat`,
  `session_mkdir`, `session_rmdir`, `session_remove`,
  `session_rename`, `session_readdir` and `session_realpath`.
- Server: `ssh_serve_fs(conn, ch, fs)` serves the SFTP subsystem on an
  accepted channel using `FS_Server` until EOF or channel close.
- Pipelined callers write requests with `write_*` into `s.send_buf`,
  call `session_flush_send`, and drain replies with `session_pump_once`.
  The driver is synchronous over one channel and connection.

## High-tier transfers

`transfer.odin` implements the convenience tier on the public low tier
with pipelined in-flight requests sized by `Transfer_Options`:

- `upload_file(s, local_path, remote_path, opts, allocator)` opens
  `remote_path` with truncate/create and pipelines positional `write`
  requests, reusing one read buffer.
- `download_file(s, remote_path, local_path, opts, allocator)` stats and
  reads `remote_path` with pipelined requests and positional
  `write_at`. With `opts.resume = true`, it starts at the existing local
  file size, requires remote size >= local size (returns
  `Invalid_State` otherwise), appends the remainder and reports
  `resumed_offset` in `Transfer_Stats`.
- `upload_dir_recursive` and `download_dir_recursive` walk nested
  directories, creating remote/local directories as needed and summing
  stats across files. Local symlinks and special files are skipped.
- `Transfer_Options` defaults to the client block size and pipeline
  depth; `block_size` is clamped to negotiated server read/write limits
  and packet capacity. `Transfer_Scheduler` ramps the in-flight window
  for both directions.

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
| Unit tests | pass 2026-12-17 | not run | not run | 7 tests: init/extensions/scheduler, 64-deep pipelined upload+download, fs server v3+extensions, corrupt packets/fuzz, loopback TCP SFTP-over-SSH 512 KiB upload+download, resume download, nested recursive upload+download |
| SFTP-over-SSH loopback | pass 2026-12-17 | not run | not run | real `onaz:net/ssh` server thread + `ssh_serve_fs` + `SSH_Session`; byte-for-byte checks, resume offset, nested tree, clean shutdown with memory tracking |
| Fuzz: packet parser | pass 2026-12-17 | n/a | n/a | deterministic in-test loop: 2000 raw + 1500 framed random inputs to both client and server parsers, zero panics |
| Interop: OpenSSH `sftp-server` | not run | not run | not run | `/usr/lib/openssh/sftp-server` is not installed on this host |
| Benchmark vs OpenSSH sftp | not run | not run | not run | not yet measured |
