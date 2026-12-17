package mysql

import "core:crypto/ed25519"
import "core:crypto/legacy/sha1"
import "core:crypto/rsa"
import "core:crypto/sha2"
import "core:crypto/x509"
import "core:encoding/pem"
import "core:testing"

CAPS_SERVER_ALL :: CLIENT_LONG_PASSWORD | CLIENT_LONG_FLAG | CLIENT_CONNECT_WITH_DB |
	CLIENT_COMPRESS | CLIENT_LOCAL_FILES | CLIENT_PROTOCOL_41 | CLIENT_TRANSACTIONS |
	CLIENT_SECURE_CONNECTION | CLIENT_MULTI_STATEMENTS | CLIENT_MULTI_RESULTS |
	CLIENT_PLUGIN_AUTH | CLIENT_CONNECT_ATTRS | CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA |
	CLIENT_SSL

test_header :: proc(data: []u8) -> (int, u8, bool) {
	h, ok := decode_packet_header(data)
	return h.length, h.seq, ok
}

as_bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

test_scramble :: proc() -> [20]u8 {
	s: [20]u8 = ---
	for i in 0 ..< 20 {
		s[i] = u8(i + 1)
	}
	return s
}

pack_packet :: #force_inline proc(dst: []u8, payload: []u8, seq: u8) -> []u8 {
	w, _, err := packet_write(dst, payload, seq)
	assert(err == .None)
	return dst[:w]
}

build_greeting :: proc(dst: []u8, caps: u32, plugin: string, scramble: []u8) -> []u8 {
	p := 0
	dst[p] = 10
	p += 1
	ver := "8.0.36-test"
	copy(dst[p:], ver)
	p += len(ver)
	dst[p] = 0
	p += 1
	write_u32_le(dst[p:p + 4], 1234)
	p += 4
	copy(dst[p:p + 8], scramble[:8])
	p += 8
	dst[p] = 0
	p += 1
	write_u16_le(dst[p:p + 2], u16(caps & 0xffff))
	p += 2
	dst[p] = 45
	p += 1
	write_u16_le(dst[p:p + 2], SERVER_STATUS_AUTOCOMMIT)
	p += 2
	write_u16_le(dst[p:p + 2], u16(caps >> 16))
	p += 2
	auth_len := len(scramble) + 1
	if caps & CLIENT_PLUGIN_AUTH != 0 {
		dst[p] = u8(auth_len)
		p += 1
	}
	for _ in 0 ..< 10 {
		dst[p] = 0
		p += 1
	}
	if caps & CLIENT_SECURE_CONNECTION != 0 {
		plen := max(13, auth_len - 8)
		for _ in 0 ..< plen {
			dst[p] = 0
			p += 1
		}
		rem := scramble[8:]
		copy(dst[p - plen:], rem)
	}
	if caps & CLIENT_PLUGIN_AUTH != 0 {
		copy(dst[p:], plugin)
		p += len(plugin)
		dst[p] = 0
		p += 1
	}
	return dst[:p]
}

make_ok_payload :: proc(dst: []u8, affected, last: u64, status, warnings: u16) -> []u8 {
	p := 0
	dst[p] = 0x00
	p += 1
	n, _ := write_lenenc_int(dst[p:], affected)
	p += n
	n, _ = write_lenenc_int(dst[p:], last)
	p += n
	write_u16_le(dst[p:p + 2], status)
	p += 2
	write_u16_le(dst[p:p + 2], warnings)
	p += 2
	return dst[:p]
}

make_eof_payload :: proc(dst: []u8, warnings, status: u16) -> []u8 {
	dst[0] = 0xfe
	write_u16_le(dst[1:3], warnings)
	write_u16_le(dst[3:5], status)
	return dst[:5]
}

