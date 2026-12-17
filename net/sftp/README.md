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
| `driver_loop.odin` | Async `onaz:net/loop` driver: `Async_Client` client pump and `Async_Server_Bridge` server pump driven by `ssh.Async_Session` channel callbacks. |
| `transfer.odin` | High-tier pipelined `upload_file`, `download_file` with resume, `upload_dir_recursive` and `download_dir_recursive`, built only on the public low tier. |
| `sftp_test.odin`, `sftp_fs_test.odin`, `driver_ssh_test.odin`, `driver_loop_test.odin` | In-memory round trips, fs server operations, fuzzing and corpus replay, loopback TCP SFTP-over-SSH blocking and async `net/loop` upload/download/resume/recursive tests. |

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


## Async net/loop driver

`driver_loop.odin` runs SFTP directly inside `ssh.Async_Session`
channel callbacks on a caller-owned `onaz:net/loop`. It performs no
blocking I/O, takes no locks and allocates only at init time; the normal
packet path allocates nothing.

- `Async_Client` owns `Client`, reusable receive/send buffers and a
  bounded byte queue allocated at `async_client_init`. The caller opens a
  session channel, calls `async_client_attach_channel`, and lets
  `async_client_on_channel_event` see `Open_Confirm`, `Data`,
  `Window_Adjust`, `EOF` and `Close` events. `Open_Confirm` records the
  remote channel id; `async_client_send_init` sends the `subsystem` request
  and `SSH_FXP_INIT`. Low-tier `write_*` calls write one packet into
  `send_buf`; `async_client_flush(a, written)` appends it to the queue and
  sends only what the SSH channel window allows. Queued bytes drain on later
  `Window_Adjust` events. `on_ready` fires after `SSH_FXP_VERSION`,
  `on_reply` receives each `Reply_Event` (slices borrow the receive buffer
  until the next event), and `on_error`/`on_close` report failure or close.
- `Async_Server_Bridge` owns a `Server` and borrows an `FS_Server` plus a
  session channel. `async_server_bridge_init` allocates its reusable buffers;
  `async_server_bridge_on_channel_event` consumes `Data` and `Window_Adjust`
  events, calls `server_feed` and `fs_server_handle`, and queues replies behind
  the same window-aware send path.
- `driver_loop_test.odin` drives real `ssh.Async_Server` and
  `ssh.Async_Session` on one loop and runs 64-deep pipelined upload and
  download with zero per-packet allocations and clean tracked-memory teardown.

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


## Benchmarks

Measured 2026-12-17 on Linux x86_64, Intel Core i3-10100 @ 3.60 GHz,
Odin `dev-2026-12-nightly:709b1cf`, `-o:speed`, via:

```sh
odin run tools/bench_sftp -collection:onaz=. -o:speed
```

The loopback peer uses `ssh.Async_Server`, `ssh.Async_Session` and
`Async_Client` on one `net/loop`, with 64 requests in flight, 32 KiB SFTP
blocks and a 2 MiB SSH channel window. `VmHWM` is read from
`/proc/self/status` after resetting the high-water mark before each workload;
client, server, file server and the 8 MiB source buffer live in the same
process. Raw core rows encode 16,384 `Data` replies and decode 16,384
`Write` requests (32 KiB payload each, 512 MiB counted bytes).

| Workload | Bytes | Wall ms | MB/s | CPU ms | VmHWM KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Large upload 8 MiB (64 deep) | 8,388,608 | 25.14 | 333.72 | 25.14 | 12764 |
| Large download 8 MiB (64 deep) | 8,388,608 | 28.43 | 295.10 | 28.43 | 12860 |
| Small upload 500x4 KiB (64 deep) | 2,048,000 | 22.82 | 89.73 | 22.83 | 12892 |
| Small download 500x4 KiB (64 deep) | 2,048,000 | 22.90 | 89.42 | 22.90 | 12900 |
| Raw encode Data 32 KiB | 536,870,912 | 12.23 | 43896.76 | 12.23 | 12900 |
| Raw decode Write 32 KiB | 536,870,912 | 0.54 | 989766.11 | 0.54 | 12936 |

The benchmark creates a temporary directory and removes it with `defer` on
every exit path. OpenSSH `sftp` comparison is still not run because
`/usr/lib/openssh/sftp-server` is not installed on this host.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| `odin check` (vet flags) | pass 2026-12-17 | pass 2026-12-17 | pass 2026-12-17 | host check plus `-target:windows_amd64` and `-target:darwin_arm64` checks |
| Unit tests | pass 2026-12-17 | not run | not run | 9 tests: init/extensions/scheduler, 64-deep pipelined upload+download, fs server v3+extensions, corrupt packets/fuzz, loopback TCP SFTP-over-SSH 512 KiB upload+download, resume download, nested recursive upload+download, async net/loop pipeline, fuzz corpus replay |
| SFTP-over-SSH loopback | pass 2026-12-17 | not run | not run | real `onaz:net/ssh` server thread + `ssh_serve_fs` + `SSH_Session`; byte-for-byte checks, resume offset, nested tree, clean shutdown with memory tracking |
| Async net/loop SFTP loopback | pass 2026-12-17 | not run | not run | `ssh.Async_Server` + `Async_Session` + `Async_Client` + `Async_Server_Bridge`; 64-deep upload+download, zero per-packet allocations tracked, clean memory teardown |
| Fuzz: packet parser | pass 2026-12-17 | n/a | n/a | deterministic 100,000-packet campaign (50,000 raw + 50,000 framed) to both client and server parsers, zero panics/hangs/leaks; 23 seeds in `testdata/fuzz` (498 B) replayed in unit tests |
| Interop: OpenSSH `sftp-server` | not run | not run | not run | `/usr/lib/openssh/sftp-server` is not installed on this host |
| Benchmark vs OpenSSH sftp | not run | not run | not run | OpenSSH `sftp-server` not installed; own loopback benchmark measured 2026-12-17 (see Benchmarks) |
