// Async net/loop SFTP loopback test: Async_Server + Async_Session +
// Async_Client + Async_Server_Bridge, 64-deep pipelined upload and download.
package sftp

import "core:mem"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import nloop "onaz:net/loop"
import "onaz:net/ssh"

@(private)
T31_Server_State :: struct {
	fs:           FS_Server,
	bridge:       Async_Server_Bridge,
	bridge_ready: bool,
	channel:      ssh.Channel_Handle,
	allocator:    mem.Allocator,
	kex:          int,
	auth:         int,
	requests:     int,
	closed:       int,
	errors:       int,
	last_error:   ssh.Error,
}

@(private)
T31_Client_State :: struct {
	ac:             Async_Client,
	session:        ssh.Async_Session,
	session_errors: int,
	handle:         ssh.Channel_Handle,
	kex:            int,
	auth:           int,
	authenticated:  bool,
	open_confirmed: bool,
	ready:          bool,
	closed:         int,
	errors:         int,
	last_error:     Error,
	replies:        int,
	status_ok:      int,
	data_count:     int,
	data_bytes:     int,
	verify_errors:  int,
	handle_count:   int,
	handle_lens:    [4]int,
	handles:        [4][16]byte,
	src:            []byte,
}

@(private)
T31_Wait_Kind :: enum u8 {
	Kex,
	Auth,
	Open,
	Ready,
	Status,
	Data,
	Handles,
	Server_Closed,
}

@(private)
T31_Wait :: struct {
	cs:   ^T31_Client_State,
	ss:   ^T31_Server_State,
	kind: T31_Wait_Kind,
	want: int,
}

@(private)
t31_accept_host :: proc(key_blob: []u8, user_data: rawptr) -> bool {
	return true
}

@(private)
t31_check_password :: proc(user, password: []u8, user_data: rawptr) -> bool {
	return string(user) == "alice" && string(password) == "secret"
}

@(private)
t31_server_channel :: proc(s: ^ssh.Async_Session, ev: ssh.Channel_Event, ud: rawptr) {
	st := cast(^T31_Server_State)ud
	switch ev.kind {
	case .Request:
		st.requests += 1
		if string(ev.request_type) == "subsystem" && !st.bridge_ready {
			r: ssh.Wire_Reader
			ssh.reader_init(&r, ev.request_data)
			name, nerr := ssh.reader_string(&r)
			if nerr != ssh.Error.None || string(name) != "sftp" {
				st.errors += 1
				return
			}
			berr := async_server_bridge_init(&st.bridge, s, ev.handle, &st.fs, st.allocator)
			if berr != .None {
				st.errors += 1
				return
			}
			st.bridge_ready = true
			st.channel = ev.handle
		}
	case .Data, .Window_Adjust:
		if st.bridge_ready && ev.handle == st.channel {
			async_server_bridge_on_channel_event(&st.bridge, ev)
			if st.bridge.failed && st.errors == 0 {
				st.errors += 1
			}
		}
	case .Close, .EOF:
		st.closed += 1
	case .None, .Open_Request, .Open_Confirm, .Open_Failure, .Extended_Data,
	     .Request_Success, .Request_Failure:
	}
}

@(private)
t31_server_kex :: proc(s: ^ssh.Async_Session, ud: rawptr) {
	(cast(^T31_Server_State)ud).kex += 1
}

@(private)
t31_server_auth :: proc(s: ^ssh.Async_Session, user: string, ud: rawptr) {
	(cast(^T31_Server_State)ud).auth += 1
}

@(private)
t31_server_error :: proc(s: ^ssh.Async_Session, err: ssh.Error, ud: rawptr) {
	st := cast(^T31_Server_State)ud
	st.errors += 1
	st.last_error = err
}

@(private)
t31_server_close :: proc(s: ^ssh.Async_Session, ud: rawptr) {
	(cast(^T31_Server_State)ud).closed += 1
}

@(private)
t31_server_callbacks :: proc(st: ^T31_Server_State) -> ssh.Async_Callbacks {
	return ssh.Async_Callbacks{
		on_kex_complete  = t31_server_kex,
		on_authenticated = t31_server_auth,
		on_channel_event = t31_server_channel,
		on_error         = t31_server_error,
		on_close         = t31_server_close,
		user_data        = st,
	}
}

