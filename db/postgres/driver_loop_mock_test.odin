// In-process mock PostgreSQL 18+ 3.2 server for async net/loop driver tests.
package postgres

import "core:crypto"
import "core:crypto/hmac"
import "core:crypto/pbkdf2"
import "core:crypto/sha2"
import "core:encoding/base64"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import nloop "onaz:net/loop"

@(private)
MOCK_RECV_MAX :: 8192

@(private)
Mock_Phase :: enum u8 {
	Startup,
	SASL_First,
	SASL_Final,
	Ready,
}

@(private)
Mock_Conn :: struct {
	srv:                  ^Mock_Server,
	id:                   int,
	recv:                 [MOCK_RECV_MAX]u8,
	recv_len:             int,
	phase:                Mock_Phase,
	client_first:         [1024]u8,
	client_first_len:     int,
	client_bare_off:      int,
	server_first:         [512]u8,
	server_first_len:     int,
	sasl_final:           [96]u8,
	sasl_final_len:       int,
}

@(private)
Mock_Server :: struct {
	t:          ^testing.T,
	sock:       nloop.Socket,
	ctx:        nloop.Context,
	next_id:    int,
	accepted:   int,
	closed:     int,
	queries:    int,
	discards:   int,
	scram_ok:   bool,
	last_query: [64]u8,
	last_query_len: int,
}

@(private)
Mock_Append :: proc(dst: []u8, pos: ^int, src: string) -> bool {
	b := transmute([]u8)src
	if pos^ + len(b) > len(dst) {
		return false
	}
	copy(dst[pos^:pos^ + len(b)], b)
	pos^ += len(b)
	return true
}

@(private)
Mock_Scram_First :: proc(mc: ^Mock_Conn, first: []u8) -> bool {
	if len(first) == 0 || len(first) > len(mc.client_first) {
		return false
	}
	copy(mc.client_first[:], first)
	mc.client_first_len = len(first)
	first_s := string(first)
	c1 := -1
	c2 := -1
	for b, i in first {
		if b == ',' {
			if c1 < 0 {
				c1 = i
			} else if c2 < 0 {
				c2 = i
				break
			}
		}
	}
	if c1 < 0 || c2 < 0 {
		return false
	}
	mc.client_bare_off = c2 + 1
	bare := first_s[mc.client_bare_off:]
	rpos := -1
	for i in 0 ..< len(bare) - 2 {
		if bare[i] == ',' && bare[i + 1] == 'r' && bare[i + 2] == '=' {
			rpos = i
			break
		}
	}
	if rpos < 0 {
		return false
	}
	nonce := bare[rpos + 3:]
	full: [256]u8
	fn := 0
	if !Mock_Append(full[:], &fn, nonce) || !Mock_Append(full[:], &fn, "SRV") {
		return false
	}
	pos := 0
	if !Mock_Append(mc.server_first[:], &pos, "r=") ||
	   !Mock_Append(mc.server_first[:], &pos, string(full[:fn])) ||
	   !Mock_Append(mc.server_first[:], &pos, ",s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096") {
		return false
	}
	mc.server_first_len = pos
	return true
}

