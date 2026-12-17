// In-process mock MySQL server (handshake v10, caching_sha2 fast auth, text/binary rows) for loop tests.
package mysql

import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import nloop "onaz:net/loop"

@(private)
MOCK_RECV_MAX :: 8192

@(private)
MOCK_SERVER_CAPS :: CLIENT_LONG_PASSWORD | CLIENT_LONG_FLAG | CLIENT_CONNECT_WITH_DB |
	CLIENT_PROTOCOL_41 | CLIENT_TRANSACTIONS | CLIENT_SECURE_CONNECTION |
	CLIENT_PLUGIN_AUTH | CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA

@(private)
Mock_Phase :: enum u8 {
	Handshake,
	Ready,
}

@(private)
Mock_Conn :: struct {
	srv:      ^Mock_Server,
	recv:     [MOCK_RECV_MAX]u8,
	recv_len: int,
	phase:    Mock_Phase,
}

@(private)
Mock_Server :: struct {
	t:          ^testing.T,
	sock:       nloop.Socket,
	ctx:        nloop.Context,
	accepted:   int,
	closed:     int,
	queries:    int,
	resets:     int,
	pings:      int,
	prepares:   int,
	executes:   int,
	auth_ok:    bool,
}

@(private)
Mock_Send_Packet :: proc(l: ^nloop.Loop, s: nloop.Socket, payload: []u8, seq: u8) -> bool {
	buf: [2048]u8 = {}
	w, _, perr := packet_write(buf[:], payload, seq)
	if perr != .None {
		return false
	}
	n, err := nloop.write(l, s, buf[:w])
	return err == .None && n == w
}