@(private)
t31_client_ready :: proc(a: ^Async_Client, ud: rawptr) {
	(cast(^T31_Client_State)ud).ready = true
}

@(private)
t31_client_reply :: proc(a: ^Async_Client, ev: Reply_Event, ud: rawptr) {
	st := cast(^T31_Client_State)ud
	st.replies += 1
	switch ev.kind {
	case .Handle:
		tag := int(ev.user_tag)
		if tag < 0 || tag >= len(st.handles) || len(ev.handle) > len(st.handles[tag]) {
			st.verify_errors += 1
			return
		}
		copy(st.handles[tag][:], ev.handle)
		st.handle_lens[tag] = len(ev.handle)
		st.handle_count += 1
	case .Status:
		if ev.status == .OK {
			st.status_ok += 1
		} else {
			st.verify_errors += 1
		}
	case .Data:
		st.data_count += 1
		st.data_bytes += len(ev.data)
		off := int(ev.user_tag)
		if off < 0 || off > len(st.src) || len(ev.data) > len(st.src) - off ||
		   !bytes_equal(ev.data, st.src[off:off + len(ev.data)]) {
			st.verify_errors += 1
		}
	case .Init, .Version, .Open, .Close, .Read, .Write, .Lstat, .Fstat,
	     .Setstat, .Fsetstat, .Opendir, .Readdir, .Remove, .Mkdir, .Rmdir,
	     .Realpath, .Stat, .Rename, .Readlink, .Symlink, .Extended, .Extended_Reply,
	     .Name, .Attrs:
	}
}

@(private)
t31_client_error :: proc(a: ^Async_Client, err: Error, ud: rawptr) {
	st := cast(^T31_Client_State)ud
	st.errors += 1
	st.last_error = err
}

@(private)
t31_client_close :: proc(a: ^Async_Client, ud: rawptr) {
	(cast(^T31_Client_State)ud).closed += 1
}

@(private)
t31_client_callbacks :: proc(st: ^T31_Client_State) -> Async_SFTP_Callbacks {
	return Async_SFTP_Callbacks{
		on_ready = t31_client_ready,
		on_reply = t31_client_reply,
		on_error = t31_client_error,
		on_close = t31_client_close,
		user_data = st,
	}
}

@(private)
t31_client_session_channel :: proc(s: ^ssh.Async_Session, ev: ssh.Channel_Event, ud: rawptr) {
	st := cast(^T31_Client_State)ud
	switch ev.kind {
	case .Open_Confirm:
		st.open_confirmed = true
		async_client_on_channel_event(&st.ac, ev)
	case .Data, .Window_Adjust, .Close, .EOF, .Extended_Data:
		async_client_on_channel_event(&st.ac, ev)
	case .None, .Open_Request, .Open_Failure, .Request, .Request_Success, .Request_Failure:
	}
}

@(private)
t31_client_session_kex :: proc(s: ^ssh.Async_Session, ud: rawptr) {
	(cast(^T31_Client_State)ud).kex += 1
}

@(private)
t31_client_session_auth :: proc(s: ^ssh.Async_Session, user: string, ud: rawptr) {
	st := cast(^T31_Client_State)ud
	st.auth += 1
	st.authenticated = true
}

@(private)
t31_client_session_error :: proc(s: ^ssh.Async_Session, err: ssh.Error, ud: rawptr) {
	(cast(^T31_Client_State)ud).session_errors += 1
}

@(private)
t31_client_session_close :: proc(s: ^ssh.Async_Session, ud: rawptr) {}

@(private)
t31_client_session_callbacks :: proc(st: ^T31_Client_State) -> ssh.Async_Callbacks {
	return ssh.Async_Callbacks{
		on_kex_complete  = t31_client_session_kex,
		on_authenticated = t31_client_session_auth,
		on_channel_event = t31_client_session_channel,
		on_error         = t31_client_session_error,
		on_close         = t31_client_session_close,
		user_data        = st,
	}
}

