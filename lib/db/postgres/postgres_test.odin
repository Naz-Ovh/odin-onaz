// Wire, SCRAM, codec, COPY/NOTIFY, pool and fuzz tests for db/postgres.
package postgres

import "core:testing"

// --- script builders ---

@(private)
sb_u8 :: proc(b: ^[dynamic]u8, v: u8) {
	append(b, v)
}

@(private)
sb_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

@(private)
sb_i16 :: proc(b: ^[dynamic]u8, v: i16) {
	sb_u16(b, u16(v))
}

@(private)
sb_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

@(private)
sb_i32 :: proc(b: ^[dynamic]u8, v: i32) {
	sb_u32(b, u32(v))
}

@(private)
sb_bytes :: proc(b: ^[dynamic]u8, data: []u8) {
	append(b, ..data)
}

@(private)
sb_cstr :: proc(b: ^[dynamic]u8, s: string) {
	append(b, ..transmute([]u8)s)
	sb_u8(b, 0)
}

@(private)
sb_msg_begin :: proc(b: ^[dynamic]u8, mtype: u8) -> int {
	start := len(b^)
	sb_u8(b, mtype)
	sb_u32(b, 0)
	return start
}

@(private)
sb_msg_end :: proc(b: ^[dynamic]u8, start: int) {
	n := u32(len(b^) - start - 1)
	b^[start + 1] = u8(n >> 24)
	b^[start + 2] = u8(n >> 16)
	b^[start + 3] = u8(n >> 8)
	b^[start + 4] = u8(n)
}

@(private)
sb_auth_ok :: proc(b: ^[dynamic]u8) {
	s := sb_msg_begin(b, 'R')
	sb_i32(b, 0)
	sb_msg_end(b, s)
}

@(private)
sb_param :: proc(b: ^[dynamic]u8, name, value: string) {
	s := sb_msg_begin(b, 'S')
	sb_cstr(b, name)
	sb_cstr(b, value)
	sb_msg_end(b, s)
}

@(private)
sb_key :: proc(b: ^[dynamic]u8, pid: u32, key: []u8) {
	s := sb_msg_begin(b, 'K')
	sb_u32(b, pid)
	sb_bytes(b, key)
	sb_msg_end(b, s)
}

@(private)
sb_ready :: proc(b: ^[dynamic]u8, status: u8 = 'I') {
	s := sb_msg_begin(b, 'Z')
	sb_u8(b, status)
	sb_msg_end(b, s)
}

@(private)
sb_startup_ok :: proc(b: ^[dynamic]u8, key: []u8, version: string = "18.0") {
	sb_auth_ok(b)
	sb_param(b, "server_version", version)
	sb_param(b, "server_version_num", "180000")
	sb_key(b, 1234, key)
	sb_ready(b)
}

@(private)
make_ready :: proc(t: ^testing.T, c: ^Core) {
	testing.expect_value(t, core_init(c), Error.None)
	send := make([]u8, 512)
	defer delete(send)
	cfg := Startup_Config{user = "user", password = "pencil", database = "db"}
	n, err := core_start_startup(c, send, cfg)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, n > 8, "startup bytes")
	script := make([dynamic]u8, 0, 128)
	defer delete(script)
	key := [4]u8{1, 2, 3, 4}
	sb_startup_ok(&script, key[:])
	consume_all(t, c, script[:], send)
	testing.expect_value(t, c.state, Core_State.Ready)
}

@(private)
consume_all :: proc(t: ^testing.T, c: ^Core, script: []u8, send: []u8) {
	pos := 0
	for pos < len(script) {
		consumed, _, _, err := core_feed(c, script[pos:], send)
		testing.expect_value(t, err, Error.None)
		if consumed <= 0 {
			testing.expectf(t, false, "no progress at %d", pos)
			return
		}
		pos += consumed
	}
}

// --- startup, negotiation, cancel ---