@(private)
Mock_Send_Ok :: proc(l: ^nloop.Loop, s: nloop.Socket, seq: u8) -> bool {
	pl: [32]u8 = {}
	okp := make_ok_payload(pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	return Mock_Send_Packet(l, s, okp, seq)
}

@(private)
Mock_Verify_Auth :: proc(mc: ^Mock_Conn, payload: []u8) -> bool {
	if len(payload) < 32 {
		return false
	}
	caps, caps_ok := read_u32_le(payload[:4])
	if !caps_ok {
		return false
	}
	off := 32
	name_end := -1
	for i := off; i < len(payload); i += 1 {
		if payload[i] == 0 {
			name_end = i
			break
		}
	}
	if name_end < 0 {
		return false
	}
	off = name_end + 1
	auth: []u8
	if caps & CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA != 0 {
		s, n, ok := read_lenenc_str(payload[off:])
		if !ok {
			return false
		}
		auth = s
		off += n
	} else if caps & CLIENT_SECURE_CONNECTION != 0 {
		if off >= len(payload) {
			return false
		}
		l := int(payload[off])
		off += 1
		if off + l > len(payload) {
			return false
		}
		auth = payload[off:off + l]
		off += l
	} else {
		return false
	}
	_ = off
	scramble := test_scramble()
	expected: [32]u8 = ---
	en, eok := auth_caching_sha2_password("pencil", scramble[:20], expected[:])
	if !eok || len(auth) != en {
		return false
	}
	for i in 0 ..< en {
		if auth[i] != expected[i] {
			return false
		}
	}
	mc.phase = .Ready
	return true
}

@(private)
Mock_Send_Text_Result :: proc(l: ^nloop.Loop, s: nloop.Socket) -> bool {
	seq := u8(1)
	count: [1]u8 = {1}
	if !Mock_Send_Packet(l, s, count[:], seq) { return false }
	seq += 1
	col_buf: [128]u8 = {}
	col := build_col_def(col_buf[:], "v", .Longlong, COLUMN_FLAG_UNSIGNED, 0)
	if !Mock_Send_Packet(l, s, col, seq) { return false }
	seq += 1
	eof_buf: [16]u8 = {}
	eof := make_eof_payload(eof_buf[:], 0, SERVER_STATUS_AUTOCOMMIT)
	if !Mock_Send_Packet(l, s, eof, seq) { return false }
	seq += 1
	row_buf: [32]u8 = {}
	n, _ := write_lenenc_str(row_buf[:], as_bytes("42"))
	if !Mock_Send_Packet(l, s, row_buf[:n], seq) { return false }
	seq += 1
	return Mock_Send_Packet(l, s, eof, seq)
}

@(private)
Mock_Send_Prepare :: proc(l: ^nloop.Loop, s: nloop.Socket) -> bool {
	seq := u8(1)
	msg: [32]u8 = {}
	msg[0] = 0x00
	write_u32_le(msg[1:5], 7)
	write_u16_le(msg[5:7], 1)
	write_u16_le(msg[7:9], 1)
	msg[9] = 0
	write_u16_le(msg[10:12], 0)
	if !Mock_Send_Packet(l, s, msg[:12], seq) { return false }
	seq += 1
	name_buf: [128]u8 = {}
	def := build_col_def(name_buf[:], "p", .Longlong, 0, 0)
	if !Mock_Send_Packet(l, s, def, seq) { return false }
	seq += 1
	eof_buf: [16]u8 = {}
	eof := make_eof_payload(eof_buf[:], 0, SERVER_STATUS_AUTOCOMMIT)
	if !Mock_Send_Packet(l, s, eof, seq) { return false }
	seq += 1
	col_buf: [128]u8 = {}
	col := build_col_def(col_buf[:], "v", .Longlong, COLUMN_FLAG_UNSIGNED, 0)
	if !Mock_Send_Packet(l, s, col, seq) { return false }
	seq += 1
	return Mock_Send_Packet(l, s, eof, seq)
}

@(private)
Mock_Send_Binary_Result :: proc(l: ^nloop.Loop, s: nloop.Socket) -> bool {
	seq := u8(1)
	count: [1]u8 = {1}
	if !Mock_Send_Packet(l, s, count[:], seq) { return false }
	seq += 1
	col_buf: [128]u8 = {}
	col := build_col_def(col_buf[:], "v", .Longlong, 0, 0)
	if !Mock_Send_Packet(l, s, col, seq) { return false }
	seq += 1
	eof_buf: [16]u8 = {}
	eof := make_eof_payload(eof_buf[:], 0, SERVER_STATUS_AUTOCOMMIT)
	if !Mock_Send_Packet(l, s, eof, seq) { return false }
	seq += 1
	row: [16]u8 = {}
	row[0] = 0x00
	row[1] = 0x00
	write_u64_le(row[2:10], 42)
	if !Mock_Send_Packet(l, s, row[:10], seq) { return false }
	seq += 1
	return Mock_Send_Packet(l, s, eof, seq)
}

@(private)
Mock_Handle_Ready :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn, payload: []u8) -> (closed: bool, ok: bool) {
	if len(payload) == 0 {
		return false, false
	}
	switch payload[0] {
	case 0x01:
		mc.recv_len = 0
		nloop.close(l, s)
		return true, true
	case 0x03:
		mc.srv.queries += 1
		return false, Mock_Send_Text_Result(l, s)
	case 0x0e:
		mc.srv.pings += 1
		return false, Mock_Send_Ok(l, s, 1)
	case 0x16:
		mc.srv.prepares += 1
		return false, Mock_Send_Prepare(l, s)
	case 0x17:
		mc.srv.executes += 1
		if len(payload) < 5 {
			return false, false
		}
		stmt, _ := read_u32_le(payload[1:5])
		if stmt != 7 {
			return false, false
		}
		return false, Mock_Send_Binary_Result(l, s)
	case 0x19:
		return false, true
	case 0x1f:
		mc.srv.resets += 1
		return false, Mock_Send_Ok(l, s, 1)
	case:
		return false, false
	}
	return false, false
}

@(private)
Mock_Handle_Packet :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn, payload: []u8, seq: u8) -> (closed: bool, ok: bool) {
	if mc.phase == .Handshake {
		if seq != 1 || !Mock_Verify_Auth(mc, payload) {
			return false, false
		}
		mc.srv.auth_ok = true
		return false, Mock_Send_Ok(l, s, 2)
	}
	return Mock_Handle_Ready(l, s, mc, payload)
}

