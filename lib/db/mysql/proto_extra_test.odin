package mysql

import "core:compress/deflate"
import "core:testing"

@(test)
test_local_infile_behavior :: proc(t: ^testing.T) {
	cfg := Client_Config{user = "u", password = "p"}
	c: Core
	handshake_ready(t, &c, cfg)
	send: [4096]u8 = {}
	_, werr := write_query(&c, send[:], "LOAD DATA LOCAL INFILE 'secret' INTO TABLE t")
	testing.expect_value(t, werr, Error.None)
	pkt: [512]u8 = {}
	pl: [128]u8 = {}
	pl[0] = 0xfb
	copy(pl[1:], "secret.txt")
	_, sw, _, err := core_feed(&c, pack_packet(pkt[:], pl[:1 + len("secret.txt")], 1), send[:])
	testing.expect_value(t, err, Error.Local_Infile_Disabled)
	testing.expect_value(t, sw, 0)
	testing.expect_value(t, c.state, Core_State.Failed)
	core_destroy(&c)

	cfg_allow := Client_Config{user = "u", password = "p", allow_load_data_local = true}
	handshake_ready(t, &c, cfg_allow)
	_, werr = write_query(&c, send[:], "LOAD DATA LOCAL INFILE 'x' INTO TABLE t")
	testing.expect_value(t, werr, Error.None)
	wire := pack_packet(pkt[:], pl[:1 + len("secret.txt")], 1)
	_, _, ev, ev_err := core_feed(&c, wire, send[:])
	testing.expect_value(t, ev_err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.None)
	testing.expect_value(t, ev.local_infile, "secret.txt")
	testing.expect_value(t, c.state, Core_State.Local_Infile)
	data := as_bytes("ROW1\n")
	bw, lerr := write_local_infile_data(&c, send[:], data)
	testing.expect_value(t, lerr, Error.None)
	testing.expect(t, bw == 4 + len(data), "local data packet")
	bw, lerr = write_local_infile_end(&c, send[:])
	testing.expect_value(t, lerr, Error.None)
	testing.expect(t, bw == 4, "local end packet")
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 1, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	_, _, ev, ev_err = core_feed(&c, pack_packet(pkt[:], okp, 4), send[:])
	testing.expect(t, ev_err == .None && ev.kind == .OK, "local infile done")
	core_destroy(&c)
}

@(test)
test_zlib_compression_roundtrip :: proc(t: ^testing.T) {
	payload := as_bytes("select 012345678901234567890123456789012345 select 012345678901234567890123456789012345 select 012345678901234567890123456789012345")
	deflater := new(deflate.Deflate)
	defer free(deflater)
	bound := compressed_frame_bound(len(payload))
	frame := make([]u8, bound, context.allocator)
	defer delete(frame)
	fw, ferr := compressed_frame_write(frame, payload, 0, .Zlib, deflater)
	testing.expect(t, ferr == .None && fw > 7 && fw < len(payload), "zlib compress")
	out := make([dynamic]u8, 0, 0, context.allocator)
	scratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(out)
	defer delete(scratch)
	consumed, fseq, rerr := compressed_frame_read(frame[:fw], &out, &scratch, .Zlib)
	testing.expect(t, rerr == .None && consumed == fw && fseq == 0, "zlib decompress")
	testing.expect_value(t, string(out[:]), string(payload))

	c: Core
	cmp_cfg := Client_Config{user = "u", password = "p", compress_zlib = true}
	testing.expect_value(t, core_init(&c, cmp_cfg), Error.None)
	defer core_destroy(&c)
	sp := test_scramble()
	gpl: [256]u8 = {}
	g := build_greeting(gpl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	wpkt: [512]u8 = {}
	wsend: [4096]u8 = {}
	gwire := pack_packet(wpkt[:], g, 0)
	_, sw_g, _, err_g := core_feed(&c, gwire, wsend[:])
	testing.expect(t, err_g == .None && sw_g > 0, "compress greeting")
	resp_len, _, _ := test_header(wsend[:sw_g])
	body := wsend[4:4 + resp_len]
	caps, _ := read_u32_le(body[:4])
	testing.expect(t, caps & CLIENT_COMPRESS != 0, "compress negotiated")
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	inner := pack_packet(wpkt[:], okp, 2)
	aframe := make([]u8, compressed_frame_bound(len(inner)), context.allocator)
	defer delete(aframe)
	afw, aferr := compressed_frame_write(aframe, inner, 0, .Zlib, deflater)
	testing.expect_value(t, aferr, Error.None)
	_, sw_ok, ev_ok, err_ok := core_feed(&c, aframe[:afw], wsend[:])
	testing.expect_value(t, err_ok, Error.None)
	testing.expect_value(t, sw_ok, 0)
	testing.expect_value(t, ev_ok.kind, Event_Kind.Ready)
	qw, qerr := write_query(&c, wsend[:], "SELECT 1")
	testing.expect_value(t, qerr, Error.None)
	fh, fhok := decode_compressed_header(wsend[:qw])
	testing.expect(t, fhok && fh.seq == 0, "compressed command header")
	qout := make([dynamic]u8, 0, 0, context.allocator)
	qscratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(qout)
	defer delete(qscratch)
	qc, qseq, qrerr := compressed_frame_read(wsend[:qw], &qout, &qscratch, .Zlib)
	testing.expect(t, qrerr == .None && qc == qw && qseq == 0, "command decompress")
	qplen, qpseq, qhok := test_header(qout[:])
	testing.expect(t, qhok && qpseq == 0 && qout[4] == 0x03, "inner query packet")
	testing.expect_value(t, string(qout[5:4 + qplen]), "SELECT 1")
}

@(test)
test_tls_ssl_request :: proc(t: ^testing.T) {
	c: Core
	tls_cfg := Client_Config{user = "u", password = "p", use_tls = true}
	tls_cfg.tls_config.server_name = "localhost"
	tls_cfg.tls_config.insecure_skip_verify = true
	testing.expect_value(t, core_init(&c, tls_cfg), Error.None)
	defer core_destroy(&c)
	sp := test_scramble()
	gpl: [256]u8 = {}
	g := build_greeting(gpl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	wpkt: [512]u8 = {}
	wsend: [4096]u8 = {}
	gwire := pack_packet(wpkt[:], g, 0)
	_, sw, ev, err := core_feed(&c, gwire, wsend[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Need_TLS)
	testing.expect(t, sw > 36, "SSLRequest plus ClientHello")
	ssl_len, ssl_seq, sok := test_header(wsend[:])
	testing.expect(t, sok && ssl_seq == 1 && ssl_len == 32, "SSLRequest header")
	ssl_caps, _ := read_u32_le(wsend[4:8])
	testing.expect(t, ssl_caps & CLIENT_SSL != 0, "SSL capability")
	testing.expect_value(t, wsend[4 + 32], u8(0x16))
	testing.expect_value(t, wsend[4 + 32 + 1], u8(0x03))
}