@(test)
test_startup_32_and_cancel_key :: proc(t: ^testing.T) {
	c: Core
	defer core_reset(&c)
	testing.expect_value(t, core_init(&c), Error.None)
	send := make([]u8, 512)
	defer delete(send)
	cfg := Startup_Config{user = "user", password = "pencil", database = "db"}
	n, err := core_start_startup(&c, send, cfg)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(send[:n]) >= 8, true)
	v, vok := _get_u32_be(send[:n], 4)
	testing.expect(t, vok && v == u32(Protocol_Version.V3_2), "requested 3.2")
	key: [32]u8
	for i in 0 ..< len(key) {
		key[i] = u8(i + 1)
	}
	script := make([dynamic]u8, 0, 256)
	defer delete(script)
	sb_startup_ok(&script, key[:])
	pos := 0
	saw_ready := false
	for pos < len(script) {
		consumed, _, ev, ferr := core_feed(&c, script[pos:], send)
		testing.expect_value(t, ferr, Error.None)
		if ev.kind == .Ready {
			saw_ready = true
			testing.expect_value(t, ev.ready_status, u8('I'))
		}
		pos += consumed
	}
	testing.expect(t, saw_ready, "ready seen")
	testing.expect_value(t, c.protocol_version, Protocol_Version.V3_2)
	testing.expect_value(t, c.server_version_num, 180000)
	testing.expect_value(t, c.backend_pid, u32(1234))
	testing.expect_value(t, c.cancel_key_len, 32)
	key_ok := true
	for i in 0 ..< 32 {
		if c.cancel_key[i] != key[i] {
			key_ok = false
		}
	}
	testing.expect(t, key_ok, "cancel key bytes")
	testing.expect_value(t, c.state, Core_State.Ready)
	buf: [64]u8
	cn, cerr := write_cancel_request(buf[:], c.backend_pid, c.cancel_key[:c.cancel_key_len], c.protocol_version)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, cn, 44)
	l, _ := _get_u32_be(buf[:cn], 0)
	code, _ := _get_u32_be(buf[:cn], 4)
	pid, _ := _get_u32_be(buf[:cn], 8)
	testing.expect_value(t, l, u32(44))
	testing.expect_value(t, code, u32(80877102))
	testing.expect_value(t, pid, u32(1234))
	_, bad := write_cancel_request(buf[:], 1, key[:], .V3_0)
	testing.expect_value(t, bad, Error.Invalid_Argument)
	tn, terr := write_terminate(buf[:])
	testing.expect_value(t, (tn), 5)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, buf[0], u8('X'))
}

@(test)
test_downgrade_30_and_pg17_reject :: proc(t: ^testing.T) {
	c: Core
	defer core_reset(&c)
	testing.expect_value(t, core_init(&c), Error.None)
	send := make([]u8, 512)
	defer delete(send)
	cfg := Startup_Config{user = "user", password = "pencil", database = "db"}
	_, err := core_start_startup(&c, send, cfg)
	testing.expect_value(t, err, Error.None)
	script := make([dynamic]u8, 0, 256)
	defer delete(script)
	ns := sb_msg_begin(&script, 'v')
	sb_i32(&script, 0)
	sb_i32(&script, 0)
	sb_msg_end(&script, ns)
	sb_auth_ok(&script)
	sb_param(&script, "server_version", "18.1 (Debian 18.1-1)")
	sb_key(&script, 77, []u8{0xDE, 0xAD, 0xBE, 0xEF})
	sb_ready(&script)
	consume_all(t, &c, script[:], send)
	testing.expect_value(t, c.protocol_version, Protocol_Version.V3_0)
	testing.expect_value(t, c.server_version_num, 180001)
	testing.expect_value(t, c.cancel_key_len, 4)
	buf: [32]u8
	n, cerr := write_cancel_request(buf[:], 77, []u8{0xDE, 0xAD, 0xBE, 0xEF}, .V3_0)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, n, 16)
	l, _ := _get_u32_be(buf[:n], 0)
	testing.expect_value(t, l, u32(16))

	old: Core
	defer core_reset(&old)
	testing.expect_value(t, core_init(&old), Error.None)
	_, serr := core_start_startup(&old, send, cfg)
	testing.expect_value(t, serr, Error.None)
	old_script := make([dynamic]u8, 0, 64)
	defer delete(old_script)
	sb_param(&old_script, "server_version", "17.4")
	cons, _, _, oerr := core_feed(&old, old_script[:], send)
	testing.expect_value(t, oerr, Error.Unsupported_Server_Version)
	testing.expect(t, cons > 0, "consumed old message")
	testing.expect_value(t, old.state, Core_State.Failed)

	old2: Core
	defer core_reset(&old2)
	testing.expect_value(t, core_init(&old2), Error.None)
	_, serr2 := core_start_startup(&old2, send, cfg)
	testing.expect_value(t, serr2, Error.None)
	s2 := make([dynamic]u8, 0, 64)
	defer delete(s2)
	ns2 := sb_msg_begin(&s2, 'v')
	sb_i32(&s2, 1)
	sb_i32(&s2, 0)
	sb_msg_end(&s2, ns2)
	_, _, _, uerr := core_feed(&old2, s2[:], send)
	testing.expect_value(t, uerr, Error.Unsupported_Protocol)
}