@(private)
Mock_Scram_Final :: proc(mc: ^Mock_Conn, final: []u8) -> (server_final: string, ok: bool) {
	pos := len(final)
	for i := len(final) - 3; i >= 0; i -= 1 {
		if final[i] == ',' && final[i + 1] == 'p' && final[i + 2] == '=' {
			pos = i
			break
		}
	}
	if pos >= len(final) {
		return "", false
	}
	final_proof := final[pos + 3:]
	proof: [64]u8
	proof_len, derr := base64.decode_into_buf(proof[:], string(final_proof), options = {.Strict})
	if derr != nil || len(proof_len) != 32 {
		return "", false
	}
	auth: [2048]u8
	an := 0
	if !Mock_Append(auth[:], &an, string(mc.client_first[mc.client_bare_off:mc.client_first_len])) ||
	   !Mock_Append(auth[:], &an, ",") ||
	   !Mock_Append(auth[:], &an, string(mc.server_first[:mc.server_first_len])) ||
	   !Mock_Append(auth[:], &an, ",") ||
	   !Mock_Append(auth[:], &an, string(final[:pos])) {
		return "", false
	}
	salt: [64]u8
	salt_len, serr := base64.decode_into_buf(
		salt[:],
		"W22ZaJ0SNY7soEsUEjb6gQ==",
		options = {.Strict},
	)
	if serr != nil {
		return "", false
	}
	salted: [32]u8
	client_key: [32]u8
	stored: [32]u8
	client_sig: [32]u8
	recovered: [32]u8
	check: [32]u8
	server_key: [32]u8
	server_sig: [32]u8
	defer crypto.zero_explicit(&salted, size_of(salted))
	defer crypto.zero_explicit(&client_key, size_of(client_key))
	defer crypto.zero_explicit(&server_key, size_of(server_key))
	pbkdf2.derive(.SHA256, transmute([]byte)string("pencil"), salt_len, 4096, salted[:])
	hmac.sum(.SHA256, client_key[:], transmute([]byte)string("Client Key"), salted[:])
	sha: sha2.Context_256
	sha2.init_256(&sha)
	sha2.update(&sha, client_key[:])
	sha2.final(&sha, stored[:])
	hmac.sum(.SHA256, client_sig[:], auth[:an], stored[:])
	for i in 0 ..< 32 {
		recovered[i] = proof[i] ~ client_sig[i]
	}
	sha2.init_256(&sha)
	sha2.update(&sha, recovered[:])
	sha2.final(&sha, check[:])
	for i in 0 ..< 32 {
		if check[i] != stored[i] {
			return "", false
		}
	}
	hmac.sum(.SHA256, server_key[:], transmute([]byte)string("Server Key"), salted[:])
	hmac.sum(.SHA256, server_sig[:], auth[:an], server_key[:])
	enc: [64]u8
	enc_out, eerr := base64.encode_into_buf(enc[:], server_sig[:])
	if eerr != nil {
		return "", false
	}
	op := 0
	_ = Mock_Append(mc.sasl_final[:], &op, "v=")
	_ = Mock_Append(mc.sasl_final[:], &op, string(enc_out))
	mc.sasl_final_len = op
	return string(mc.sasl_final[:op]), true
}

@(private)
Mock_Send :: proc(l: ^nloop.Loop, s: nloop.Socket, data: []u8) -> bool {
	n, err := nloop.write(l, s, data)
	return err == .None && n == len(data)
}

@(private)
Mock_Auth_Ok :: proc(l: ^nloop.Loop, s: nloop.Socket) -> bool {
	out: [dynamic]u8
	defer delete(out)
	st := sb_msg_begin(&out, 'R')
	sb_i32(&out, 0)
	sb_msg_end(&out, st)
	return Mock_Send(l, s, out[:])
}

@(private)
Mock_Startup_Done :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn) -> bool {
	out: [dynamic]u8
	defer delete(out)
	if !Mock_Auth_Ok(l, s) {
		return false
	}
	// Reuse a second buffer for parameters, key and Ready.
	out2: [dynamic]u8
	defer delete(out2)
	sb_param(&out2, "server_version", "18.0")
	sb_param(&out2, "server_version_num", "180000")
	sb_key(&out2, u32(1000 + mc.id), []u8{1, 2, 3, 4})
	sb_ready(&out2)
	return Mock_Send(l, s, out2[:])
}

@(private)
Mock_Send_Sasl_First :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn) -> bool {
	out: [dynamic]u8
	defer delete(out)
	st := sb_msg_begin(&out, 'R')
	sb_i32(&out, 10)
	sb_cstr(&out, "SCRAM-SHA-256")
	sb_u8(&out, 0)
	sb_msg_end(&out, st)
	return Mock_Send(l, s, out[:]) && mc.phase == .SASL_First
}

