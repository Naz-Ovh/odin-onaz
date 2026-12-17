package mysql

import "core:net"
import "core:testing"
import "core:thread"
import zstd "onaz:compress/zstd"

ZT_SERVER_CAPS :: CAPS_SERVER_ALL | CLIENT_ZSTD_COMPRESSION_ALGORITHM
ZT_SQL :: "SELECT 'abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz0123456789' AS v"
ZT_ROW :: "zstd-wire-compression-row-abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz0123456789"

ZT_Handshake_Info :: struct {
	caps:      u32,
	level:     u8,
	has_level: bool,
	pos:       int,
	ok:        bool,
}

zt_parse_handshake_response :: proc(body: []u8) -> (info: ZT_Handshake_Info) {
	if len(body) < 32 {
		return
	}
	caps, cok := read_u32_le(body[:4])
	if !cok {
		return
	}
	pos := 32
	_, n, uok := read_nul_str(body[pos:])
	if !uok {
		return
	}
	pos += n
	if caps & CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA != 0 {
		_, an, aok := read_lenenc_str(body[pos:])
		if !aok {
			return
		}
		pos += an
	} else if caps & CLIENT_SECURE_CONNECTION != 0 {
		if pos >= len(body) {
			return
		}
		l := int(body[pos])
		pos += 1
		if len(body) - pos < l {
			return
		}
		pos += l
	} else {
		_, n2, ok2 := read_nul_str(body[pos:])
		if !ok2 {
			return
		}
		pos += n2
	}
	if caps & CLIENT_CONNECT_WITH_DB != 0 {
		_, dbn, dbok := read_nul_str(body[pos:])
		if !dbok {
			return
		}
		pos += dbn
	}
	if caps & CLIENT_PLUGIN_AUTH != 0 {
		_, pn, pok := read_nul_str(body[pos:])
		if !pok {
			return
		}
		pos += pn
	}
	if caps & CLIENT_CONNECT_ATTRS != 0 {
		alen, an, aok := read_lenenc_int(body[pos:])
		if !aok {
			return
		}
		pos += an
		if alen > u64(len(body) - pos) {
			return
		}
		pos += int(alen)
	}
	info.caps = caps
	if caps & CLIENT_ZSTD_COMPRESSION_ALGORITHM != 0 {
		if pos >= len(body) {
			return
		}
		info.level = body[pos]
		info.has_level = true
		pos += 1
	}
	info.pos = pos
	info.ok = true
	return
}

zt_new_encoder :: proc(level: int) -> ^zstd.Encoder {
	enc := new(zstd.Encoder)
	if enc == nil {
		return nil
	}
	if zstd.encoder_init(enc, zstd.Encoder_Config{level = level}, context.allocator) != .None {
		free(enc)
		return nil
	}
	return enc
}

zt_free_encoder :: proc(enc: ^zstd.Encoder) {
	if enc == nil {
		return
	}
	zstd.encoder_destroy(enc)
	free(enc)
}

zt_new_decoder :: proc() -> ^zstd.Decoder {
	dec := new(zstd.Decoder)
	if dec == nil {
		return nil
	}
	cfg := zstd.Decoder_Config{max_window_size = ZSTD_MAX_WINDOW_SIZE}
	zstd.decoder_init(dec, cfg, context.allocator)
	return dec
}

zt_free_decoder :: proc(dec: ^zstd.Decoder) {
	if dec == nil {
		return
	}
	zstd.decoder_destroy(dec)
	free(dec)
}

