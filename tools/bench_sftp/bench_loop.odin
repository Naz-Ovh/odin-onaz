// Async net/loop SFTP benchmark peer: state, callbacks, setup and teardown.
package main

import "core:fmt"
import "core:net"
import "core:time"
import nloop "onaz:net/loop"
import "onaz:net/sftp"
import "onaz:net/ssh"

@(private)
BENCH_PEM_ED :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+wAAAJBtSC/xbUgv
8QAAAAtzc2gtZWQyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+w
AAAEBTr/QoyQ+W9xlJ1xzmirBCYtA+/ytpUeMKQmaURSPSkWNhfTXHhnmfLhSTMP/Njg0f
o/LrWRDnqtKmhGiwnnr7AAAAB3Rlc3QtZWQBAgMEBQY=
-----END OPENSSH PRIVATE KEY-----`

@(private)
BENCH_DEPTH :: 64
@(private)
BENCH_BLOCK :: 32 * 1024
@(private)
BENCH_WINDOW :: u32(2 * 1024 * 1024)
@(private)
BENCH_CHAN_MAX :: u32(32 * 1024)
@(private)
LARGE_BYTES :: 8 * 1024 * 1024
@(private)
SMALL_COUNT :: 500
@(private)
SMALL_SIZE :: 4096
@(private)
RAW_BYTES :: 32 * 1024
@(private)
RAW_ITERS :: 16384

@(private)
Verify_Mode :: enum u8 {
	None,
	Large_Offset,
	Small_Chunk,
}

@(private)
Workload :: enum u8 {
	Large_Upload,
	Large_Download,
	Small_Upload,
	Small_Download,
	Raw_Encode,
	Raw_Decode,
}

@(private)
Bench_State :: struct {
	loop:              ^nloop.Loop,
	loop_initialized:  bool,
	ac:                sftp.Async_Client,
	session:           ssh.Async_Session,
	srv:               ^ssh.Async_Server,
	fs:                sftp.FS_Server,
	fs_initialized:    bool,
	bridge:            sftp.Async_Server_Bridge,
	bridge_ready:      bool,
	channel:           ssh.Channel_Handle,
	cli_kex:           int,
	cli_authenticated: bool,
	cli_errors:        int,
	open_confirmed:    bool,
	srv_kex:           int,
	srv_auth:          int,
	srv_errors:        int,
	srv_requests:      int,
	ready:             bool,
	sftp_errors:       int,
	last_error:        sftp.Error,
	replies:           int,
	status_ok:         int,
	status_bad:        int,
	data_count:        int,
	data_bytes:        int,
	verify_errors:     int,
	handle_count:      int,
	handle_lens:       [BENCH_DEPTH]int,
	handles:           [BENCH_DEPTH][16]byte,
	verify_mode:       Verify_Mode,
	expected:          []byte,
	verify_chunk:      []byte,
}

@(private)
bench_accept_host :: proc(key_blob: []u8, user_data: rawptr) -> bool {
	return true
}

@(private)
bench_check_password :: proc(user, password: []u8, user_data: rawptr) -> bool {
	return string(user) == "alice" && string(password) == "secret"
}

@(private)
bench_fill :: proc(buf: []byte, seed: u8) {
	for &b, i in buf {
		b = u8((int(seed) + i * 13 + (i >> 3)) & 0xFF)
	}
}

@(private)
bench_bytes_equal :: proc(a, b: []byte) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
bench_server_kex :: proc(s: ^ssh.Async_Session, ud: rawptr) {
	(cast(^Bench_State)ud).srv_kex += 1
}

@(private)
bench_server_auth :: proc(s: ^ssh.Async_Session, user: string, ud: rawptr) {
	(cast(^Bench_State)ud).srv_auth += 1
}

@(private)
bench_server_error :: proc(s: ^ssh.Async_Session, err: ssh.Error, ud: rawptr) {
	(cast(^Bench_State)ud).srv_errors += 1
}

@(private)
bench_server_channel :: proc(s: ^ssh.Async_Session, ev: ssh.Channel_Event, ud: rawptr) {
	st := cast(^Bench_State)ud
	switch ev.kind {
	case .Request:
		st.srv_requests += 1
		if string(ev.request_type) == "subsystem" && !st.bridge_ready {
			r: ssh.Wire_Reader
			ssh.reader_init(&r, ev.request_data)
			name, nerr := ssh.reader_string(&r)
			if nerr != ssh.Error.None || string(name) != "sftp" {
				st.srv_errors += 1
				return
			}
			if berr := sftp.async_server_bridge_init(&st.bridge, s, ev.handle, &st.fs, context.allocator); berr != .None {
				st.srv_errors += 1
				return
			}
			st.bridge_ready = true
			st.channel = ev.handle
		}
	case .Data, .Window_Adjust:
		if st.bridge_ready && ev.handle == st.channel {
			sftp.async_server_bridge_on_channel_event(&st.bridge, ev)
			if st.bridge.failed {
				st.srv_errors += 1
			}
		}
	case .None, .Open_Request, .Open_Confirm, .Open_Failure, .Close, .EOF,
	     .Extended_Data, .Request_Success, .Request_Failure:
	}
}

@(private)
bench_server_callbacks :: proc(st: ^Bench_State) -> ssh.Async_Callbacks {
	return ssh.Async_Callbacks{
		on_kex_complete  = bench_server_kex,
		on_authenticated = bench_server_auth,
		on_channel_event = bench_server_channel,
		on_error         = bench_server_error,
		user_data        = st,
	}
}

@(private)
bench_client_ready :: proc(a: ^sftp.Async_Client, ud: rawptr) {
	(cast(^Bench_State)ud).ready = true
}

@(private)
bench_client_error :: proc(a: ^sftp.Async_Client, err: sftp.Error, ud: rawptr) {
	st := cast(^Bench_State)ud
	st.sftp_errors += 1
	st.last_error = err
}

@(private)
bench_client_reply :: proc(a: ^sftp.Async_Client, ev: sftp.Reply_Event, ud: rawptr) {
	st := cast(^Bench_State)ud
	st.replies += 1
	switch ev.kind {
	case .Handle:
		tag := int(ev.user_tag)
		if tag < 0 || tag >= BENCH_DEPTH || len(ev.handle) > len(st.handles[tag]) {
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
			st.status_bad += 1
			st.verify_errors += 1
		}
	case .Data:
		st.data_count += 1
		st.data_bytes += len(ev.data)
		switch st.verify_mode {
		case .None:
		case .Large_Offset:
			off := int(ev.user_tag)
			if off < 0 || off > len(st.expected) || len(ev.data) > len(st.expected) - off ||
			   !bench_bytes_equal(ev.data, st.expected[off:off + len(ev.data)]) {
				st.verify_errors += 1
			}
		case .Small_Chunk:
			if !bench_bytes_equal(ev.data, st.verify_chunk) {
				st.verify_errors += 1
			}
		}
	case .Init, .Version, .Open, .Close, .Read, .Write, .Lstat, .Fstat,
	     .Setstat, .Fsetstat, .Opendir, .Readdir, .Remove, .Mkdir, .Rmdir,
	     .Realpath, .Stat, .Rename, .Readlink, .Symlink, .Extended, .Extended_Reply,
	     .Name, .Attrs:
	}
}

@(private)
bench_sftp_callbacks :: proc(st: ^Bench_State) -> sftp.Async_SFTP_Callbacks {
	return sftp.Async_SFTP_Callbacks{
		on_ready = bench_client_ready,
		on_reply = bench_client_reply,
		on_error = bench_client_error,
		user_data = st,
	}
}

@(private)
bench_client_channel :: proc(s: ^ssh.Async_Session, ev: ssh.Channel_Event, ud: rawptr) {
	st := cast(^Bench_State)ud
	switch ev.kind {
	case .Open_Confirm:
		st.open_confirmed = true
		sftp.async_client_on_channel_event(&st.ac, ev)
	case .Data, .Window_Adjust, .Close, .EOF, .Extended_Data:
		sftp.async_client_on_channel_event(&st.ac, ev)
	case .None, .Open_Request, .Open_Failure, .Request, .Request_Success, .Request_Failure:
	}
}

@(private)
bench_client_kex :: proc(s: ^ssh.Async_Session, ud: rawptr) {
	(cast(^Bench_State)ud).cli_kex += 1
}

@(private)
bench_client_auth :: proc(s: ^ssh.Async_Session, user: string, ud: rawptr) {
	(cast(^Bench_State)ud).cli_authenticated = true
}

@(private)
bench_client_session_error :: proc(s: ^ssh.Async_Session, err: ssh.Error, ud: rawptr) {
	(cast(^Bench_State)ud).cli_errors += 1
}

@(private)
bench_client_callbacks :: proc(st: ^Bench_State) -> ssh.Async_Callbacks {
	return ssh.Async_Callbacks{
		on_kex_complete  = bench_client_kex,
		on_authenticated = bench_client_auth,
		on_channel_event = bench_client_channel,
		on_error         = bench_client_session_error,
		user_data        = st,
	}
}

@(private)
Pump_Kind :: enum u8 {
	Kex,
	Auth,
	Open,
	Ready,
	Handles,
	Status,
	Data,
}

@(private)
Pump_Wait :: struct {
	st:   ^Bench_State,
	kind: Pump_Kind,
	want: int,
}

@(private)
bench_pump_satisfied :: proc(ud: rawptr) -> bool {
	w := cast(^Pump_Wait)ud
	switch w.kind {
	case .Kex:
		return w.st.cli_kex >= w.want && w.st.srv_kex >= w.want
	case .Auth:
		return w.st.cli_authenticated && w.st.srv_auth >= w.want
	case .Open:
		return w.st.open_confirmed && w.st.ac.have_remote_channel
	case .Ready:
		return w.st.ready
	case .Handles:
		return w.st.handle_count >= w.want
	case .Status:
		return w.st.status_ok >= w.want
	case .Data:
		return w.st.data_count >= w.want
	}
	return false
}

@(private)
bench_pump :: proc(st: ^Bench_State, wait: Pump_Wait, label: string) -> bool {
	w := wait
	start := time.tick_now()
	for !bench_pump_satisfied(&w) {
		if st.sftp_errors > 0 || st.verify_errors > 0 || st.srv_errors > 0 || st.cli_errors > 0 ||
		   st.ac.state == .Failed {
			fmt.eprintln("bench pump failed:", label)
			return false
		}
		if time.tick_diff(start, time.tick_now()) >= 5000 * time.Millisecond {
			fmt.eprintln("bench pump timeout:", label)
			return false
		}
		if err := nloop.loop_run_once(st.loop, 10); err != .None {
			fmt.eprintln("bench loop_run_once:", err)
			return false
		}
	}
	return true
}

@(private)
bench_setup :: proc(st: ^Bench_State, host: ^ssh.Private_Key, root: string) -> bool {
	if nloop.loop_init(st.loop, 64, 64, context.allocator) != .None {
		fmt.eprintln("loop_init failed")
		return false
	}
	st.loop_initialized = true
	if ferr := sftp.fs_server_init(&st.fs, sftp.FS_Server_Config{root_dir = root}, context.allocator); ferr != .None {
		fmt.eprintln("fs_server_init failed:", ferr)
		return false
	}
	st.fs_initialized = true
	srv := new(ssh.Async_Server)
	if srv == nil {
		fmt.eprintln("server allocation failed")
		return false
	}
	st.srv = srv
	chan_cfg := ssh.Channel_Config{
		max_channels    = 8,
		initial_window  = BENCH_WINDOW,
		max_packet_size = BENCH_CHAN_MAX,
	}
	auth_cbs := ssh.Server_Auth_Callbacks{check_password = bench_check_password}
	if serr := ssh.async_server_init(srv, st.loop, host, auth_cbs, chan_cfg, bench_server_callbacks(st), 4, context.allocator); serr != .None {
		fmt.eprintln("async_server_init failed:", serr)
		return false
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	if lerr := ssh.async_server_listen_tcp(srv, ep, false); lerr != .None {
		fmt.eprintln("async_server_listen_tcp failed:", lerr)
		return false
	}
	port, perr := ssh.async_server_local_port(srv)
	if perr != .None {
		fmt.eprintln("async_server_local_port failed:", perr)
		return false
	}
	ep.port = port
	cfg := sftp.Client_Config{
		pipeline_depth  = BENCH_DEPTH,
		block_size      = BENCH_BLOCK,
		max_packet_size = sftp.MAX_PACKET_SIZE,
	}
	if cerr := sftp.async_client_init(&st.ac, cfg, bench_sftp_callbacks(st), context.allocator); cerr != .None {
		fmt.eprintln("async_client_init failed:", cerr)
		return false
	}
	tcfg := ssh.Transport_Config{role = .Client, verify_host_key = bench_accept_host}
	if conn_err := ssh.async_connect_tcp(&st.session, st.loop, ep, tcfg, chan_cfg, bench_client_callbacks(st), context.allocator); conn_err != .None {
		fmt.eprintln("async_connect_tcp failed:", conn_err)
		return false
	}
	if !bench_pump(st, Pump_Wait{st = st, kind = .Kex, want = 1}, "kex") {
		return false
	}
	if aerr := ssh.async_session_auth_password(&st.session, "alice", "secret"); aerr != .None {
		fmt.eprintln("async_session_auth_password failed:", aerr)
		return false
	}
	if !bench_pump(st, Pump_Wait{st = st, kind = .Auth, want = 1}, "auth") {
		return false
	}
	h, oerr := ssh.async_session_open_session(&st.session)
	if oerr != .None {
		fmt.eprintln("async_session_open_session failed:", oerr)
		return false
	}
	if aerr := sftp.async_client_attach_channel(&st.ac, &st.session, h); aerr != .None {
		fmt.eprintln("async_client_attach_channel failed:", aerr)
		return false
	}
	if !bench_pump(st, Pump_Wait{st = st, kind = .Open, want = 1}, "open") {
		return false
	}
	if ierr := sftp.async_client_send_init(&st.ac); ierr != .None {
		fmt.eprintln("async_client_send_init failed:", ierr)
		return false
	}
	if !bench_pump(st, Pump_Wait{st = st, kind = .Ready, want = 1}, "version") {
		return false
	}
	return true
}

@(private)
bench_teardown :: proc(st: ^Bench_State) {
	if st.ac.allocator.procedure != nil {
		sftp.async_client_destroy(&st.ac)
	}
	ssh.async_session_close(&st.session)
	ssh.async_session_destroy(&st.session)
	if st.bridge_ready {
		sftp.async_server_bridge_destroy(&st.bridge)
	}
	if st.srv != nil {
		ssh.async_server_destroy(st.srv)
		free(st.srv)
		st.srv = nil
	}
	if st.fs_initialized {
		sftp.fs_server_destroy(&st.fs)
		st.fs_initialized = false
	}
	if st.loop_initialized {
		nloop.loop_destroy(st.loop)
		st.loop_initialized = false
	}
}