build_col_def :: proc(dst: []u8, name: string, typ: Column_Type, flags: u16, decimals: u8) -> []u8 {
	p := 0
	fields := [6]string{"def", "", "t", "t", name, name}
	for f in fields {
		n, _ := write_lenenc_str(dst[p:], transmute([]u8)f)
		p += n
	}
	dst[p] = 0x0c
	p += 1
	write_u16_le(dst[p:p + 2], 45)
	p += 2
	write_u32_le(dst[p:p + 4], 1024)
	p += 4
	dst[p] = u8(typ)
	p += 1
	write_u16_le(dst[p:p + 2], flags)
	p += 2
	dst[p] = decimals
	p += 1
	dst[p] = 0
	dst[p + 1] = 0
	p += 2
	return dst[:p]
}

handshake_ready :: proc(t: ^testing.T, c: ^Core, cfg: Client_Config, plugin := "mysql_native_password") {
	testing.expect_value(t, core_init(c, cfg), Error.None)
	scramble := test_scramble()
	pl: [256]u8 = {}
	g := build_greeting(pl[:], CAPS_SERVER_ALL, plugin, scramble[:])
	pkt := new([512]u8, context.allocator)
	defer free(pkt)
	send: [4096]u8 = {}
	wire := pack_packet(pkt[:], g, 0)
	consumed, sw, ev, err := core_feed(c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, consumed, len(wire))
	testing.expect(t, sw > 0, "handshake response written")
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	ok_wire := pack_packet(pkt[:], okp, 2)
	consumed, sw, ev, err = core_feed(c, ok_wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, consumed, len(ok_wire))
	testing.expect_value(t, sw, 0)
	testing.expect_value(t, ev.kind, Event_Kind.Ready)
	testing.expect_value(t, c.state, Core_State.Ready)
}

@(test)
test_handshake_native_capabilities_and_attrs :: proc(t: ^testing.T) {
	cfg := Client_Config{
		user = "alice",
		password = "secret",
		database = "appdb",
		connect_attrs = []Connect_Attr{{key = "app", value = "onaz"}},
	}
	c: Core
	testing.expect_value(t, core_init(&c, cfg), Error.None)
	defer core_destroy(&c)
	scramble := test_scramble()
	pl: [256]u8 = {}
	g := build_greeting(pl[:], CAPS_SERVER_ALL, "mysql_native_password", scramble[:])
	pkt: [512]u8 = {}
	send: [4096]u8 = {}
	wire := pack_packet(pkt[:], g, 0)
	consumed, sw, ev, err := core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, consumed, len(wire))
	testing.expect_value(t, sw > 0, true)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	testing.expect_value(t, core_server_version(&c), "8.0.36-test")
	testing.expect_value(t, core_auth_plugin(&c), "mysql_native_password")

	resp_len, resp_seq, rok := test_header(send[:sw])
	testing.expect(t, rok, "response header")
	testing.expect_value(t, resp_seq, u8(1))
	body := send[4:4 + resp_len]
	pos := 0
	caps, _ := read_u32_le(body[pos:pos + 4])
	pos += 4
	testing.expect(t, caps & CLIENT_PROTOCOL_41 != 0, "protocol 41")
	testing.expect(t, caps & CLIENT_CONNECT_WITH_DB != 0, "connect db")
	testing.expect(t, caps & CLIENT_CONNECT_ATTRS != 0, "connect attrs")
	testing.expect(t, caps & CLIENT_PLUGIN_AUTH != 0, "plugin auth")
	testing.expect(t, caps & CLIENT_SECURE_CONNECTION != 0, "secure")
	testing.expect(t, caps & CLIENT_MULTI_RESULTS == 0, "multi results off")
	testing.expect(t, caps & CLIENT_COMPRESS == 0, "compress off")
	testing.expect(t, caps & CLIENT_SSL == 0, "ssl off")
	testing.expect(t, caps & CLIENT_LOCAL_FILES == 0, "local infile off by default")
	max_pkt, _ := read_u32_le(body[pos:pos + 4])
	pos += 4
	testing.expect_value(t, max_pkt, u32(0x01000000))
	testing.expect_value(t, body[pos], u8(45))
	pos += 1 + 23
	user_bytes, user_step, uok := read_nul_str(body[pos:])
	pos += user_step
	testing.expect(t, uok, "user nul")
	testing.expect_value(t, string(user_bytes), "alice")
	auth_bytes, auth_step, aok := read_lenenc_str(body[pos:])
	pos += auth_step
	testing.expect(t, aok, "auth lenenc")
	expected: [20]u8 = {}
	n, exp_ok := auth_native_password("secret", scramble[:], expected[:])
	testing.expect(t, exp_ok && n == 20, "native expected")
	testing.expect(t, len(auth_bytes) == 20, "auth len")
	testing.expect_value(t, string(auth_bytes), string(expected[:20]))
	db_bytes, db_step, dok := read_nul_str(body[pos:])
	pos += db_step
	testing.expect(t, dok, "db nul")
	testing.expect_value(t, string(db_bytes), "appdb")
	plugin_bytes, plugin_step, pok := read_nul_str(body[pos:])
	pos += plugin_step
	testing.expect(t, pok, "plugin nul")
	testing.expect_value(t, string(plugin_bytes), "mysql_native_password")
	attrs_len, alen_step, alok := read_lenenc_int(body[pos:])
	pos += alen_step
	testing.expect(t, alok, "attrs len")
	testing.expect_value(t, int(attrs_len), len(body) - pos)
	key_bytes, key_step, kok := read_lenenc_str(body[pos:])
	pos += key_step
	testing.expect(t, kok, "attr key")
	testing.expect_value(t, string(key_bytes), "app")
	val_bytes, val_step, vok := read_lenenc_str(body[pos:])
	pos += val_step
	testing.expect(t, vok, "attr val")
	testing.expect_value(t, string(val_bytes), "onaz")
	testing.expect_value(t, pos, len(body))

	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 5, 9, SERVER_STATUS_AUTOCOMMIT, 1)
	ok_wire := pack_packet(pkt[:], okp, 2)
	consumed, sw, ev, err = core_feed(&c, ok_wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, consumed, len(ok_wire))
	testing.expect_value(t, sw, 0)
	testing.expect_value(t, ev.kind, Event_Kind.Ready)
	testing.expect_value(t, ev.ok.affected_rows, u64(5))
	testing.expect_value(t, ev.ok.last_insert_id, u64(9))
	testing.expect_value(t, ev.ok.warnings, u16(1))
	testing.expect_value(t, c.state, Core_State.Ready)
}