@(test)
test_zstd_handshake_negotiation_and_level :: proc(t: ^testing.T) {
	enc := zt_new_encoder(3)
	testing.expect(t, enc != nil, "encoder init")
	defer zt_free_encoder(enc)
	levels := [?]struct{raw: u8, want: u8}{
		{0, 3},
		{1, 1},
		{2, 2},
		{9, 4},
	}
	for tc in levels {
		cfg := Client_Config{
			user = "u",
			password = "p",
			compress_zstd = true,
			zstd_compression_level = tc.raw,
			connect_attrs = []Connect_Attr{{key = "app", value = "onaz"}},
		}
		c: Core
		testing.expect_value(t, core_init(&c, cfg), Error.None)
		sp := test_scramble()
		gpl: [256]u8 = {}
		g := build_greeting(gpl[:], ZT_SERVER_CAPS, "mysql_native_password", sp[:])
		pkt: [512]u8 = {}
		send: [4096]u8 = {}
		wire := pack_packet(pkt[:], g, 0)
		_, sw, ev, ferr := core_feed(&c, wire, send[:])
		testing.expect_value(t, ferr, Error.None)
		testing.expect(t, sw > 0 && ev.kind == .Need_Flush, "greeting response")
		resp_len, resp_seq, rok := test_header(send[:sw])
		testing.expect(t, rok && resp_seq == 1, "response header")
		info := zt_parse_handshake_response(send[4:4 + resp_len])
		testing.expect(t, info.ok, "parse handshake response")
		testing.expect(t, info.caps & CLIENT_ZSTD_COMPRESSION_ALGORITHM != 0, "zstd flag")
		testing.expect(t, info.caps & CLIENT_COMPRESS == 0, "zlib flag off")
		testing.expect(t, info.has_level && info.level == tc.want, "zstd level byte")
		testing.expect_value(t, info.pos, resp_len)
		testing.expect_value(t, c.compression_mode, Compression_Mode.Zstd)
		testing.expect(t, c.compression_active && c.compress_seq == 0, "zstd active")
		testing.expect(t, c.zstd_encoder == nil && c.zstd_decoder == nil, "lazy codec")
		ok_pl: [32]u8 = {}
		okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
		inner: [64]u8 = {}
		iw := pack_packet(inner[:], okp, 2)
		frame: [256]u8 = {}
		fw, fwerr := compressed_frame_write(frame[:], inner[:len(iw)], 0, .Zstd, nil, enc)
		testing.expect_value(t, fwerr, Error.None)
		_, sw_ok, ev_ok, eok := core_feed(&c, frame[:fw], send[:])
		testing.expect_value(t, eok, Error.None)
		testing.expect(t, sw_ok == 0 && ev_ok.kind == Event_Kind.Ready, "zstd auth ok")
		core_destroy(&c)
	}
}