// --- SCRAM ---

@(test)
test_scram_rfc7677_and_plus :: proc(t: ^testing.T) {
	nonce :: "rOprNGfwEbeRWgbNEkqO"
	server_first :: "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
	server_final :: "v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4="
	want_first :: "n,,n=user,r=rOprNGfwEbeRWgbNEkqO"
	want_final :: "c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ="
	s: Scram_Client
	defer scram_reset(&s)
	first_buf: [512]u8
	n, err := scram_client_first(&s, first_buf[:], Scram_First_Input{
		user = "user", nonce = nonce,
	})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(first_buf[:n]), want_first)
	final_buf: [512]u8
	fn, ferr := scram_client_final(&s, final_buf[:], "pencil", server_first)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, string(final_buf[:fn]), want_final)
	ok, verr := scram_verify_server_final(&s, server_final)
	testing.expect(t, ok, "rfc server final")
	testing.expect_value(t, verr, Error.None)
	_, bad := scram_verify_server_final(&s, "v=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
	testing.expect_value(t, bad, Error.Auth_Failed)

	// SCRAM-SHA-256-PLUS with tls-exporter channel binding.
	cb: [32]u8
	for i in 0 ..< 32 {
		cb[i] = u8(i)
	}
	ps: Scram_Client
	defer scram_reset(&ps)
	pn, perr := scram_client_first(&ps, first_buf[:], Scram_First_Input{
		user = "user", nonce = nonce, plus = true,
		cb_type = "tls-exporter", cb_data = cb[:],
	})
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, string(first_buf[:pn]), "p=tls-exporter,,n=user,r=rOprNGfwEbeRWgbNEkqO")
	pfn, pferr := scram_client_final(&ps, final_buf[:], "pencil", server_first)
	testing.expect_value(t, pferr, Error.None)
	want_plus :: "c=cD10bHMtZXhwb3J0ZXIsLAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=QC6CS20quADQRb3mT99YUH+n3VJxUvzuK0K0E1Vrs2M="
	testing.expect_value(t, string(final_buf[:pfn]), want_plus)
	pok, pverr := scram_verify_server_final(&ps, "v=2GiAgapEppLVlUXbxUDksL3VgYHzuqiK5tR4mhJGgvs=")
	testing.expect(t, pok, "plus server final")
	testing.expect_value(t, pverr, Error.None)

	// Supported but server did not offer PLUS uses the y,, header.
	ys: Scram_Client
	defer scram_reset(&ys)
	yn, yerr := scram_client_first(&ys, first_buf[:], Scram_First_Input{
		user = "user", nonce = nonce, cb_supported = true,
	})
	testing.expect_value(t, yerr, Error.None)
	testing.expect_value(t, string(first_buf[:yn]), "y,,n=user,r=rOprNGfwEbeRWgbNEkqO")
}