@(test)
test_auth_algorithms_and_ed25519_switch :: proc(t: ^testing.T) {
	scramble := test_scramble()
	// mysql_native_password independent composition.
	s1: [20]u8 = {}
	c1: sha1.Context
	sha1.init(&c1)
	sha1.update(&c1, as_bytes("secret"))
	sha1.final(&c1, s1[:])
	s2: [20]u8 = {}
	sha1.init(&c1)
	sha1.update(&c1, s1[:])
	sha1.final(&c1, s2[:])
	s3: [20]u8 = {}
	sha1.init(&c1)
	sha1.update(&c1, scramble[:])
	sha1.update(&c1, s2[:])
	sha1.final(&c1, s3[:])
	expected_native: [20]u8 = {}
	for i in 0 ..< 20 { expected_native[i] = s1[i] ~ s3[i] }
	native_out: [20]u8 = {}
	nn, nok := auth_native_password("secret", scramble[:], native_out[:])
	testing.expect(t, nok && nn == 20, "native")
	testing.expect_value(t, string(native_out[:]), string(expected_native[:]))

	// caching_sha2_password independent composition.
	ca: [32]u8 = {}
	cb: [32]u8 = {}
	cc: [32]u8 = {}
	s256: sha2.Context_256
	sha2.init_256(&s256)
	sha2.update(&s256, as_bytes("secret"))
	sha2.final(&s256, ca[:])
	sha2.init_256(&s256)
	sha2.update(&s256, ca[:])
	sha2.final(&s256, cb[:])
	sha2.init_256(&s256)
	sha2.update(&s256, cb[:])
	sha2.update(&s256, scramble[:])
	sha2.final(&s256, cc[:])
	expected_sha2: [32]u8 = {}
	for i in 0 ..< 32 { expected_sha2[i] = ca[i] ~ cc[i] }
	sha2_out: [32]u8 = {}
	sn, sok := auth_caching_sha2_password("secret", scramble[:], sha2_out[:])
	testing.expect(t, sok && sn == 32, "caching sha2")
	testing.expect_value(t, string(sha2_out[:]), string(expected_sha2[:]))

	// MariaDB client_ed25519 sign and independent ed25519 verification.
	nonce: [32]u8 = ---
	for i in 0 ..< 32 { nonce[i] = u8(0xa0 + i) }
	sig_small: [63]u8 = {}
	_, bad_ok := auth_ed25519("hunter2", nonce[:], sig_small[:])
	testing.expect_value(t, bad_ok, false)
	sig: [64]u8 = {}
	en, eok := auth_ed25519("hunter2", nonce[:], sig[:])
	testing.expect(t, eok && en == 64, "ed25519 sign")
	pub_bytes: [32]u8 = {}
	testing.expect(t, ed25519_public_key("hunter2", pub_bytes[:]), "pub derive")
	pub: ed25519.Public_Key
	testing.expect(t, ed25519.public_key_set_bytes(&pub, pub_bytes[:]), "pub set")
	testing.expect(t, ed25519.verify(&pub, nonce[:], sig[:]), "ed25519 verify")
	wrong_pub_bytes: [32]u8 = {}
	testing.expect(t, ed25519_public_key("wrong", wrong_pub_bytes[:]), "wrong pub")
	wrong_pub: ed25519.Public_Key
	testing.expect(t, ed25519.public_key_set_bytes(&wrong_pub, wrong_pub_bytes[:]), "wrong set")
	testing.expect_value(t, ed25519.verify(&wrong_pub, nonce[:], sig[:]), false)

	// Auth switch to MariaDB client_ed25519.
	c: Core
	cfg := Client_Config{user = "u", password = "hunter2"}
	testing.expect_value(t, core_init(&c, cfg), Error.None)
	defer core_destroy(&c)
	pl: [256]u8 = {}
	sp := test_scramble()
	g := build_greeting(pl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	pkt: [1024]u8 = {}
	send: [4096]u8 = {}
	wire := pack_packet(pkt[:], g, 0)
	_, sw0, _, err0 := core_feed(&c, wire, send[:])
	testing.expect(t, err0 == .None && sw0 > 0, "greeting")
	switch_pl: [256]u8 = {}
	spos := 0
	switch_pl[spos] = 0xfe
	spos += 1
	plugin := "client_ed25519"
	copy(switch_pl[spos:], plugin)
	spos += len(plugin)
	switch_pl[spos] = 0
	spos += 1
	copy(switch_pl[spos:], nonce[:])
	spos += 32
	wire = pack_packet(pkt[:], switch_pl[:spos], 2)
	_, sw, ev, err := core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	testing.expect(t, sw == 4 + 64, "signature packet size")
	resp_len, resp_seq, rok := test_header(send[:sw])
	testing.expect(t, rok && resp_len == 64 && resp_seq == 3, "signature header")
	testing.expect(t, ed25519.verify(&pub, nonce[:], send[4:4 + 64]), "switch signature")
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	wire = pack_packet(pkt[:], okp, 4)
	_, _, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Ready)
}