@(private)
Mock_Send_Sasl_Continue :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn) -> bool {
	out: [dynamic]u8
	defer delete(out)
	st := sb_msg_begin(&out, 'R')
	sb_i32(&out, 11)
	sb_bytes(&out, mc.server_first[:mc.server_first_len])
	sb_msg_end(&out, st)
	return Mock_Send(l, s, out[:])
}

@(private)
Mock_Send_Sasl_Done :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn, final: string) -> bool {
	out: [dynamic]u8
	defer delete(out)
	st := sb_msg_begin(&out, 'R')
	sb_i32(&out, 12)
	sb_bytes(&out, transmute([]u8)string(final))
	sb_msg_end(&out, st)
	if !Mock_Send(l, s, out[:]) {
		return false
	}
	mc.srv.scram_ok = true
	return Mock_Startup_Done(l, s, mc)
}

@(private)
Mock_Simple_Response :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn, sql: string) -> bool {
	out: [dynamic]u8
	defer delete(out)
	if sql == "DISCARD ALL" {
		mc.srv.discards += 1
		st := sb_msg_begin(&out, 'C')
		sb_cstr(&out, "DISCARD ALL")
		sb_msg_end(&out, st)
		sb_ready(&out)
		return Mock_Send(l, s, out[:])
	}
	mc.srv.queries += 1
	qlen := min(len(sql), len(mc.srv.last_query))
	copy(mc.srv.last_query[:], transmute([]u8)sql[:qlen])
	mc.srv.last_query_len = qlen
	if sql == "SELECT 42" {
		ts := sb_msg_begin(&out, 'T')
		sb_i16(&out, 1)
		sb_cstr(&out, "v")
		sb_u32(&out, 0)
		sb_i16(&out, 0)
		sb_u32(&out, OID_INT4)
		sb_i16(&out, 4)
		sb_i32(&out, -1)
		sb_i16(&out, 0)
		sb_msg_end(&out, ts)
		ds := sb_msg_begin(&out, 'D')
		sb_i16(&out, 1)
		sb_i32(&out, 2)
		sb_bytes(&out, []u8{'4', '2'})
		sb_msg_end(&out, ds)
	}
	st := sb_msg_begin(&out, 'C')
	sb_cstr(&out, "SELECT 1")
	sb_msg_end(&out, st)
	sb_ready(&out)
	return Mock_Send(l, s, out[:])
}

@(private)
Mock_Process_Startup :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn) -> (done: bool, ok: bool) {
	if mc.recv_len < 4 {
		return false, true
	}
	mblen, mok := _get_u32_be(mc.recv[:mc.recv_len], 0)
	if !mok || mblen < 8 || mblen > u32(len(mc.recv)) || int(mblen) > mc.recv_len {
		return false, false
	}
	code, _ := _get_u32_be(mc.recv[:int(mblen)], 4)
	if code == 80877103 {
		reply := [1]u8{'N'}
		if !Mock_Send(l, s, reply[:]) {
			return false, false
		}
		Mock_Shift(mc, int(mblen))
		return false, true
	}
	if code != u32(Protocol_Version.V3_2) {
		return false, false
	}
	mc.phase = .SASL_First
	if !Mock_Send_Sasl_First(l, s, mc) {
		return false, false
	}
	Mock_Shift(mc, int(mblen))
	return false, true
}

@(private)
Mock_Message_Step :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn, mtype: u8, body: []u8) -> (closed: bool, ok: bool) {
	switch mtype {
	case 'X':
		nloop.close(l, s)
		mc.recv_len = 0
		return true, true
	case 'p':
		return false, Mock_Handle_Auth(l, s, mc, body)
	case 'Q':
		r := _r_init(body)
		sql, qok := _r_cstr(&r)
		if !qok || !Mock_Simple_Response(l, s, mc, sql) {
			return false, false
		}
		return false, true
	case 'P', 'B', 'D', 'E', 'S', 'H', 'C':
		return false, Mock_Handle_Extended(l, s, mtype)
	case:
		return false, false
	}
}