@(test)
test_core_scram_startup_and_legacy_auth :: proc(t: ^testing.T) {
	c: Core
	defer core_reset(&c)
	testing.expect_value(t, core_init(&c), Error.None)
	send := make([]u8, 1024)
	defer delete(send)
	cfg := Startup_Config{user = "user", password = "pencil", database = "db", nonce = "rOprNGfwEbeRWgbNEkqO"}
	_, serr := core_start_startup(&c, send, cfg)
	testing.expect_value(t, serr, Error.None)
	// Server offers SCRAM-SHA-256.
	s1 := make([dynamic]u8, 0, 128)
	defer delete(s1)
	h := sb_msg_begin(&s1, 'R')
	sb_i32(&s1, 10)
	sb_cstr(&s1, "SCRAM-SHA-256")
	sb_u8(&s1, 0)
	sb_msg_end(&s1, h)
	cons, wn, ev, ferr := core_feed(&c, s1[:], send)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	testing.expect(t, cons == len(s1) && wn > 0, "sasl initial response")
	testing.expect_value(t, send[0], u8('p'))
	testing.expect(t, string(send[5:5+len("SCRAM-SHA-256")+1]) == "SCRAM-SHA-256\x00", "mechanism")
	server_first :: "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
	s2 := make([dynamic]u8, 0, 128)
	defer delete(s2)
	h = sb_msg_begin(&s2, 'R')
	sb_i32(&s2, 11)
	sb_bytes(&s2, transmute([]u8)string(server_first))
	sb_msg_end(&s2, h)
	_, wn2, ev2, ferr2 := core_feed(&c, s2[:], send)
	testing.expect_value(t, ferr2, Error.None)
	testing.expect_value(t, ev2.kind, Event_Kind.Need_Flush)
	testing.expect(t, wn2 > 0, "sasl final response")
	want_proof :: "p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ="
	testing.expect(t, wn2 > len(want_proof) && string(send[wn2-len(want_proof):wn2]) == want_proof, "client proof tail")
	s3 := make([dynamic]u8, 0, 96)
	defer delete(s3)
	h = sb_msg_begin(&s3, 'R')
	sb_i32(&s3, 12)
	sb_bytes(&s3, transmute([]u8)string("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4="))
	sb_msg_end(&s3, h)
	_, _, _, ferr3 := core_feed(&c, s3[:], send)
	testing.expect_value(t, ferr3, Error.None)

	// MD5 and cleartext response shapes.
	md5c: Core
	defer core_reset(&md5c)
	testing.expect_value(t, core_init(&md5c), Error.None)
	_, _ = core_start_startup(&md5c, send, Startup_Config{user = "user", password = "secret"})
	clear_msg := make([dynamic]u8, 0, 16)
	defer delete(clear_msg)
	h = sb_msg_begin(&clear_msg, 'R')
	sb_i32(&clear_msg, 3)
	sb_msg_end(&clear_msg, h)
	_, cw, cev, cerr := core_feed(&md5c, clear_msg[:], send)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, cev.kind, Event_Kind.Need_Flush)
	testing.expect_value(t, string(send[5:cw]), "secret\x00")
	md5_msg := make([dynamic]u8, 0, 16)
	defer delete(md5_msg)
	h = sb_msg_begin(&md5_msg, 'R')
	sb_i32(&md5_msg, 5)
	append(&md5_msg, 1, 2, 3, 4)
	sb_msg_end(&md5_msg, h)
	_, mw, mev, merr := core_feed(&md5c, md5_msg[:], send)
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, mev.kind, Event_Kind.Need_Flush)
	testing.expect_value(t, string(send[5:mw]), "md5fccef98e4f1cf6cbe96b743fad4e8bd0\x00")
}

// --- queries, codecs, COPY/NOTIFY ---