@(private)
Mock_Process :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn) -> (closed: bool, ok: bool) {
	for mc.recv_len >= 4 {
		h, hok := decode_packet_header(mc.recv[:mc.recv_len])
		if !hok || h.length < 0 || h.length > MOCK_RECV_MAX - 4 {
			return false, false
		}
		total := 4 + h.length
		if mc.recv_len < total {
			return false, true
		}
		cp, cok := Mock_Handle_Packet(l, s, mc, mc.recv[4:total], h.seq)
		if cp || !cok {
			return cp, cok
		}
		rem := mc.recv_len - total
		if rem > 0 {
			copy(mc.recv[:rem], mc.recv[total:mc.recv_len])
		}
		mc.recv_len = rem
	}
	return false, true
}

@(private)
Mock_Open :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	srv := cast(^Mock_Server)l.user_data
	if srv == nil {
		return
	}
	mc := new(Mock_Conn, context.allocator)
	mc.srv = srv
	ext := nloop.socket_ext(l, s)
	if ext != nil {
		(cast(^^Mock_Conn)ext)^ = mc
	}
	srv.accepted += 1
	g_buf: [256]u8 = {}
	scramble := test_scramble()
	g := build_greeting(g_buf[:], MOCK_SERVER_CAPS, "caching_sha2_password", scramble[:])
	if !Mock_Send_Packet(l, s, g, 0) {
		nloop.close(l, s)
	}
}

@(private)
Mock_Data :: proc(l: ^nloop.Loop, s: nloop.Socket, data: []u8) {
	ext := nloop.socket_ext(l, s)
	if ext == nil {
		return
	}
	mc := (cast(^^Mock_Conn)ext)^
	if mc == nil {
		nloop.close(l, s)
		return
	}
	if mc.recv_len + len(data) > len(mc.recv) {
		nloop.close(l, s)
		return
	}
	copy(mc.recv[mc.recv_len:mc.recv_len + len(data)], data)
	mc.recv_len += len(data)
	closed, ok := Mock_Process(l, s, mc)
	if closed {
		return
	}
	if !ok {
		nloop.close(l, s)
	}
}

@(private)
Mock_End :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	nloop.close(l, s)
}

@(private)
Mock_Close :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	ext := nloop.socket_ext(l, s)
	if ext == nil {
		return
	}
	mc := (cast(^^Mock_Conn)ext)^
	if mc != nil {
		srv := mc.srv
		free(mc, context.allocator)
		(cast(^^Mock_Conn)ext)^ = nil
		if srv != nil {
			srv.closed += 1
		}
	}
}

@(private)
Mock_Start :: proc(t: ^testing.T, srv: ^Mock_Server, l: ^nloop.Loop, ep: net.Endpoint) -> bool {
	srv.t = t
	l.user_data = srv
	srv.ctx = nloop.Context{
		ext_size         = size_of(^Mock_Conn),
		max_backpressure = 64 * 1024,
		on_open          = Mock_Open,
		on_data          = Mock_Data,
		on_end           = Mock_End,
		on_close         = Mock_Close,
	}
	sock, err := nloop.listen(l, &srv.ctx, ep)
	if err != .None {
		return false
	}
	srv.sock = sock
	return true
}

@(private)
Mock_Start_Unix :: proc(t: ^testing.T, srv: ^Mock_Server, l: ^nloop.Loop, path: string) -> bool {
	srv.t = t
	l.user_data = srv
	srv.ctx = nloop.Context{
		ext_size         = size_of(^Mock_Conn),
		max_backpressure = 64 * 1024,
		on_open          = Mock_Open,
		on_data          = Mock_Data,
		on_end           = Mock_End,
		on_close         = Mock_Close,
	}
	sock, err := nloop.listen_unix(l, &srv.ctx, path)
	if err != .None {
		return false
	}
	srv.sock = sock
	return true
}

@(private)
Mock_Close_Server :: proc(t: ^testing.T, srv: ^Mock_Server, l: ^nloop.Loop, path := "") {
	if srv.sock != 0 {
		nloop.close(l, srv.sock)
		srv.sock = 0
	}
	start := time.tick_now()
	for srv.closed < srv.accepted && time.tick_diff(start, time.tick_now()) < 5 * time.Second {
		_ = nloop.loop_run_once(l, 10)
	}
	testing.expect_value(t, srv.closed, srv.accepted)
	if len(path) > 0 {
		_ = os.remove(path)
	}
}