@(test)
test_zstd_zlib_fallback_and_absent :: proc(t: ^testing.T) {
	cfg := Client_Config{user = "u", password = "p", compress_zstd = true, compress_zlib = true}
	c: Core
	testing.expect_value(t, core_init(&c, cfg), Error.None)
	sp := test_scramble()
	gpl: [256]u8 = {}
	g := build_greeting(gpl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	pkt: [512]u8 = {}
	send: [4096]u8 = {}
	wire := pack_packet(pkt[:], g, 0)
	_, sw, _, ferr := core_feed(&c, wire, send[:])
	testing.expect_value(t, ferr, Error.None)
	resp_len, _, rok := test_header(send[:sw])
	testing.expect(t, rok, "fallback response")
	info := zt_parse_handshake_response(send[4:4 + resp_len])
	testing.expect(t, info.ok, "parse fallback response")
	testing.expect(t, info.caps & CLIENT_ZSTD_COMPRESSION_ALGORITHM == 0, "no zstd flag")
	testing.expect(t, info.caps & CLIENT_COMPRESS != 0, "zlib fallback flag")
	testing.expect(t, !info.has_level && info.pos == resp_len, "no level byte")
	testing.expect_value(t, c.compression_mode, Compression_Mode.Zlib)
	testing.expect(t, c.compression_active && c.zstd_encoder == nil && c.zstd_decoder == nil, "zlib only")
	core_destroy(&c)

	cfg_zstd_only := Client_Config{user = "u", password = "p", compress_zstd = true}
	testing.expect_value(t, core_init(&c, cfg_zstd_only), Error.None)
	g = build_greeting(gpl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	wire = pack_packet(pkt[:], g, 0)
	_, sw, _, ferr = core_feed(&c, wire, send[:])
	testing.expect_value(t, ferr, Error.None)
	resp_len, _, rok = test_header(send[:sw])
	testing.expect(t, rok, "no zstd server response")
	info = zt_parse_handshake_response(send[4:4 + resp_len])
	testing.expect(t, info.ok && info.pos == resp_len, "no compression negotiated")
	testing.expect(t, info.caps & (CLIENT_COMPRESS | CLIENT_ZSTD_COMPRESSION_ALGORITHM) == 0, "compression off")
	testing.expect(t, !info.has_level, "no level byte when absent")
	testing.expect_value(t, c.compression_mode, Compression_Mode.None)
	testing.expect(t, !c.compression_active, "compression inactive")
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	wire = pack_packet(pkt[:], okp, 2)
	_, _, ev, eok := core_feed(&c, wire, send[:])
	testing.expect(t, eok == .None && ev.kind == .Ready, "plain auth ok")
	core_destroy(&c)
}

zt_frame_roundtrip :: proc(
	t: ^testing.T,
	payload: []u8,
	enc: ^zstd.Encoder,
	dec: ^zstd.Decoder,
	expect_compressed: bool,
) {
	bound := compressed_frame_bound(len(payload), .Zstd)
	testing.expect(t, bound > COMPRESSED_HEADER_SIZE, "bound")
	frame := make([]u8, bound, context.allocator)
	defer delete(frame)
	fw, ferr := compressed_frame_write(frame, payload, 9, .Zstd, nil, enc)
	testing.expect_value(t, ferr, Error.None)
	h, hok := decode_compressed_header(frame[:fw])
	testing.expect(t, hok && h.seq == 9, "compressed header")
	if expect_compressed {
		testing.expect(t, h.uncompressed_length == len(payload), "compressed length marker")
		testing.expect(t, h.compressed_length < len(payload), "smaller compressed body")
	} else {
		testing.expect(t, h.uncompressed_length == 0, "raw fallback marker")
		testing.expect_value(t, h.compressed_length, len(payload))
	}
	out := make([dynamic]u8, 0, 0, context.allocator)
	scratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(out)
	defer delete(scratch)
	consumed, seq, rerr := compressed_frame_read(frame[:fw], &out, &scratch, .Zstd, dec)
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, consumed == fw && seq == 9, "frame consumed")
	testing.expect(t, len(out) == len(payload), "roundtrip length")
	testing.expect_value(t, string(out[:]), string(payload))
}

@(test)
test_zstd_frame_roundtrip_payload_classes :: proc(t: ^testing.T) {
	enc := zt_new_encoder(3)
	dec := zt_new_decoder()
	testing.expect(t, enc != nil && dec != nil, "codecs")
	defer zt_free_encoder(enc)
	defer zt_free_decoder(dec)
	small := as_bytes("hello zstd")
	zt_frame_roundtrip(t, small, enc, dec, false)

	big := make([]u8, 4096, context.allocator)
	defer delete(big)
	pattern := as_bytes("mysql zstd compression packet payload ")
	for i in 0 ..< len(big) {
		big[i] = pattern[i % len(pattern)]
	}
	zt_frame_roundtrip(t, big, enc, dec, true)

	noise := make([]u8, 512, context.allocator)
	defer delete(noise)
	state: u32 = 0x12345678
	for i in 0 ..< len(noise) {
		state = state * 1664525 + 1013904223
		noise[i] = u8(state >> 24)
	}
	zt_frame_roundtrip(t, noise, enc, dec, false)
}

@(test)
test_zstd_corrupt_payload_errors :: proc(t: ^testing.T) {
	dec := zt_new_decoder()
	testing.expect(t, dec != nil, "decoder")
	defer zt_free_decoder(dec)
	out := make([dynamic]u8, 0, 0, context.allocator)
	scratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(out)
	defer delete(scratch)

	bad: [32]u8 = {}
	testing.expect(t, encode_compressed_header(bad[:], 8, 128, 0), "corrupt header")
	for i in 0 ..< 8 {
		bad[COMPRESSED_HEADER_SIZE + i] = u8(0xa0 + i)
	}
	_, _, rerr := compressed_frame_read(bad[:COMPRESSED_HEADER_SIZE + 8], &out, &scratch, .Zstd, dec)
	testing.expect_value(t, rerr, Error.Protocol_Error)

	enc := zt_new_encoder(3)
	testing.expect(t, enc != nil, "encoder")
	defer zt_free_encoder(enc)
	valid := make([]u8, compressed_frame_bound(512, .Zstd), context.allocator)
	defer delete(valid)
	raw := make([]u8, 512, context.allocator)
	defer delete(raw)
	for i in 0 ..< len(raw) {
		raw[i] = u8(i % 7)
	}
	fw, fwerr := compressed_frame_write(valid, raw, 0, .Zstd, nil, enc)
	testing.expect_value(t, fwerr, Error.None)
	corrupt := make([]u8, fw, context.allocator)
	defer delete(corrupt)
	copy(corrupt, valid[:fw])
	corrupt[COMPRESSED_HEADER_SIZE] = 0x00
	corrupt[COMPRESSED_HEADER_SIZE + 1] = 0x00
	_, _, cerr := compressed_frame_read(corrupt, &out, &scratch, .Zstd, dec)
	testing.expect_value(t, cerr, Error.Protocol_Error)

	clear(&out)
	_, _, terr := compressed_frame_read(valid[:fw - 1], &out, &scratch, .Zstd, dec)
	testing.expect_value(t, terr, Error.Need_More_Data)
	_, _, nerr := compressed_frame_read(valid[:fw], &out, &scratch, .Zstd, nil)
	testing.expect_value(t, nerr, Error.Invalid_Argument)
}

ZT_Server :: struct {
	listen:    net.TCP_Socket,
	err:       Error,
	zstd_level: u8,
	got_query: bool,
	got_quit:  bool,
}

zt_recv_exact :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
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

zt_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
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

zt_server_send_packet :: proc(sock: net.TCP_Socket, payload: []u8, seq: u8) -> bool {
	buf: [1024]u8 = {}
	w, _, perr := packet_write(buf[:], payload, seq)
	if perr != .None {
		return false
	}
	return zt_send_all(sock, buf[:w])
}

zt_server_send_zstd_frame :: proc(
	sock: net.TCP_Socket,
	enc: ^zstd.Encoder,
	payload: []u8,
	inner_seq: u8,
	comp_seq: u8,
) -> bool {
	inner: [1024]u8 = {}
	iw := pack_packet(inner[:], payload, inner_seq)
	bound := compressed_frame_bound(len(iw), .Zstd)
	if bound <= COMPRESSED_HEADER_SIZE || bound > 4096 {
		return false
	}
	frame: [4096]u8 = {}
	fw, ferr := compressed_frame_write(frame[:bound], inner[:len(iw)], comp_seq, .Zstd, nil, enc)
	if ferr != .None {
		return false
	}
	return zt_send_all(sock, frame[:fw])
}

zt_server_read_zstd_frame :: proc(
	sock: net.TCP_Socket,
	dec: ^zstd.Decoder,
	out: []u8,
) -> (
	n: int,
	comp_seq: u8,
	ok: bool,
) {
	hdr: [COMPRESSED_HEADER_SIZE]u8 = {}
	if !zt_recv_exact(sock, hdr[:]) {
		return 0, 0, false
	}
	h, hok := decode_compressed_header(hdr[:])
	if !hok || h.compressed_length > 2048 {
		return 0, 0, false
	}
	body: [2048]u8 = {}
	if h.compressed_length > 0 && !zt_recv_exact(sock, body[:h.compressed_length]) {
		return 0, 0, false
	}
	if h.uncompressed_length == 0 {
		if h.compressed_length > len(out) {
			return 0, 0, false
		}
		copy(out[:h.compressed_length], body[:h.compressed_length])
		return h.compressed_length, h.seq, true
	}
	if h.uncompressed_length > len(out) {
		return 0, 0, false
	}
	w, derr := zstd.decompress_into(dec, out[:h.uncompressed_length], body[:h.compressed_length])
	if derr != .None || w != h.uncompressed_length {
		return 0, 0, false
	}
	return w, h.seq, true
}

zt_server_send_result :: proc(sock: net.TCP_Socket, enc: ^zstd.Encoder) -> bool {
	cc: [1]u8 = {1}
	if !zt_server_send_zstd_frame(sock, enc, cc[:], 1, 1) { return false }
	colp: [128]u8 = {}
	col := build_col_def(colp[:], "v", .Longlong, 0, 0)
	if !zt_server_send_zstd_frame(sock, enc, col, 2, 2) { return false }
	eofp: [16]u8 = {}
	eof := make_eof_payload(eofp[:], 0, SERVER_STATUS_AUTOCOMMIT)
	if !zt_server_send_zstd_frame(sock, enc, eof, 3, 3) { return false }
	rowp: [256]u8 = {}
	rn, _ := write_lenenc_str(rowp[:], as_bytes(ZT_ROW))
	if !zt_server_send_zstd_frame(sock, enc, rowp[:rn], 4, 4) { return false }
	return zt_server_send_zstd_frame(sock, enc, eof, 5, 5)
}

zt_server_worker :: proc(raw_data: rawptr) {
	st := (^ZT_Server)(raw_data)
	client, _, aerr := net.accept_tcp(st.listen)
	if aerr != nil {
		st.err = .IO_Error
		return
	}
	defer net.close(client)
	enc := zt_new_encoder(3)
	if enc == nil {
		st.err = .Out_Of_Memory
		return
	}
	defer zt_free_encoder(enc)
	dec := zt_new_decoder()
	if dec == nil {
		st.err = .Out_Of_Memory
		return
	}
	defer zt_free_decoder(dec)
	sp := test_scramble()
	gpl: [256]u8 = {}
	g := build_greeting(gpl[:], ZT_SERVER_CAPS, "mysql_native_password", sp[:])
	if !zt_server_send_packet(client, g, 0) {
		st.err = .IO_Error
		return
	}
	hdr: [4]u8 = {}
	if !zt_recv_exact(client, hdr[:]) {
		st.err = .IO_Error
		return
	}
	h, hok := decode_packet_header(hdr[:])
	if !hok || h.length > 2048 {
		st.err = .Protocol_Error
		return
	}
	hs: [2048]u8 = {}
	if h.length > 0 && !zt_recv_exact(client, hs[:h.length]) {
		st.err = .IO_Error
		return
	}
	info := zt_parse_handshake_response(hs[:h.length])
	if !info.ok || !info.has_level || info.caps & CLIENT_ZSTD_COMPRESSION_ALGORITHM == 0 {
		st.err = .Protocol_Error
		return
	}
	st.zstd_level = info.level
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	if !zt_server_send_zstd_frame(client, enc, okp, 2, 0) {
		st.err = .IO_Error
		return
	}
	for {
		inner: [2048]u8 = {}
		n, cseq, rok := zt_server_read_zstd_frame(client, dec, inner[:])
		if !rok {
			st.err = .IO_Error
			return
		}
		ph, phok := decode_packet_header(inner[:n])
		if !phok || n < PACKET_HEADER_SIZE || ph.length > n - PACKET_HEADER_SIZE {
			st.err = .Protocol_Error
			return
		}
		pl := inner[PACKET_HEADER_SIZE:PACKET_HEADER_SIZE + ph.length]
		if len(pl) < 1 || ph.seq != 0 {
			st.err = .Protocol_Error
			return
		}
		switch pl[0] {
		case 0x03:
			if cseq != 0 || string(pl[1:]) != ZT_SQL {
				st.err = .Protocol_Error
				return
			}
			st.got_query = true
			if !zt_server_send_result(client, enc) {
				st.err = .IO_Error
				return
			}
		case 0x01:
			if cseq != 0 {
				st.err = .Sequence_Mismatch
				return
			}
			st.got_quit = true
			return
		case:
			st.err = .Protocol_Error
			return
		}
	}
}

@(test)
test_zstd_mock_server_handshake_and_query :: proc(t: ^testing.T) {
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
	st := ZT_Server{listen = listen}
	worker := thread.create_and_start_with_data(cast(rawptr)&st, zt_server_worker)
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
	cfg := Client_Config{
		user = "u",
		password = "p",
		compress_zstd = true,
		compress_zlib = true,
		zstd_compression_level = 3,
	}
	conn, cerr := connect("127.0.0.1", ep.port, cfg)
	testing.expect_value(t, cerr, Error.None)
	if conn == nil {
		return
	}
	res, qerr := query_all(conn, ZT_SQL)
	testing.expect_value(t, qerr, Error.None)
	testing.expect(t, len(res.columns) == 1 && res.columns[0].name == "v", "column")
	testing.expect(t, len(res.rows) == 1 && len(res.rows[0]) == 1, "row shape")
	if len(res.rows) == 1 && len(res.rows[0]) == 1 {
		testing.expect_value(t, string(res.rows[0][0].bytes), ZT_ROW)
	}
	query_result_destroy(&res)
	close(conn)
	thread.join(worker)
	worker_joined = true
	testing.expect_value(t, st.err, Error.None)
	testing.expect(t, st.got_query && st.got_quit, "zstd query and quit")
	testing.expect_value(t, st.zstd_level, u8(3))
}