@(test)
test_frontend_message_builders :: proc(t: ^testing.T) {
	build := make([]u8, 512)
	defer delete(build)
	n, err := write_parse(build, "s1", "SELECT $1::int4", []u32{OID_INT4})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, build[0], u8('P'))
	pn, perr := write_bind(build[n:], "", "s1", []Format_Code{.Binary},
		[]Bind_Param{{data = []u8{0, 0, 0, 42}}, {is_null = true}}, []Format_Code{.Binary})
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, build[n], u8('B'))
	dn, derr := write_describe(build[n+pn:], .Statement, "s1")
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, build[n+pn], u8('D'))
	en, eerr := write_execute(build[n+pn+dn:], "", 0)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, build[n+pn+dn], u8('E'))
	syn, synerr := write_sync(build[n+pn+dn+en:])
	testing.expect_value(t, synerr, Error.None)
	testing.expect_value(t, syn, 5)
	fl, flerr := write_flush(build[n+pn+dn+en+syn:])
	testing.expect_value(t, flerr, Error.None)
	testing.expect_value(t, fl, 5)
	cl, clerr := write_close(build[n+pn+dn+en+syn+fl:], .Portal, "p1")
	testing.expect_value(t, clerr, Error.None)
	testing.expect_value(t, cl > 0, true)
}

@(test)
test_extended_query_and_codec_events :: proc(t: ^testing.T) {
	c: Core
	defer core_reset(&c)
	make_ready(t, &c)
	script := make([dynamic]u8, 0, 256)
	defer delete(script)
	hs := sb_msg_begin(&script, '1')
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, '2')
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, 't')
	sb_i16(&script, 1)
	sb_u32(&script, OID_INT4)
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, 'T')
	sb_i16(&script, 2)
	sb_cstr(&script, "id")
	sb_u32(&script, 1)
	sb_i16(&script, 1)
	sb_u32(&script, OID_INT4)
	sb_i16(&script, 4)
	sb_i32(&script, -1)
	sb_i16(&script, 1)
	sb_cstr(&script, "name")
	sb_u32(&script, 1)
	sb_i16(&script, 2)
	sb_u32(&script, OID_TEXT)
	sb_i16(&script, -1)
	sb_i32(&script, -1)
	sb_i16(&script, 0)
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, 'D')
	sb_i16(&script, 2)
	sb_i32(&script, 4)
	sb_u32(&script, 42)
	sb_i32(&script, -1)
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, 'C')
	sb_cstr(&script, "SELECT 1")
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, 's')
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, 'n')
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, '3')
	sb_msg_end(&script, hs)
	hs = sb_msg_begin(&script, 'I')
	sb_msg_end(&script, hs)
	sb_ready(&script)

	send := make([]u8, 512)
	defer delete(send)
	pos := 0
	seen_kinds: [16]Event_Kind
	seen := 0
	for pos < len(script) {
		consumed, _, ev, ferr := core_feed(&c, script[pos:], send)
		testing.expect_value(t, ferr, Error.None)
		if seen < len(seen_kinds) {
			seen_kinds[seen] = ev.kind
			seen += 1
		}
		if ev.kind == .Row_Description {
			testing.expect_value(t, len(ev.columns), 2)
			testing.expect_value(t, ev.columns[0].name, "id")
			testing.expect_value(t, ev.columns[0].type_oid, OID_INT4)
			testing.expect_value(t, ev.columns[0].format, Format_Code.Binary)
			testing.expect_value(t, ev.columns[1].name, "name")
			testing.expect_value(t, ev.columns[1].format, Format_Code.Text)
		}
		if ev.kind == .Data_Row {
			testing.expect_value(t, len(ev.fields), 2)
			v, ok := decode_i32(ev.fields[0].data, ev.fields[0].format)
			testing.expect(t, ok && v == 42, "binary int4")
			testing.expect_value(t, ev.fields[1].is_null, true)
			it := event_field_iter(ev)
			f0, o0 := field_iter_next(&it)
			_, o1 := field_iter_next(&it)
			_, o2 := field_iter_next(&it)
			testing.expect(t, o0 && o1 && !o2 && f0.format == .Binary, "field iterator")
		}
		if ev.kind == .Parameter_Description {
			testing.expect_value(t, len(ev.param_oids), 1)
			testing.expect_value(t, ev.param_oids[0], OID_INT4)
		}
		if ev.kind == .Command_Complete {
			testing.expect_value(t, ev.tag, "SELECT 1")
		}
		pos += consumed
	}
	testing.expect(t, seen == 11, "event count")
	testing.expect_value(t, seen_kinds[0], Event_Kind.Parse_Complete)
	testing.expect_value(t, seen_kinds[1], Event_Kind.Bind_Complete)
	testing.expect_value(t, seen_kinds[2], Event_Kind.Parameter_Description)
	testing.expect_value(t, seen_kinds[3], Event_Kind.Row_Description)
	testing.expect_value(t, seen_kinds[4], Event_Kind.Data_Row)
	testing.expect_value(t, seen_kinds[5], Event_Kind.Command_Complete)
	testing.expect_value(t, seen_kinds[6], Event_Kind.Portal_Suspended)
}

