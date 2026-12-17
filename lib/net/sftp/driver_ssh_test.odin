// End-to-end loopback TCP tests for SFTP over the onaz:net/ssh blocking
// driver: pipelined upload/download, resume and recursive directory transfer.
package sftp

import "core:net"
import "core:os"
import "core:testing"
import "core:thread"
import "onaz:net/ssh"

@(private)
T21_PEM_ED :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+wAAAJBtSC/xbUgv
8QAAAAtzc2gtZWQyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+w
AAAEBTr/QoyQ+W9xlJ1xzmirBCYtA+/ytpUeMKQmaURSPSkWNhfTXHhnmfLhSTMP/Njg0f
o/LrWRDnqtKmhGiwnnr7AAAAB3Rlc3QtZWQBAgMEBQY=
-----END OPENSSH PRIVATE KEY-----`

@(private)
T21_Server_Ctx :: struct {
	listen:    net.TCP_Socket,
	host:      ^ssh.Private_Key,
	root:      string,
	serve_err: Error,
	failed:    bool,
}

@(private)
T21_Server :: struct {
	listen: net.TCP_Socket,
	ep:     net.Endpoint,
	host:   ssh.Private_Key,
	ctx:    T21_Server_Ctx,
	thread: ^thread.Thread,
	root:   string,
}

@(private)
t21_accept_host :: proc(key_blob: []byte, user_data: rawptr) -> bool {
	return true
}

@(private)
t21_flush :: proc(conn: ^ssh.Conn, n: int, err: ssh.Error) -> bool {
	if err != .None {
		return false
	}
	if n == 0 {
		return true
	}
	return ssh_conn_flush(conn, conn.send_buf[:n]) == .None
}

@(private)
t21_server_auth :: proc(conn: ^ssh.Conn) -> bool {
	sa: ssh.Server_Auth
	cb := ssh.Server_Auth_Callbacks{allow_none = true}
	if ssh.server_auth_init(&sa, cb) != .None {
		return false
	}
	for _ in 0 ..< 200 {
		if sa.state == .Authenticated {
			return true
		}
		mt, payload, perr := ssh_next_packet(conn)
		if perr != .None {
			return false
		}
		n, herr := ssh.server_auth_handle_packet(&sa, &conn.t, mt, payload, conn.send_buf)
		if !t21_flush(conn, n, herr) {
			return false
		}
	}
	return false
}

@(private)
t21_server_thread :: proc(data: rawptr) {
	ctx := cast(^T21_Server_Ctx)data
	cfg := ssh.Transport_Config{
		role            = .Server,
		host_key        = ctx.host,
		max_packet_size = 35000,
	}
	conn, aerr := ssh.accept_tcp(ctx.listen, cfg, context.allocator)
	if aerr != .None {
		ctx.failed = true
		return
	}
	defer ssh.conn_close(conn)
	if !t21_server_auth(conn) {
		ctx.failed = true
		return
	}
	channel := ssh.Channel_Handle(0)
	for _ in 0 ..< 1000 {
		mt, payload, perr := ssh_next_packet(conn)
		if perr != .None {
			ctx.failed = true
			return
		}
		if mt < ssh.SSH_MSG_CHANNEL_OPEN || mt > ssh.SSH_MSG_CHANNEL_FAILURE {
			if mt == ssh.SSH_MSG_DISCONNECT {
				ctx.failed = true
				return
			}
			continue
		}
		ev, cerr := ssh.channel_handle_packet(&conn.channels, mt, payload)
		if cerr != .None {
			ctx.failed = true
			return
		}
		#partial switch ev.kind {
		case .Open_Request:
			n, oerr := ssh.channel_accept_open(&conn.channels, &conn.t, conn.send_buf, ev.handle)
			if !t21_flush(conn, n, oerr) {
				ctx.failed = true
				return
			}
		case .Request:
			if string(ev.request_type) == "subsystem" {
				rr: ssh.Wire_Reader
				ssh.reader_init(&rr, ev.request_data)
				name, nerr := ssh.reader_string(&rr)
				ok := nerr == ssh.Error.None && string(name) == "sftp"
				n, rerr := ssh.channel_reply_request(
					&conn.channels,
					&conn.t,
					conn.send_buf,
					ev.handle,
					ok,
				)
				if !t21_flush(conn, n, rerr) || !ok {
					ctx.failed = true
					return
				}
				channel = ev.handle
			} else if ev.want_reply {
				n, rerr := ssh.channel_reply_request(
					&conn.channels,
					&conn.t,
					conn.send_buf,
					ev.handle,
					false,
				)
				if !t21_flush(conn, n, rerr) {
					ctx.failed = true
					return
				}
			}
		}
		if channel != 0 {
			break
		}
	}
	if channel == 0 {
		ctx.failed = true
		return
	}
	fs: FS_Server
	if ferr := fs_server_init(&fs, FS_Server_Config{root_dir = ctx.root}, context.allocator); ferr != .None {
		ctx.failed = true
		return
	}
	defer fs_server_destroy(&fs)
	ctx.serve_err = ssh_serve_fs(conn, channel, &fs, context.allocator)
	if ctx.serve_err != .None {
		ctx.failed = true
	}
}

@(private)
t21_server_start :: proc(srv: ^T21_Server, root: string) -> bool {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if lerr != nil {
		return false
	}
	ep, eperr := net.bound_endpoint(listen)
	if eperr != nil {
		net.close(listen)
		return false
	}
	host, herr := ssh.parse_openssh_private_key(transmute([]byte)string(T21_PEM_ED), nil, context.allocator)
	if herr != ssh.Error.None {
		net.close(listen)
		return false
	}
	srv.listen = listen
	srv.ep = ep
	srv.host = host
	srv.root = root
	srv.ctx = T21_Server_Ctx{listen = listen, host = &srv.host, root = root}
	srv.thread = thread.create_and_start_with_data(rawptr(&srv.ctx), t21_server_thread)
	if srv.thread == nil {
		net.close(listen)
		ssh.private_key_destroy(&srv.host)
		srv^ = {}
		return false
	}
	return true
}

@(private)
t21_server_stop :: proc(srv: ^T21_Server) {
	if srv.thread != nil {
		thread.join(srv.thread)
		thread.destroy(srv.thread)
		srv.thread = nil
	}
	if srv.listen != {} {
		net.close(srv.listen)
	}
	ssh.private_key_destroy(&srv.host)
	srv^ = {}
}

@(private, require_results)
t21_open_sftp :: proc(srv: ^T21_Server, conn: ^^ssh.Conn, sess: ^SSH_Session) -> Error {
	cfg := ssh.Transport_Config{
		role            = .Client,
		verify_host_key = t21_accept_host,
		max_packet_size = 35000,
	}
	c, derr := ssh.dial_tcp(srv.ep, cfg, context.allocator)
	if derr != .None {
		return .IO_Error
	}
	if aerr := ssh.conn_authenticate_none(c, "alice"); aerr != .None {
		ssh.conn_close(c)
		return .IO_Error
	}
	scfg := Client_Config{pipeline_depth = 16, block_size = DEFAULT_BLOCK_SIZE}
	if serr := ssh_session_open(sess, c, scfg, context.allocator); serr != .None {
		ssh.conn_close(c)
		return serr
	}
	conn^ = c
	return .None
}

@(private)
t21_fill_bytes :: proc(buf: []byte, offset: u64) {
	for i in 0 ..< len(buf) {
		pos := offset + u64(i)
		buf[i] = u8((pos * 31 + 7) & 0xff)
	}
}

@(private)
t21_write_pattern_file :: proc(path: string, size: u64) -> bool {
	f, err := os.open(path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
	if err != nil {
		return false
	}
	buf: [8192]byte
	off: u64 = 0
	ok := true
	for off < size {
		n := int(min(u64(len(buf)), size - off))
		t21_fill_bytes(buf[:n], off)
		w, werr := os.write(f, buf[:n])
		if werr != nil || w != n {
			ok = false
			break
		}
		off += u64(n)
	}
	cerr := os.close(f)
	return ok && cerr == nil
}

@(private)
t21_read_exact_at :: proc(f: ^os.File, buf: []byte, offset: i64) -> bool {
	total := 0
	for total < len(buf) {
		got, rerr := os.read_at(f, buf[total:], offset + i64(total))
		if got > 0 {
			total += got
		}
		if rerr != nil {
			return total == len(buf)
		}
		if got <= 0 {
			return false
		}
	}
	return true
}

@(private)
t21_files_equal :: proc(a_path, b_path: string) -> bool {
	fa, ea := os.open(a_path, {.Read})
	if ea != nil {
		return false
	}
	defer _ = os.close(fa)
	fb, eb := os.open(b_path, {.Read})
	if eb != nil {
		return false
	}
	defer _ = os.close(fb)
	sa, sae := os.file_size(fa)
	sb, sbe := os.file_size(fb)
	if sae != nil || sbe != nil || sa != sb {
		return false
	}
	bufa: [4096]byte
	bufb: [4096]byte
	off: i64 = 0
	for off < sa {
		n := int(min(i64(len(bufa)), sa - off))
		if !t21_read_exact_at(fa, bufa[:n], off) || !t21_read_exact_at(fb, bufb[:n], off) {
			return false
		}
		for i in 0 ..< n {
			if bufa[i] != bufb[i] {
				return false
			}
		}
		off += i64(n)
	}
	return true
}

@(private)
t21_make_temp :: proc(prefix: string) -> (string, bool) {
	root, derr := os.make_directory_temp("", prefix, context.allocator)
	if derr != nil {
		return "", false
	}
	return root, true
}

@(private)
t21_subpath :: proc(root, name: string) -> (string, bool) {
	p, jerr := os.join_path({root, name}, context.allocator)
	if jerr != nil {
		return "", false
	}
	return p, true
}

@(test)
test_sftp_ssh_large_upload_download :: proc(t: ^testing.T) {
	root, ok_root := t21_make_temp("onaz-sftp-ssh-*")
	if !ok_root {
		testing.expect(t, false, "make temp dir")
		return
	}
	defer delete(root, context.allocator)
	defer _ = os.remove_all(root)
	srv_root, ok_sr := t21_subpath(root, "server")
	if !ok_sr {
		testing.expect(t, false, "join server root")
		return
	}
	defer delete(srv_root, context.allocator)
	local_root, ok_lr := t21_subpath(root, "local")
	if !ok_lr {
		testing.expect(t, false, "join local root")
		return
	}
	defer delete(local_root, context.allocator)
	if os.make_directory_all(srv_root) != nil || os.make_directory_all(local_root) != nil {
		testing.expect(t, false, "make temp subdirs")
		return
	}
	src_path, ok_src := t21_subpath(local_root, "source.bin")
	if !ok_src {
		return
	}
	defer delete(src_path, context.allocator)
	dst_path, ok_dst := t21_subpath(local_root, "dest.bin")
	if !ok_dst {
		return
	}
	defer delete(dst_path, context.allocator)
	server_big, ok_sb := t21_subpath(srv_root, "big.bin")
	if !ok_sb {
		return
	}
	defer delete(server_big, context.allocator)
	SIZE :: u64(512 * 1024)
	if !t21_write_pattern_file(src_path, SIZE) {
		testing.expect(t, false, "write source")
		return
	}
	srv: T21_Server
	if !t21_server_start(&srv, srv_root) {
		testing.expect(t, false, "start server")
		return
	}
	defer t21_server_stop(&srv)
	conn: ^ssh.Conn
	sess: SSH_Session
	if oerr := t21_open_sftp(&srv, &conn, &sess); oerr != .None {
		testing.expect_value(t, oerr, Error.None)
		return
	}
	defer ssh_session_close(&sess)
	defer ssh.conn_close(conn)
	testing.expect_value(t, sess.limits.max_packet_len, u64(MAX_PACKET_SIZE))
	testing.expect(t, sess.limits.max_read_len > 0 && sess.limits.max_write_len > 0)
	up_opts := Transfer_Options{block_size = 16 * 1024, max_in_flight = 8}
	ustats, uerr := upload_file(&sess, src_path, "/big.bin", up_opts, context.allocator)
	testing.expect_value(t, uerr, Error.None)
	testing.expect_value(t, ustats.bytes_transferred, SIZE)
	testing.expect_value(t, ustats.files_transferred, 1)
	testing.expect(t, t21_files_equal(src_path, server_big), "uploaded bytes match")
	down_opts := Transfer_Options{block_size = 20 * 1024, max_in_flight = 12}
	dstats, derr := download_file(&sess, "/big.bin", dst_path, down_opts, context.allocator)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, dstats.bytes_transferred, SIZE)
	testing.expect_value(t, dstats.files_transferred, 1)
	testing.expect_value(t, dstats.resumed_offset, u64(0))
	testing.expect(t, t21_files_equal(src_path, dst_path), "downloaded bytes match")
	testing.expect_value(t, srv.ctx.failed, false)
}

@(test)
test_sftp_ssh_resume_download :: proc(t: ^testing.T) {
	root, ok_root := t21_make_temp("onaz-sftp-resume-*")
	if !ok_root {
		testing.expect(t, false, "make temp dir")
		return
	}
	defer delete(root, context.allocator)
	defer _ = os.remove_all(root)
	srv_root, ok_sr := t21_subpath(root, "server")
	if !ok_sr {
		return
	}
	defer delete(srv_root, context.allocator)
	local_root, ok_lr := t21_subpath(root, "local")
	if !ok_lr {
		return
	}
	defer delete(local_root, context.allocator)
	if os.make_directory_all(srv_root) != nil || os.make_directory_all(local_root) != nil {
		testing.expect(t, false, "make temp subdirs")
		return
	}
	src_path, ok_src := t21_subpath(local_root, "source.bin")
	if !ok_src {
		return
	}
	defer delete(src_path, context.allocator)
	dst_path, ok_dst := t21_subpath(local_root, "partial.bin")
	if !ok_dst {
		return
	}
	defer delete(dst_path, context.allocator)
	oversize_path, ok_os := t21_subpath(local_root, "oversize.bin")
	if !ok_os {
		return
	}
	defer delete(oversize_path, context.allocator)
	SIZE :: u64(300 * 1024 + 123)
	PARTIAL :: u64(100 * 1024 + 17)
	if !t21_write_pattern_file(src_path, SIZE) || !t21_write_pattern_file(dst_path, PARTIAL) {
		testing.expect(t, false, "write local files")
		return
	}
	srv: T21_Server
	if !t21_server_start(&srv, srv_root) {
		testing.expect(t, false, "start server")
		return
	}
	defer t21_server_stop(&srv)
	conn: ^ssh.Conn
	sess: SSH_Session
	if oerr := t21_open_sftp(&srv, &conn, &sess); oerr != .None {
		testing.expect_value(t, oerr, Error.None)
		return
	}
	defer ssh_session_close(&sess)
	defer ssh.conn_close(conn)
	_, uerr := upload_file(&sess, src_path, "/resume.bin", Transfer_Options{}, context.allocator)
	testing.expect_value(t, uerr, Error.None)
	if !t21_write_pattern_file(oversize_path, SIZE + 100) {
		testing.expect(t, false, "write oversize local file")
		return
	}
	_, big_err := download_file(
		&sess,
		"/resume.bin",
		oversize_path,
		Transfer_Options{resume = true},
		context.allocator,
	)
	testing.expect_value(t, big_err, Error.Invalid_State)
	ropts := Transfer_Options{block_size = 16 * 1024, max_in_flight = 8, resume = true}
	rstats, rerr := download_file(&sess, "/resume.bin", dst_path, ropts, context.allocator)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, rstats.resumed_offset, PARTIAL)
	testing.expect_value(t, rstats.bytes_transferred, SIZE - PARTIAL)
	testing.expect_value(t, rstats.files_transferred, 1)
	testing.expect(t, t21_files_equal(src_path, dst_path), "resumed bytes match")
	testing.expect_value(t, srv.ctx.failed, false)
}

@(private)
T21_Tree :: struct {
	f1, f2, f3:    string,
	size1:         u64,
	size2:         u64,
	size3:         u64,
}

@(private)
t21_tree_destroy :: proc(tree: ^T21_Tree) {
	if tree.f1 != "" {
		delete(tree.f1, context.allocator)
	}
	if tree.f2 != "" {
		delete(tree.f2, context.allocator)
	}
	if tree.f3 != "" {
		delete(tree.f3, context.allocator)
	}
	tree^ = {}
}

@(private)
t21_tree_setup :: proc(src_root: string) -> (tree: T21_Tree, ok: bool) {
	tree.size1 = 5000
	tree.size2 = 70 * 1024 + 3
	tree.size3 = 262144 + 777
	sub, ok_sub := t21_subpath(src_root, "sub")
	if !ok_sub {
		return {}, false
	}
	defer delete(sub, context.allocator)
	deep, ok_deep := t21_subpath(sub, "deep")
	if !ok_deep {
		return {}, false
	}
	defer delete(deep, context.allocator)
	if os.make_directory_all(sub) != nil || os.make_directory_all(deep) != nil {
		return {}, false
	}
	f1, ok1 := t21_subpath(src_root, "alpha.txt")
	if !ok1 {
		return {}, false
	}
	f2, ok2 := t21_subpath(sub, "beta.bin")
	if !ok2 {
		delete(f1, context.allocator)
		return {}, false
	}
	f3, ok3 := t21_subpath(deep, "gamma.bin")
	if !ok3 {
		delete(f1, context.allocator)
		delete(f2, context.allocator)
		return {}, false
	}
	if !t21_write_pattern_file(f1, tree.size1) ||
		!t21_write_pattern_file(f2, tree.size2) ||
		!t21_write_pattern_file(f3, tree.size3) {
		delete(f1, context.allocator)
		delete(f2, context.allocator)
		delete(f3, context.allocator)
		return {}, false
	}
	tree.f1 = f1
	tree.f2 = f2
	tree.f3 = f3
	return tree, true
}

@(private)
t21_compare_tree :: proc(base: string, tree: ^T21_Tree) -> bool {
	f1, ok1 := t21_subpath(base, "alpha.txt")
	if !ok1 {
		return false
	}
	defer delete(f1, context.allocator)
	sub, ok_sub := t21_subpath(base, "sub")
	if !ok_sub {
		return false
	}
	defer delete(sub, context.allocator)
	f2, ok2 := t21_subpath(sub, "beta.bin")
	if !ok2 {
		return false
	}
	defer delete(f2, context.allocator)
	deep, ok_deep := t21_subpath(sub, "deep")
	if !ok_deep {
		return false
	}
	defer delete(deep, context.allocator)
	f3, ok3 := t21_subpath(deep, "gamma.bin")
	if !ok3 {
		return false
	}
	defer delete(f3, context.allocator)
	if !t21_files_equal(tree.f1, f1) {
		return false
	}
	if !t21_files_equal(tree.f2, f2) {
		return false
	}
	return t21_files_equal(tree.f3, f3)
}

@(test)
test_sftp_ssh_recursive_dirs :: proc(t: ^testing.T) {
	root, ok_root := t21_make_temp("onaz-sftp-tree-*")
	if !ok_root {
		testing.expect(t, false, "make temp dir")
		return
	}
	defer delete(root, context.allocator)
	defer _ = os.remove_all(root)
	srv_root, ok_sr := t21_subpath(root, "server")
	if !ok_sr {
		return
	}
	defer delete(srv_root, context.allocator)
	src_root, ok_src_root := t21_subpath(root, "src")
	if !ok_src_root {
		return
	}
	defer delete(src_root, context.allocator)
	dst_root, ok_dst_root := t21_subpath(root, "dst")
	if !ok_dst_root {
		return
	}
	defer delete(dst_root, context.allocator)
	if os.make_directory_all(srv_root) != nil || os.make_directory_all(src_root) != nil {
		testing.expect(t, false, "make temp dirs")
		return
	}
	tree, ok_tree := t21_tree_setup(src_root)
	if !ok_tree {
		testing.expect(t, false, "setup source tree")
		return
	}
	defer t21_tree_destroy(&tree)
	srv: T21_Server
	if !t21_server_start(&srv, srv_root) {
		testing.expect(t, false, "start server")
		return
	}
	defer t21_server_stop(&srv)
	conn: ^ssh.Conn
	sess: SSH_Session
	if oerr := t21_open_sftp(&srv, &conn, &sess); oerr != .None {
		testing.expect_value(t, oerr, Error.None)
		return
	}
	defer ssh_session_close(&sess)
	defer ssh.conn_close(conn)
	opts := Transfer_Options{block_size = 16 * 1024, max_in_flight = 8}
	total := tree.size1 + tree.size2 + tree.size3
	ustats, uerr := upload_dir_recursive(&sess, src_root, "/tree", opts, context.allocator)
	testing.expect_value(t, uerr, Error.None)
	testing.expect_value(t, ustats.bytes_transferred, total)
	testing.expect_value(t, ustats.files_transferred, 3)
	srv_tree, ok_st := t21_subpath(srv_root, "tree")
	if !ok_st {
		return
	}
	defer delete(srv_tree, context.allocator)
	testing.expect(t, t21_compare_tree(srv_tree, &tree), "uploaded tree matches")
	dstats, derr := download_dir_recursive(&sess, "/tree", dst_root, opts, context.allocator)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, dstats.bytes_transferred, total)
	testing.expect_value(t, dstats.files_transferred, 3)
	testing.expect(t, t21_compare_tree(dst_root, &tree), "downloaded tree matches")
	testing.expect_value(t, srv.ctx.failed, false)
}
