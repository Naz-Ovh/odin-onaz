package mysql

import "core:net"
import "core:testing"
import "core:thread"

Driver_Test_Server :: struct {
	listen:    net.TCP_Socket,
	err:       Error,
	got_insert: bool,
	got_select: bool,
	got_quit:  bool,
}

dts_recv_exact :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
	got := 0
	for got < len(buf) {
		n, err := net.recv_tcp(sock, buf[got:])
		if err != .None || n <= 0 {
			return false
		}
		got += n
	}
	return true
}

dts_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != .None || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

dts_send_packet :: proc(sock: net.TCP_Socket, payload: []u8, seq: u8) -> bool {
	buf: [1024]u8 = {}
	w, _, perr := packet_write(buf[:], payload, seq)
	if perr != .None {
		return false
	}
	return dts_send_all(sock, buf[:w])
}

dts_read_packet :: proc(sock: net.TCP_Socket, payload: []u8) -> (length: int, seq: u8, ok: bool) {
	hdr: [4]u8 = {}
	if !dts_recv_exact(sock, hdr[:]) {
		return 0, 0, false
	}
	h, hok := decode_packet_header(hdr[:])
	if !hok || h.length > len(payload) {
		return 0, 0, false
	}
	if h.length > 0 && !dts_recv_exact(sock, payload[:h.length]) {
		return 0, 0, false
	}
	return h.length, h.seq, true
}

driver_server_worker :: proc(raw_data: rawptr) {
	st := (^Driver_Test_Server)(raw_data)
	client, _, aerr := net.accept_tcp(st.listen)
	if aerr != nil {
		st.err = .IO_Error
		return
	}
	defer net.close(client)
	sp := test_scramble()
	gpl: [256]u8 = {}
	g := build_greeting(gpl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	if !dts_send_packet(client, g, 0) {
		st.err = .IO_Error
		return
	}
	client_pl: [1024]u8 = {}
	if _, hseq, hok := dts_read_packet(client, client_pl[:]); !hok || hseq != 1 {
		st.err = .Protocol_Error
		return
	}
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	if !dts_send_packet(client, okp, 2) {
		st.err = .IO_Error
		return
	}
	for {
		plen, pseq, pok := dts_read_packet(client, client_pl[:])
		if !pok {
			st.err = .IO_Error
			return
		}
		if pseq != 0 || plen < 1 {
			st.err = .Sequence_Mismatch
			return
		}
		switch client_pl[0] {
		case 0x03:
			sql := string(client_pl[1:plen])
			if sql == "SELECT 1" {
				st.got_select = true
				seq := u8(1)
				cc: [1]u8 = {1}
				if !dts_send_packet(client, cc[:], seq) { st.err = .IO_Error; return }
				seq += 1
				colp: [128]u8 = {}
				col := build_col_def(colp[:], "one", .Longlong, 0, 0)
				if !dts_send_packet(client, col, seq) { st.err = .IO_Error; return }
				seq += 1
				eofp: [16]u8 = {}
				if !dts_send_packet(client, make_eof_payload(eofp[:], 0, SERVER_STATUS_AUTOCOMMIT), seq) { st.err = .IO_Error; return }
				seq += 1
				rowp: [16]u8 = {}
				n, _ := write_lenenc_str(rowp[:], as_bytes("1"))
				if !dts_send_packet(client, rowp[:n], seq) { st.err = .IO_Error; return }
				seq += 1
				if !dts_send_packet(client, make_eof_payload(eofp[:], 0, SERVER_STATUS_AUTOCOMMIT), seq) { st.err = .IO_Error; return }
			} else {
				st.got_insert = true
				ok2: [32]u8 = {}
				msg := make_ok_payload(ok2[:], 3, 0, SERVER_STATUS_AUTOCOMMIT, 0)
				if !dts_send_packet(client, msg, 1) { st.err = .IO_Error; return }
			}
		case 0x01:
			st.got_quit = true
			return
		case:
			st.err = .Protocol_Error
			return
		}
	}
}

@(test)
test_blocking_driver_connect_exec_query_all_close :: proc(t: ^testing.T) {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil, "listen")
	if lerr != nil {
		return
	}
	defer net.close(listen)
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound endpoint")
	if eperr != nil {
		return
	}
	st := Driver_Test_Server{listen = listen}
	worker := thread.create_and_start_with_data(cast(rawptr)&st, driver_server_worker)
	testing.expect(t, worker != nil, "worker thread")
	if worker == nil {
		return
	}
	worker_joined := false
	defer {
		if !worker_joined {
			thread.join(worker)
		}
		thread.destroy(worker)
	}
	cfg := Client_Config{user = "u", password = "p"}
	conn, cerr := connect("127.0.0.1", ep.port, cfg)
	testing.expect_value(t, cerr, Error.None)
	if conn == nil {
		return
	}
	testing.expect_value(t, exec(conn, "INSERT INTO t VALUES (1)"), Error.None)
	res, qerr := query_all(conn, "SELECT 1")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(res.columns), 1)
	testing.expect_value(t, res.columns[0].name, "one")
	testing.expect_value(t, len(res.rows), 1)
	if len(res.rows) == 1 && len(res.rows[0]) == 1 {
		testing.expect_value(t, string(res.rows[0][0].bytes), "1")
	}
	testing.expect_value(t, conn.last_err.code, u16(0))
	query_result_destroy(&res)
	close(conn)
	thread.join(worker)
	worker_joined = true
	testing.expect_value(t, st.err, Error.None)
	testing.expect(t, st.got_insert && st.got_select && st.got_quit, "server exchanges")
}