@(test)
test_pipeline_100_queries :: proc(t: ^testing.T) {
	c: Core
	defer core_reset(&c)
	make_ready(t, &c)
	send := make([]u8, 16384)
	defer delete(send)
	offset := 0
	for _ in 0 ..< 100 {
		n, err := write_simple_query(send[offset:], "SELECT 1")
		testing.expect_value(t, err, Error.None)
		offset += n
	}
	testing.expect_value(t, offset > 500, true)
	script := make([dynamic]u8, 0, 4096)
	defer delete(script)
	for _ in 0 ..< 100 {
		hs := sb_msg_begin(&script, 'C')
		sb_cstr(&script, "SELECT 1")
		sb_msg_end(&script, hs)
		sb_ready(&script)
	}
	pos := 0
	completes, readies := 0, 0
	for pos < len(script) {
		consumed, _, ev, ferr := core_feed(&c, script[pos:], send)
		testing.expect_value(t, ferr, Error.None)
		if ev.kind == .Command_Complete {
			completes += 1
		} else if ev.kind == .Ready {
			readies += 1
		}
		pos += consumed
	}
	testing.expect_value(t, completes, 100)
	testing.expect_value(t, readies, 100)

}

@(test)
test_copy_notify_notice_and_error :: proc(t: ^testing.T) {
	c: Core
	defer core_reset(&c)
	make_ready(t, &c)
	send := make([]u8, 512)
	defer delete(send)
	// COPY in/out, notification, notice, server error.
	ev_script := make([dynamic]u8, 0, 256)
	defer delete(ev_script)
	hs := sb_msg_begin(&ev_script, 'G')
	sb_u8(&ev_script, 0)
	sb_i16(&ev_script, 2)
	sb_i16(&ev_script, 0)
	sb_i16(&ev_script, 1)
	sb_msg_end(&ev_script, hs)
	hs = sb_msg_begin(&ev_script, 'd')
	sb_bytes(&ev_script, []u8{'o', 'k'})
	sb_msg_end(&ev_script, hs)
	hs = sb_msg_begin(&ev_script, 'c')
	sb_msg_end(&ev_script, hs)
	hs = sb_msg_begin(&ev_script, 'A')
	sb_i32(&ev_script, 9)
	sb_cstr(&ev_script, "chan")
	sb_cstr(&ev_script, "payload")
	sb_msg_end(&ev_script, hs)
	hs = sb_msg_begin(&ev_script, 'N')
	sb_u8(&ev_script, 'S')
	sb_cstr(&ev_script, "NOTICE")
	sb_u8(&ev_script, 'C')
	sb_cstr(&ev_script, "00000")
	sb_u8(&ev_script, 'M')
	sb_cstr(&ev_script, "hello")
	sb_u8(&ev_script, 0)
	sb_msg_end(&ev_script, hs)
	hs = sb_msg_begin(&ev_script, 'E')
	sb_u8(&ev_script, 'S')
	sb_cstr(&ev_script, "ERROR")
	sb_u8(&ev_script, 'C')
	sb_cstr(&ev_script, "42P01")
	sb_u8(&ev_script, 'M')
	sb_cstr(&ev_script, "missing table")
	sb_u8(&ev_script, 0)
	sb_msg_end(&ev_script, hs)
	sb_ready(&ev_script)
	pos := 0
	copied_in := false
	notified := false
	noticed := false
	saw_srv_err := false
	for pos < len(ev_script) {
		consumed, _, ev, ferr := core_feed(&c, ev_script[pos:], send)
		if ev.kind == .Copy_In_Response {
			copied_in = true
			testing.expect_value(t, len(ev.copy_formats), 2)
			testing.expect_value(t, ev.copy_format, Format_Code.Text)
		} else if ev.kind == .Notification {
			notified = ev.pid == 9 && ev.channel == "chan" && ev.payload == "payload"
		} else if ev.kind == .Notice {
			noticed = ev.message == "hello" && ev.severity == "NOTICE"
		} else if ev.kind == .Server_Error {
			saw_srv_err = ferr == .Server_Error && ev.sqlstate == "42P01" && ev.message == "missing table"
		}
		pos += consumed
	}
	testing.expect(t, copied_in && notified && noticed && saw_srv_err, "copy notify notice error")
	cn, cerr := write_copy_data(send, []u8{'a', 'b'})
	testing.expect(t, cerr == .None && cn == 7 && send[0] == 'd', "copy data")
	fn, ferr2 := write_copy_fail(send, "no")
	testing.expect(t, ferr2 == .None && fn == 8 && send[0] == 'f', "copy fail")
	testing.expect_value(t, c.state, Core_State.Ready)
}