@(private)
t31_wait_satisfied :: proc(ud: rawptr) -> bool {
	w := cast(^T31_Wait)ud
	switch w.kind {
	case .Kex:
		return w.cs.kex >= w.want && w.ss.kex >= w.want
	case .Auth:
		return w.cs.authenticated && w.ss.auth >= 1
	case .Open:
		return w.cs.open_confirmed && w.cs.ac.have_remote_channel
	case .Ready:
		return w.cs.ready
	case .Status:
		return w.cs.status_ok >= w.want
	case .Data:
		return w.cs.data_count >= w.want
	case .Handles:
		return w.cs.handle_count >= w.want
	case .Server_Closed:
		return w.ss.closed >= w.want
	}
	return false
}

@(private)
t31_pump_wait :: proc(
	t: ^testing.T,
	l: ^nloop.Loop,
	cs: ^T31_Client_State,
	ss: ^T31_Server_State,
	wait: T31_Wait,
	label: string,
) {
	start := time.tick_now()
	w := wait
	for !t31_wait_satisfied(&w) {
		if cs.errors > 0 || cs.verify_errors > 0 || ss.errors > 0 || cs.ac.state == .Failed {
			testing.expectf(t, false, "async sftp %s failed: client=%v/%d server=%d", label, cs.last_error, cs.errors, ss.errors)
			return
		}
		if time.tick_diff(start, time.tick_now()) >= 5000 * time.Millisecond {
			testing.expectf(t, false, "async sftp %s timed out", label)
			return
		}
		if err := nloop.loop_run_once(l, 10); err != .None {
			testing.expectf(t, false, "loop_run_once failed: %v", err)
			return
		}
	}
}

@(private)
t31_issue_open :: proc(t: ^testing.T, cs: ^T31_Client_State, path: string, flags: Open_Flags, tag: u64) {
	written, _, werr := write_open(&cs.ac.client, cs.ac.send_buf, path, flags, Attrs{}, tag)
	testing.expect_value(t, werr, Error.None)
	if werr != .None {
		return
	}
	ferr := async_client_flush(&cs.ac, written)
	testing.expect_value(t, ferr, Error.None)
}

@(private)
t31_upload_pipeline :: proc(t: ^testing.T, l: ^nloop.Loop, cs: ^T31_Client_State, ss: ^T31_Server_State, track: ^mem.Tracking_Allocator) {
	DEPTH :: 64
	BLOCK :: 4096
	CHUNKS :: 64
	t31_issue_open(t, cs, "/pipe.bin", {.Write, .Creat, .Trunc}, 0)
	wait_open := T31_Wait{cs = cs, ss = ss, kind = .Handles, want = cs.handle_count + 1}
	t31_pump_wait(t, l, cs, ss, wait_open, "upload open")
	if cs.handle_lens[0] <= 0 || cs.verify_errors > 0 {
		return
	}
	handle := cs.handles[0][:cs.handle_lens[0]]
	alloc_before := track.current_memory_allocated
	base_status := cs.status_ok
	sent := 0
	completed := 0
	for completed < CHUNKS {
		for sent < CHUNKS && sent - completed < DEPTH {
			off := sent * BLOCK
			written, _, werr := write_write(
				&cs.ac.client,
				cs.ac.send_buf,
				handle,
				u64(off),
				cs.src[off:off + BLOCK],
				u64(off),
			)
			testing.expect_value(t, werr, Error.None)
			if werr != .None {
				return
			}
			if ferr := async_client_flush(&cs.ac, written); ferr != .None {
				testing.expect_value(t, ferr, Error.None)
				return
			}
			sent += 1
		}
		wait := T31_Wait{cs = cs, ss = ss, kind = .Status, want = base_status + completed + 1}
		t31_pump_wait(t, l, cs, ss, wait, "upload write status")
		if cs.errors > 0 || cs.verify_errors > 0 {
			return
		}
		completed = cs.status_ok - base_status
	}
	testing.expect_value(t, cs.status_ok - base_status, CHUNKS)
	testing.expect_value(t, track.current_memory_allocated, alloc_before)
	before_close := cs.status_ok
	written, _, werr := write_close(&cs.ac.client, cs.ac.send_buf, handle, 0)
	testing.expect_value(t, werr, Error.None)
	if werr == .None {
		testing.expect_value(t, async_client_flush(&cs.ac, written), Error.None)
	}
	wait_close := T31_Wait{cs = cs, ss = ss, kind = .Status, want = before_close + 1}
	t31_pump_wait(t, l, cs, ss, wait_close, "upload close")
}