@(test)
test_caching_sha2_fast_and_full_rsa :: proc(t: ^testing.T) {
	sp := test_scramble()
	// Fast auth path.
	c: Core
	cfg := Client_Config{user = "u", password = "pw"}
	testing.expect_value(t, core_init(&c, cfg), Error.None)
	pl: [256]u8 = {}
	g := build_greeting(pl[:], CAPS_SERVER_ALL, "caching_sha2_password", sp[:])
	pkt: [2048]u8 = {}
	send: [4096]u8 = {}
	wire := pack_packet(pkt[:], g, 0)
	_, sw0, _, err0 := core_feed(&c, wire, send[:])
	testing.expect(t, err0 == .None && sw0 > 0, "fast greeting")
	more_pl: [2]u8 = {0x01, 0x03}
	wire = pack_packet(pkt[:], more_pl[:], 2)
	consumed, sw, ev, err := core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, consumed, len(wire))
	testing.expect_value(t, sw, 0)
	testing.expect_value(t, ev.kind, Event_Kind.None)
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	wire = pack_packet(pkt[:], okp, 3)
	_, _, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Ready)
	core_destroy(&c)

	// Full auth with RSA-OAEP public key request.
	testing.expect_value(t, core_init(&c, cfg), Error.None)
	defer core_destroy(&c)
	g = build_greeting(pl[:], CAPS_SERVER_ALL, "caching_sha2_password", sp[:])
	wire = pack_packet(pkt[:], g, 0)
	_, _, _, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	full_pl: [2]u8 = {0x01, 0x04}
	wire = pack_packet(pkt[:], full_pl[:], 2)
	_, sw, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	testing.expect_value(t, sw, 5)
	testing.expect_value(t, send[0], u8(1))
	testing.expect_value(t, send[1], u8(0))
	testing.expect_value(t, send[2], u8(0))
	testing.expect_value(t, send[3], u8(3))
	testing.expect_value(t, send[4], u8(0x02))

	priv: rsa.Private_Key
	testing.expect(t, rsa.private_key_set_insecure_test(&priv), "rsa test key")
	defer rsa.private_key_clear(&priv)
	n_buf: [256]u8 = {}
	n_len := rsa.private_key_n(&priv, n_buf[:])
	testing.expect_value(t, rsa.private_key_e(&priv), u32(65537))
	spki, xerr := x509.marshal_spki(x509.Public_Key{algorithm = .RSA, rsa_n = n_buf[:n_len],
		rsa_e = []u8{0x01, 0x00, 0x01}}, context.allocator)
	testing.expect(t, xerr == .None, "marshal spki")
	defer delete(spki)
	pem_bytes, perr := pem.encode("PUBLIC KEY", spki, true, context.allocator)
	testing.expect(t, perr == nil, "pem encode")
	defer delete(pem_bytes)
	key_pl: [2048]u8 = {}
	key_pl[0] = 0x01
	copy(key_pl[1:], pem_bytes)
	key_len := 1 + len(pem_bytes)
	wire = pack_packet(pkt[:], key_pl[:key_len], 4)
	_, sw, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	resp_len, resp_seq, rok := test_header(send[:sw])
	testing.expect(t, rok && resp_seq == 5 && resp_len == 256, "rsa response")
	ct := send[4:4 + resp_len]
	pt_buf: [512]u8 = {}
	plain, dok := rsa.decrypt_oaep(&priv, .Insecure_SHA1, ct, pt_buf[:])
	testing.expect(t, dok, "rsa decrypt")
	testing.expect_value(t, len(plain), 3)
	testing.expect_value(t, plain[0], u8('p') ~ sp[0])
	testing.expect_value(t, plain[1], u8('w') ~ sp[1])
	testing.expect_value(t, plain[2], u8(0) ~ sp[2])
	wire = pack_packet(pkt[:], okp, 6)
	_, _, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Ready)
}