@(test)
test_codecs_binary_text_and_timestamp :: proc(t: ^testing.T) {
	buf: [128]u8
	n, _ := encode_bool(buf[:], true)
	b, ok := decode_bool(buf[:n])
	testing.expect(t, ok && b, "bool bin")
	n, _ = encode_bool(buf[:], false, .Text)
	testing.expect_value(t, string(buf[:n]), "f")
	b, ok = decode_bool(buf[:n], .Text)
	testing.expect(t, ok && !b, "bool text")

	n, _ = encode_i16(buf[:], -1234)
	v16, o16 := decode_i16(buf[:n])
	testing.expect(t, o16 && v16 == -1234, "i16 bin")
	n, _ = encode_i16(buf[:], -1234, .Text)
	v16, o16 = decode_i16(buf[:n], .Text)
	testing.expect(t, o16 && v16 == -1234, "i16 text")
	n, _ = encode_i32(buf[:], 1_234_567)
	v32, o32 := decode_i32(buf[:n])
	testing.expect(t, o32 && v32 == 1_234_567, "i32 bin")
	n, _ = encode_i64(buf[:], -9_000_000_000)
	vt, ot := decode_i64(buf[:n])
	testing.expect(t, ot && vt == -9_000_000_000, "i64 bin")
	n, _ = encode_i64(buf[:], 123, .Text)
	vt, ot = decode_i64(buf[:n], .Text)
	testing.expect(t, ot && vt == 123, "i64 text")

	n, _ = encode_f32(buf[:], 1.5)
	f32v, of32 := decode_f32(buf[:n])
	testing.expect(t, of32 && f32v == 1.5, "f32 bin")
	n, _ = encode_f64(buf[:], -2.25, .Text)
	f64v, of64 := decode_f64(buf[:n], .Text)
	testing.expect(t, of64 && f64v == -2.25, "f64 text")

	uuid := [16]u8{0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0, 1, 2, 3, 4, 5, 6, 7, 8}
	n, _ = encode_uuid(buf[:], uuid)
	u2, ou := decode_uuid(buf[:n])
	testing.expect(t, ou && u2 == uuid, "uuid bin")
	n, _ = encode_uuid(buf[:], uuid, .Text)
	u2, ou = decode_uuid(buf[:n], .Text)
	testing.expect(t, ou && u2 == uuid, "uuid text")

	n, _ = encode_bytea(buf[:], []u8{0, 1, 255}, .Text)
	testing.expect_value(t, string(buf[:n]), "\\x0001ff")
	decoded_dst: [8]u8
	ba, bok := decode_bytea(buf[:n], .Text, decoded_dst[:])
	testing.expect(t, bok && len(ba) == 3 && ba[2] == 255, "bytea text")

	n, _ = encode_timestamp_us(buf[:], 757479845123456, .Text)
	testing.expect_value(t, string(buf[:n]), "2024-01-02 03:04:05.123456")
	ts, tsok := decode_timestamp_us(buf[:n], .Text)
	testing.expect(t, tsok && ts == 757479845123456, "timestamp text")
	tz_text := "2024-01-02 05:04:05.123456+02"
	ts2, tsok2 := decode_timestamp_us(transmute([]byte)tz_text, .Text)
	testing.expect(t, tsok2 && ts2 == 757479845123456, "timestamp tz")
	n, _ = encode_timestamp_us(buf[:], 757479845123456)
	ts3, tsok3 := decode_timestamp_us(buf[:n])
	testing.expect(t, tsok3 && ts3 == 757479845123456, "timestamp bin")

	// Unknown large-row spill paths for columns/fields/params.
	big := make([dynamic]u8, 0, 4096)
	defer delete(big)
	hs := sb_msg_begin(&big, 'D')
	sb_i16(&big, 40)
	for i in 0 ..< 40 {
		sb_i32(&big, 1)
		sb_u8(&big, u8('a' + i % 20))
	}
	sb_msg_end(&big, hs)
	c: Core
	defer core_reset(&c)
	make_ready(t, &c)
	send := make([]u8, 512)
	defer delete(send)
	_, _, ev, ferr := core_feed(&c, big[:], send)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, len(ev.fields), 40)
	testing.expect_value(t, ev.fields[39].data[0], u8('a' + 39 % 20))
}