@(private)
t31_download_pipeline :: proc(t: ^testing.T, l: ^nloop.Loop, cs: ^T31_Client_State, ss: ^T31_Server_State, track: ^mem.Tracking_Allocator) {
	DEPTH :: 64
	BLOCK :: 4096
	CHUNKS :: 64
	before_handles := cs.handle_count
	t31_issue_open(t, cs, "/pipe.bin", {.Read}, 1)
	wait_open := T31_Wait{cs = cs, ss = ss, kind = .Handles, want = before_handles + 1}
	t31_pump_wait(t, l, cs, ss, wait_open, "download open")
	if cs.handle_lens[1] <= 0 || cs.verify_errors > 0 {
		return
	}
	handle := cs.handles[1][:cs.handle_lens[1]]
	alloc_before := track.current_memory_allocated
	base_data := cs.data_count
	sent := 0
	completed := 0
	for completed < CHUNKS {
		for sent < CHUNKS && sent - completed < DEPTH {
			off := sent * BLOCK
			written, _, werr := write_read(
				&cs.ac.client,
				cs.ac.send_buf,
				handle,
				u64(off),
				u32(BLOCK),
				u64(off),
			)
			testing.expect_value(t, werr, Error.None)
			if werr != .None {
				return
			}
			if ferr := async_client_flush(&cs.ac, written); ferr != .None {
				testing.expect_value(t, ferr, Error.None)
				return
			}
			sent += 1
		}
		wait := T31_Wait{cs = cs, ss = ss, kind = .Data, want = base_data + completed + 1}
		t31_pump_wait(t, l, cs, ss, wait, "download data")
		if cs.errors > 0 || cs.verify_errors > 0 {
			return
		}
		completed = cs.data_count - base_data
	}
	testing.expect_value(t, cs.data_count - base_data, CHUNKS)
	testing.expect_value(t, cs.data_bytes, CHUNKS * BLOCK)
	testing.expect_value(t, track.current_memory_allocated, alloc_before)
	before_close := cs.status_ok
	written, _, werr := write_close(&cs.ac.client, cs.ac.send_buf, handle, 0)
	testing.expect_value(t, werr, Error.None)
	if werr == .None {
		testing.expect_value(t, async_client_flush(&cs.ac, written), Error.None)
	}
	wait_close := T31_Wait{cs = cs, ss = ss, kind = .Status, want = before_close + 1}
	t31_pump_wait(t, l, cs, ss, wait_close, "download close")
}

@(private)
t31_open_and_transfer :: proc(
	t: ^testing.T,
	l: ^nloop.Loop,
	cs: ^T31_Client_State,
	ss: ^T31_Server_State,
	track: ^mem.Tracking_Allocator,
	alloc: mem.Allocator,
) -> bool {
	h, oerr := ssh.async_session_open_session(&cs.session)
	testing.expect_value(t, oerr, ssh.Error.None)
	if oerr != ssh.Error.None {
		return false
	}
	cs.handle = h
	testing.expect_value(t, async_client_attach_channel(&cs.ac, &cs.session, h), Error.None)
	t31_pump_wait(t, l, cs, ss, T31_Wait{cs = cs, ss = ss, kind = .Open, want = 1}, "open")
	testing.expect_value(t, async_client_send_init(&cs.ac), Error.None)
	t31_pump_wait(t, l, cs, ss, T31_Wait{cs = cs, ss = ss, kind = .Ready, want = 1}, "version")
	testing.expect(t, cs.ready, "client ready")

	DEPTH :: 64
	BLOCK :: 4096
	source := make([]byte, DEPTH * BLOCK, alloc)
	if source == nil {
		return false
	}
	for i in 0 ..< DEPTH {
		fill_pattern(source[i * BLOCK:(i + 1) * BLOCK], u8(i))
	}
	cs.src = source
	defer delete(source, alloc)

	t31_upload_pipeline(t, l, cs, ss, track)
	t31_download_pipeline(t, l, cs, ss, track)
	testing.expect_value(t, cs.verify_errors, 0)
	testing.expect_value(t, cs.errors, 0)
	testing.expect_value(t, ss.errors, 0)
	ssh.async_session_close(&cs.session)
	t31_pump_wait(t, l, cs, ss, T31_Wait{cs = cs, ss = ss, kind = .Server_Closed, want = 1}, "server close")
	return cs.verify_errors == 0 && cs.errors == 0 && ss.errors == 0
}