@(test)
test_text_rows_and_multi_results :: proc(t: ^testing.T) {
	cfg := Client_Config{user = "u", password = "p", multi_results = true}
	c: Core
	handshake_ready(t, &c, cfg)
	defer core_destroy(&c)
	send: [4096]u8 = {}
	bw, werr := write_query(&c, send[:], "SELECT a,b,c")
	testing.expect_value(t, werr, Error.None)
	plen, pseq, hok := test_header(send[:bw])
	testing.expect(t, hok && pseq == 0 && plen == 1 + len("SELECT a,b,c"), "query packet")
	testing.expect_value(t, send[4], u8(0x03))
	testing.expect_value(t, string(send[5:5 + plen - 1]), "SELECT a,b,c")

	seq := u8(1)
	pkt: [512]u8 = {}
	pl: [512]u8 = {}
	// Column count 3.
	pl[0] = 0x03
	wire := pack_packet(pkt[:], pl[:1], seq)
	_, sw, ev, err := core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.None)
	testing.expect_value(t, sw, 0)
	seq += 1
	names := [3]string{"id", "name", "image"}
	types := [3]Column_Type{.Longlong, .Var_string, .Blob}
	for i in 0 ..< 3 {
		cp := build_col_def(pl[:], names[i], types[i], 0, 0)
		wire = pack_packet(pkt[:], cp, seq)
		_, _, ev, err = core_feed(&c, wire, send[:])
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, ev.kind, Event_Kind.Column_Def)
		testing.expect_value(t, ev.column.name, names[i])
		testing.expect_value(t, ev.column.type, types[i])
		seq += 1
	}
	wire = pack_packet(pkt[:], make_eof_payload(pl[:], 0, SERVER_STATUS_AUTOCOMMIT), seq)
	_, _, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.EOF)
	testing.expect_value(t, ev.kind, Event_Kind.EOF)
	seq += 1
	// Text row: "42", NULL, "png".
	rp := 0
	n, _ := write_lenenc_str(pl[rp:], as_bytes("42"))
	rp += n
	pl[rp] = 0xfb
	rp += 1
	n, _ = write_lenenc_str(pl[rp:], as_bytes("png"))
	rp += n
	wire = pack_packet(pkt[:], pl[:rp], seq)
	_, _, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Text_Row)
	testing.expect_value(t, len(ev.values), 3)
	testing.expect_value(t, ev.values[0].kind, Value_Kind.Bytes)
	testing.expect_value(t, string(ev.values[0].bytes), "42")
	testing.expect_value(t, ev.values[1].kind, Value_Kind.Null)
	testing.expect_value(t, string(ev.values[2].bytes), "png")
	seq += 1
	// End first result with MORE_RESULTS, then second result OK.
	wire = pack_packet(pkt[:], make_eof_payload(pl[:], 0,
		SERVER_STATUS_AUTOCOMMIT | SERVER_MORE_RESULTS_EXISTS), seq)
	_, _, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Result_Set_End)
	testing.expect(t, ev.status_flags & SERVER_MORE_RESULTS_EXISTS != 0, "more results flag")
	testing.expect_value(t, c.state, Core_State.Wait_Result)
	seq += 1
	okp := make_ok_payload(pl[:], 2, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	wire = pack_packet(pkt[:], okp, seq)
	_, _, ev, err = core_feed(&c, wire, send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.OK)
	testing.expect_value(t, ev.ok.affected_rows, u64(2))
	testing.expect_value(t, c.state, Core_State.Ready)

	// Ping, reset connection, quit writers.
	bw, werr = write_ping(&c, send[:])
	testing.expect_value(t, werr, Error.None)
	testing.expect(t, bw == 5 && send[4] == 0x0e, "ping packet")
	_, _, ev, err = core_feed(&c, pack_packet(pkt[:], make_ok_payload(pl[:], 0, 0, 0, 0), 1), send[:])
	testing.expect(t, err == .None && ev.kind == .OK, "ping ok")
	bw, werr = write_reset_connection(&c, send[:])
	testing.expect_value(t, werr, Error.None)
	testing.expect(t, bw == 5 && send[4] == 0x1f, "reset connection packet")
	_, _, ev, err = core_feed(&c, pack_packet(pkt[:], make_ok_payload(pl[:], 0, 0, 0, 0), 1), send[:])
	testing.expect(t, err == .None && ev.kind == .OK, "reset ok")
	bw, werr = write_quit(&c, send[:])
	testing.expect_value(t, werr, Error.None)
	testing.expect(t, bw == 5 && send[4] == 0x01, "quit packet")
	testing.expect_value(t, c.state, Core_State.Closed)
}