@(private)
Mock_Handle_Auth :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn, body: []u8) -> bool {
	if mc.phase == .SASL_First {
		r := _r_init(body)
		_, _ = _r_cstr(&r)
		n, _ := _r_i32(&r)
		first, fok := _r_bytes(&r, int(n))
		if !fok || !Mock_Scram_First(mc, first) {
			return false
		}
		mc.phase = .SASL_Final
		return Mock_Send_Sasl_Continue(l, s, mc)
	}
	if mc.phase != .SASL_Final {
		return true
	}
	sf, ok := Mock_Scram_Final(mc, body)
	if !ok {
		return false
	}
	mc.phase = .Ready
	return Mock_Send_Sasl_Done(l, s, mc, sf)
}

@(private)
Mock_Handle_Extended :: proc(l: ^nloop.Loop, s: nloop.Socket, mtype: u8) -> bool {
	out: [dynamic]u8
	defer delete(out)
	switch mtype {
	case 'P':
		st := sb_msg_begin(&out, '1')
		sb_msg_end(&out, st)
	case 'B':
		st := sb_msg_begin(&out, '2')
		sb_msg_end(&out, st)
	case 'D':
		st := sb_msg_begin(&out, 'n')
		sb_msg_end(&out, st)
	case 'E':
		st := sb_msg_begin(&out, 'C')
		sb_cstr(&out, "SELECT 1")
		sb_msg_end(&out, st)
	case 'S':
		sb_ready(&out)
	case 'H':
		return true
	case 'C':
		st := sb_msg_begin(&out, '3')
		sb_msg_end(&out, st)
	case:
		return false
	}
	return Mock_Send(l, s, out[:])
}

@(private)
Mock_Process :: proc(l: ^nloop.Loop, s: nloop.Socket, mc: ^Mock_Conn) -> bool {
	for mc.recv_len > 0 {
		if mc.phase == .Startup {
			done, ok := Mock_Process_Startup(l, s, mc)
			if !ok {
				return false
			}
			if done {
				return true
			}
			continue
		}
		if mc.recv_len < 5 {
			return true
		}
		mtype := mc.recv[0]
		blen, bok := _get_u32_be(mc.recv[:mc.recv_len], 1)
		if !bok || blen < 4 || int(blen) + 1 > mc.recv_len || int(blen) + 1 > len(mc.recv) {
			return false
		}
		total := int(blen) + 1
		closed, ok := Mock_Message_Step(l, s, mc, mtype, mc.recv[5:total])
		if !ok {
			return false
		}
		if closed {
			return true
		}
		Mock_Shift(mc, total)
	}
	return true
}

@(private)
Mock_Shift :: proc(mc: ^Mock_Conn, n: int) {
	rem := mc.recv_len - n
	if rem > 0 {
		copy(mc.recv[:rem], mc.recv[n:mc.recv_len])
	}
	mc.recv_len = rem
}

@(private)
Mock_Open :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	srv := cast(^Mock_Server)l.user_data
	if srv == nil {
		return
	}
	mc := new(Mock_Conn, context.allocator)
	mc.srv = srv
	mc.id = srv.next_id
	srv.next_id += 1
	ext := nloop.socket_ext(l, s)
	if ext != nil {
		(cast(^^Mock_Conn)ext)^ = mc
	}
	srv.accepted += 1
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
	if !Mock_Process(l, s, mc) {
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
		test_must(t, nloop.loop_run_once(l, 10))
	}
	testing.expect_value(t, srv.closed, srv.accepted)
	if len(path) > 0 {
		_ = os.remove(path)
	}
}