@(test)
test_async_loop_sftp_pipeline :: proc(t: ^testing.T) {
	track := new(mem.Tracking_Allocator, context.allocator)
	mem.tracking_allocator_init(track, context.allocator)
	alloc := mem.tracking_allocator(track)
	l: nloop.Loop
	testing.expect_value(t, nloop.loop_init(&l, 64, 64, alloc), nloop.Error.None)
	defer {
		nloop.loop_destroy(&l)
		testing.expect_value(t, len(track.bad_free_array), 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		mem.tracking_allocator_destroy(track)
		free(track, context.allocator)
	}

	root, derr := os.make_directory_temp("", "onaz-sftp-loop-*", alloc)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer {
		_ = os.remove_all(root)
		delete(root, alloc)
	}
	host, herr := ssh.parse_openssh_private_key(transmute([]u8)string(T21_PEM_ED), nil, alloc)
	testing.expect_value(t, herr, ssh.Error.None)
	if herr != ssh.Error.None {
		return
	}
	defer ssh.private_key_destroy(&host)
	ss: T31_Server_State
	ss.allocator = alloc
	ferr := fs_server_init(&ss.fs, FS_Server_Config{root_dir = root}, alloc)
	testing.expect_value(t, ferr, Error.None)
	if ferr != .None {
		return
	}
	defer {
		async_server_bridge_destroy(&ss.bridge)
		fs_server_destroy(&ss.fs)
	}
	srv := new(ssh.Async_Server, alloc)
	if srv == nil {
		testing.expect(t, false, "server allocation")
		return
	}
	auth_cbs := ssh.Server_Auth_Callbacks{check_password = t31_check_password}
	chan_cfg := ssh.Channel_Config{max_channels = 8, initial_window = 24 * 1024, max_packet_size = 32 * 1024}
	srv_err := ssh.async_server_init(srv, &l, &host, auth_cbs, chan_cfg, t31_server_callbacks(&ss), 4, alloc)
	testing.expect_value(t, srv_err, ssh.Error.None)
	if srv_err != ssh.Error.None {
		free(srv, alloc)
		return
	}
	defer {
		ssh.async_server_destroy(srv)
		free(srv, alloc)
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	testing.expect_value(t, ssh.async_server_listen_tcp(srv, ep, false), ssh.Error.None)
	port, perr := ssh.async_server_local_port(srv)
	testing.expect_value(t, perr, ssh.Error.None)
	if perr != ssh.Error.None {
		return
	}
	ep.port = port
	cs: T31_Client_State
	defer {
		async_client_destroy(&cs.ac)
		ssh.async_session_destroy(&cs.session)
	}
	cfg := Client_Config{pipeline_depth = 64, block_size = 4096, max_packet_size = MAX_PACKET_SIZE}
	testing.expect_value(t, async_client_init(&cs.ac, cfg, t31_client_callbacks(&cs), alloc), Error.None)
	tcfg := ssh.Transport_Config{role = .Client, verify_host_key = t31_accept_host}
	conn_err := ssh.async_connect_tcp(&cs.session, &l, ep, tcfg, chan_cfg, t31_client_session_callbacks(&cs), alloc)
	testing.expect_value(t, conn_err, ssh.Error.None)
	if conn_err != ssh.Error.None {
		return
	}
	t31_pump_wait(t, &l, &cs, &ss, T31_Wait{cs = &cs, ss = &ss, kind = .Kex, want = 1}, "kex")
	testing.expect_value(t, ssh.async_session_auth_password(&cs.session, "alice", "secret"), ssh.Error.None)
	t31_pump_wait(t, &l, &cs, &ss, T31_Wait{cs = &cs, ss = &ss, kind = .Auth, want = 1}, "auth")
	_ = t31_open_and_transfer(t, &l, &cs, &ss, track, alloc)
}