@(test)
test_binary_prepared_statement :: proc(t: ^testing.T) {
	cfg := Client_Config{user = "u", password = "p"}
	c: Core
	handshake_ready(t, &c, cfg)
	defer core_destroy(&c)
	send: [4096]u8 = {}
	pkt: [1024]u8 = {}
	pl: [1024]u8 = {}
	bw, werr := write_stmt_prepare(&c, send[:], "SELECT ?")
	testing.expect_value(t, werr, Error.None)
	testing.expect(t, bw == 4 + 1 + len("SELECT ?") && send[4] == 0x16, "prepare packet")
	seq := u8(1)
	// Prepare_OK: stmt_id=7, cols=8, params=3.
	pl[0] = 0x00
	write_u32_le(pl[1:5], 7)
	write_u16_le(pl[5:7], 8)
	write_u16_le(pl[7:9], 3)
	pl[9] = 0
	write_u16_le(pl[10:12], 0)
	_, _, ev, err := core_feed(&c, pack_packet(pkt[:], pl[:12], seq), send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Prepare_OK)
	testing.expect_value(t, ev.prepare_ok.statement_id, u32(7))
	testing.expect_value(t, ev.prepare_ok.num_columns, u16(8))
	testing.expect_value(t, ev.prepare_ok.num_params, u16(3))
	seq += 1
	for _ in 0 ..< 3 {
		cp := build_col_def(pl[:], "param", .Longlong, 0, 0)
		_, _, ev, err = core_feed(&c, pack_packet(pkt[:], cp, seq), send[:])
		testing.expect(t, err == .None && ev.kind == .None, "param def")
		seq += 1
	}
	_, _, ev, err = core_feed(&c, pack_packet(pkt[:], make_eof_payload(pl[:], 0, 0), seq), send[:])
	testing.expect(t, err == .None && ev.kind == .EOF, "param eof")
	seq += 1
	col_names := [8]string{"i", "d", "dt", "dtm", "tm", "bl", "s", "n"}
	col_types := [8]Column_Type{.Longlong, .Double, .Date, .Datetime, .Time, .Blob, .Varchar, .Longlong}
	for i in 0 ..< 8 {
		cp := build_col_def(pl[:], col_names[i], col_types[i], 0, 0)
		_, _, ev, err = core_feed(&c, pack_packet(pkt[:], cp, seq), send[:])
		testing.expect(t, err == .None && ev.kind == .Column_Def, "prep col")
		seq += 1
	}
	_, _, ev, err = core_feed(&c, pack_packet(pkt[:], make_eof_payload(pl[:], 0, 0), seq), send[:])
	testing.expect(t, err == .None && ev.kind == Event_Kind.Result_Set_End, "prep col eof")
	seq += 1
	testing.expect_value(t, c.state, Core_State.Ready)

	// Execute with 3 params: int, string, NULL.
	params := [3]Param{
		Param{kind = .Int, i = -5},
		Param{kind = .String, bytes = as_bytes("abc")},
		Param{kind = .Null},
	}
	bw, werr = write_stmt_execute(&c, send[:], 7, params[:])
	testing.expect_value(t, werr, Error.None)
	elen, eseq, ehok := test_header(send[:bw])
	testing.expect(t, ehok && eseq == 0, "execute header")
	ep := send[4:4 + elen]
	testing.expect_value(t, ep[0], u8(0x17))
	stmt_id, _ := read_u32_le(ep[1:5])
	testing.expect_value(t, stmt_id, u32(7))
	testing.expect_value(t, ep[9], u8(0))
	testing.expect_value(t, ep[10], u8(0x04)) // NULL bitmap: param 2 is NULL.
	testing.expect_value(t, ep[11], u8(1))    // new params bound
	testing.expect_value(t, ep[12], u8(0x08)) // Longlong
	testing.expect_value(t, ep[13], u8(0x00))
	testing.expect_value(t, ep[14], u8(0xfe)) // String
	testing.expect_value(t, ep[15], u8(0x00))
	testing.expect_value(t, ep[16], u8(0x06)) // Null
	testing.expect_value(t, ep[17], u8(0x00))
	ival, _ := read_u64_le(ep[18:26])
	testing.expect_value(t, i64(ival), i64(-5))
	testing.expect_value(t, ep[26], u8(3))
	testing.expect_value(t, string(ep[27:30]), "abc")
	testing.expect_value(t, len(ep), 30)

	// Server sends the binary result set.
	seq = 1
	pl[0] = 8
	_, _, _, err = core_feed(&c, pack_packet(pkt[:], pl[:1], seq), send[:])
	testing.expect_value(t, err, Error.None)
	seq += 1
	for i in 0 ..< 8 {
		cp := build_col_def(pl[:], col_names[i], col_types[i], 0, 0)
		_, _, _, err = core_feed(&c, pack_packet(pkt[:], cp, seq), send[:])
		testing.expect_value(t, err, Error.None)
		seq += 1
	}
	_, _, _, err = core_feed(&c, pack_packet(pkt[:], make_eof_payload(pl[:], 0, 0), seq), send[:])
	testing.expect_value(t, err, Error.None)
	seq += 1
	rp := 0
	pl[rp] = 0x00
	rp += 1
	pl[rp] = 0x00
	pl[rp + 1] = 0x02 // col 7 (bit 9) is NULL
	rp += 2
	write_u64_le(pl[rp:rp + 8], u64(42))
	rp += 8
	write_u64_le(pl[rp:rp + 8], transmute(u64)f64(3.5))
	rp += 8
	pl[rp] = 4
	write_u16_le(pl[rp + 1:rp + 3], 2026)
	pl[rp + 3] = 12
	pl[rp + 4] = 17
	rp += 5
	pl[rp] = 11
	write_u16_le(pl[rp + 1:rp + 3], 2026)
	pl[rp + 3] = 12
	pl[rp + 4] = 17
	pl[rp + 5] = 12
	pl[rp + 6] = 34
	pl[rp + 7] = 56
	write_u32_le(pl[rp + 8:rp + 12], 789000)
	rp += 12
	pl[rp] = 12
	pl[rp + 1] = 1
	write_u32_le(pl[rp + 2:rp + 6], 1)
	pl[rp + 6] = 2
	pl[rp + 7] = 3
	pl[rp + 8] = 4
	write_u32_le(pl[rp + 9:rp + 13], 500000)
	rp += 13
	nb, _ := write_lenenc_str(pl[rp:], as_bytes("blob!"))
	rp += nb
	nb, _ = write_lenenc_str(pl[rp:], as_bytes("text"))
	rp += nb
	_, _, ev, err = core_feed(&c, pack_packet(pkt[:], pl[:rp], seq), send[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Binary_Row)
	testing.expect_value(t, len(ev.values), 8)
	testing.expect(t, ev.values[0].kind == .Int && ev.values[0].i == 42, "longlong")
	testing.expect(t, ev.values[1].kind == .Double && ev.values[1].f == 3.5, "double")
	testing.expect(t, ev.values[2].kind == .Date && ev.values[2].temporal.year == 2026 &&
		ev.values[2].temporal.month == 12 && ev.values[2].temporal.day == 17, "date")
	testing.expect(t, ev.values[3].kind == .DateTime && ev.values[3].temporal.hour == 12 &&
		ev.values[3].temporal.microsecond == 789000, "datetime")
	testing.expect(t, ev.values[4].kind == .Time && ev.values[4].temporal.is_negative &&
		ev.values[4].temporal.days == 1 && ev.values[4].temporal.hour == 2 &&
		ev.values[4].temporal.microsecond == 500000, "time")
	testing.expect_value(t, string(ev.values[5].bytes), "blob!")
	testing.expect_value(t, string(ev.values[6].bytes), "text")
	testing.expect_value(t, ev.values[7].kind, Value_Kind.Null)
	seq += 1
	_, _, ev, err = core_feed(&c, pack_packet(pkt[:], make_eof_payload(pl[:], 0, SERVER_STATUS_AUTOCOMMIT), seq), send[:])
	testing.expect(t, err == .None && ev.kind == .Result_Set_End, "binary row end")
	testing.expect_value(t, c.state, Core_State.Ready)

	// Statement reset and close writers.
	bw, werr = write_stmt_reset(&c, send[:], 7)
	testing.expect(t, werr == .None && bw == 9 && send[4] == 0x1a, "stmt reset packet")
	_, _, ev, err = core_feed(&c, pack_packet(pkt[:], make_ok_payload(pl[:], 0, 0, 0, 0), 1), send[:])
	testing.expect(t, err == .None && ev.kind == .OK, "stmt reset ok")
	bw, werr = write_stmt_close(&c, send[:], 7)
	testing.expect(t, werr == .None && bw == 9 && send[4] == 0x19, "stmt close packet")
	testing.expect_value(t, c.state, Core_State.Ready)
}