@(test)
test_corrupt_backend_fuzz :: proc(t: ^testing.T) {
	recv := make([]u8, 512)
	defer delete(recv)
	send := make([]u8, 256)
	defer delete(send)
	state: u64 = 0x123456789abcdef
	c: Core
	defer core_reset(&c)
	for iter in 0 ..< 500 {
		_ = core_init(&c)
		c.state = .Ready
		n := int(state % 200)
		for i in 0 ..< n {
			state = state * 6364136223846793005 + 1442695040888963407
			recv[i] = u8(state >> 32)
		}
		if n >= 5 && iter % 3 == 0 {
			types := "RKSvZTDCEtGHIAcd"
			recv[0] = u8(types[iter % 16])
			blen := u32(iter % 40)
			recv[1] = u8(blen >> 24)
			recv[2] = u8(blen >> 16)
			recv[3] = u8(blen >> 8)
			recv[4] = u8(blen)
		}
		_, _, _, _ = core_feed(&c, recv[:n], send)
	}
	// Targeted malformed frames.
	bad_cases := [][5]u8{
		{'Z', 0, 0, 0, 3},
		{'Z', 0, 0, 0, 5},
		{'Z', 255, 255, 255, 255},
		{'T', 0, 0, 0, 6},
		{'D', 0, 0, 0, 6},
		{'E', 0, 0, 0, 4},
		{'K', 0, 0, 0, 4},
		{'S', 0, 0, 0, 5},
	}
	for hdr in bad_cases {
		_ = core_init(&c)
		c.state = .Ready
		recv[0] = hdr[0]
		recv[1] = hdr[1]
		recv[2] = hdr[2]
		recv[3] = hdr[3]
		recv[4] = hdr[4]
		_, _, _, err := core_feed(&c, recv[:5], send)
		testing.expect(t, err != .None, "malformed frame rejected")
	}
}
