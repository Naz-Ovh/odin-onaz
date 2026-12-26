package onaz_tls

import "core:bytes"
import "core:crypto"
import "core:crypto/ecdh"
import "core:crypto/hash"
import "core:crypto/mlkem"
import "core:testing"

client_hello_off_golden_hex :: "010000ae0303000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f00061301130213030100005f002b00030203040000000e000c0000096c6f63616c686f7374000d000e000c040305030807080408050806000a00060004001d0017003300260024001d0020392d174a38b3b1beafaf1fe824870841c5fa531bc6eafdb6402c124664488c1c"

@(private)
Client_Hello_Info :: struct {
	session:      []u8,
	groups:       [4]u16,
	group_count:  int,
	share_groups: [4]u16,
	shares:       [4][]u8,
	share_count:  int,
}

@(private)
hyb_parse_client_hello :: proc(msg: []u8) -> (info: Client_Hello_Info, ok: bool) {
	if len(msg) < 4 || msg[0] != hs_client_hello {
		return {}, false
	}
	r: Reader
	reader_init(&r, msg[4:])
	if _, vok := reader_u16(&r); !vok {
		return {}, false
	}
	if _, rok := reader_bytes(&r, 32); !rok {
		return {}, false
	}
	sid_len, slok := reader_u8(&r)
	if !slok {
		return {}, false
	}
	sid, sidok := reader_bytes(&r, int(sid_len))
	if !sidok {
		return {}, false
	}
	info.session = sid
	cs_len, csok := reader_u16(&r)
	if !csok {
		return {}, false
	}
	if _, cok := reader_bytes(&r, int(cs_len)); !cok {
		return {}, false
	}
	cm_len, cmok := reader_u8(&r)
	if !cmok {
		return {}, false
	}
	if _, cok := reader_bytes(&r, int(cm_len)); !cok {
		return {}, false
	}
	ext_len, eok := reader_u16(&r)
	if !eok {
		return {}, false
	}
	exts, exok := reader_bytes(&r, int(ext_len))
	if !exok || reader_remaining(&r) != 0 {
		return {}, false
	}
	er: Reader
	reader_init(&er, exts)
	for reader_remaining(&er) > 0 {
		typ, data, xok := next_ext(&er)
		if !xok {
			return {}, false
		}
		switch typ {
		case ext_supported_groups:
			gr: Reader
			reader_init(&gr, data)
			gl, glok := reader_u16(&gr)
			if !glok || int(gl) != len(data) - 2 || int(gl) % 2 != 0 {
				return {}, false
			}
			for reader_remaining(&gr) > 0 {
				g, gok := reader_u16(&gr)
				if !gok || info.group_count >= len(info.groups) {
					return {}, false
				}
				info.groups[info.group_count] = g
				info.group_count += 1
			}
		case ext_key_share:
			kr: Reader
			reader_init(&kr, data)
			vl, vlok := reader_u16(&kr)
			if !vlok || int(vl) != len(data) - 2 {
				return {}, false
			}
			for reader_remaining(&kr) > 0 {
				g, gok := reader_u16(&kr)
				kl, klok := reader_u16(&kr)
				key, keyok := reader_bytes(&kr, int(kl))
				if !gok || !klok || !keyok || info.share_count >= len(info.shares) {
					return {}, false
				}
				info.share_groups[info.share_count] = g
				info.shares[info.share_count] = key
				info.share_count += 1
			}
		}
	}
	return info, true
}

@(private)
hyb_build_server_hello :: proc(
	msg: []u8,
	session: []u8,
	group: u16,
	pub_key: []u8,
	hrr: bool,
	cookie: []u8,
) -> (n: int, ok: bool) {
	w: Writer
	writer_init(&w, msg)
	if !writer_u8(&w, hs_server_hello) || !writer_u24(&w, 0) || !writer_u16(&w, TLS12_VERSION) {
		return 0, false
	}
	if hrr {
		for b in HELLO_RETRY_RANDOM {
			if !writer_u8(&w, b) {
				return 0, false
			}
		}
	} else {
		for i in 0 ..< 32 {
			if !writer_u8(&w, u8(0xa0 + i)) {
				return 0, false
			}
		}
	}
	if !writer_u8(&w, u8(len(session))) || !writer_bytes(&w, session) ||
	   !writer_u16(&w, 0x1301) || !writer_u8(&w, 0) {
		return 0, false
	}
	ext_off := w.len
	if !writer_u16(&w, 0) || !writer_u16(&w, ext_supported_versions) || !writer_u16(&w, 2) ||
	   !writer_u16(&w, TLS13_VERSION) {
		return 0, false
	}
	if hrr {
		if !writer_u16(&w, ext_key_share) || !writer_u16(&w, 2) || !writer_u16(&w, group) {
			return 0, false
		}
		if len(cookie) > 0 {
			if !writer_u16(&w, ext_cookie) || !writer_u16(&w, u16(2 + len(cookie))) ||
			   !writer_u16(&w, u16(len(cookie))) || !writer_bytes(&w, cookie) {
				return 0, false
			}
		}
	} else if !writer_u16(&w, ext_key_share) || !writer_u16(&w, u16(4 + len(pub_key))) ||
	   !writer_u16(&w, group) || !writer_u16(&w, u16(len(pub_key))) || !writer_bytes(&w, pub_key) {
		return 0, false
	}
	if !writer_set_u16(&w, ext_off, u16(w.len - (ext_off + 2))) {
		return 0, false
	}
	if !writer_set_u24(&w, 1, w.len - 4) {
		return 0, false
	}
	return w.len, true
}

@(private)
hyb_finish_server_keys :: proc(t: ^testing.T, srv: ^Test_Server, shared: []u8) -> bool {
	sh_digest: [48]u8 = ---
	hash.final(&srv.tr, sh_digest[:32], true)
	early: [48]u8 = {}
	if key_schedule_extract_early(.SHA256, early[:32]) != .None {
		return false
	}
	if key_schedule_advance(.SHA256, early[:32], shared, srv.handshake_secret[:32]) != .None {
		testing.expect(t, false, "server handshake secret")
		return false
	}
	if key_schedule_traffic_secret(
		.SHA256, srv.handshake_secret[:32], "c hs traffic", sh_digest[:32], srv.client_hs_secret[:32],
	) != .None {
		return false
	}
	if key_schedule_traffic_secret(
		.SHA256, srv.handshake_secret[:32], "s hs traffic", sh_digest[:32], srv.server_hs_secret[:32],
	) != .None {
		return false
	}
	if record_init_keys(&srv.rec, true, srv.server_hs_secret[:32]) != .None {
		return false
	}
	return record_init_keys(&srv.rec, false, srv.client_hs_secret[:32]) == .None
}

@(private)
hyb_server_hybrid_share :: proc(client_share: []u8, server_share: []u8) -> (secret: [64]u8, ok: bool) {
	if len(client_share) != X25519MLKEM768_CLIENT_SHARE_SIZE ||
	   len(server_share) != X25519MLKEM768_SERVER_SHARE_SIZE {
		return {}, false
	}
	if !mlkem.encaps_ek_raw_bytes(
		.ML_KEM_768, client_share[:X25519MLKEM768_MLKEM_EK_SIZE],
		secret[:32], server_share[:X25519MLKEM768_MLKEM_CT_SIZE],
	) {
		return {}, false
	}
	srv_priv: ecdh.Private_Key = {}
	defer ecdh.private_key_clear(&srv_priv)
	if !ecdh.private_key_generate(&srv_priv, .X25519) {
		return {}, false
	}
	ecdh.private_key_public_bytes(&srv_priv, server_share[X25519MLKEM768_MLKEM_CT_SIZE:])
	peer: ecdh.Public_Key = {}
	if !ecdh.public_key_set_bytes(
		&peer, .X25519, client_share[X25519MLKEM768_MLKEM_EK_SIZE:],
	) {
		return {}, false
	}
	if !ecdh.ecdh(&srv_priv, &peer, secret[32:]) {
		return {}, false
	}
	return secret, true
}

@(private)
hyb_run_loopback_choice :: proc(t: ^testing.T, hybrid_on, choose_hybrid: bool) {
	hybrid_state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&hybrid_state)
	alpn_arr := [1]string{"http/1.1"}
	cfg := Client_Config{server_name = "localhost", alpn = alpn_arr[:], insecure_skip_verify = true}
	if hybrid_on {
		cfg.hybrid = &hybrid_state
	}
	client: Client = {}
	defer client_reset(&client)
	testing.expect_value(t, client_init(&client, cfg), Error.None)
	hello: [2048]u8 = {}
	hn, herr := client_start_handshake(&client, hello[:])
	if !testing.expectf(t, herr == .None, "start handshake: %v", herr) {
		return
	}
	ch := hello[5:hn]
	info, pok := hyb_parse_client_hello(ch)
	if !testing.expect(t, pok, "parse client hello") {
		return
	}
	expected_group := Named_Group.X25519
	if choose_hybrid {
		expected_group = .X25519MLKEM768
	}
	testing.expect_value(t, info.group_count, hybrid_on ? 3 : 2)
	testing.expect_value(t, info.share_count, hybrid_on ? 2 : 1)
	if hybrid_on {
		testing.expect_value(t, info.groups[0], GROUP_X25519MLKEM768)
		testing.expect_value(t, info.groups[1], group_x25519)
		testing.expect_value(t, info.groups[2], group_secp256r1)
		testing.expect_value(t, info.share_groups[0], GROUP_X25519MLKEM768)
		testing.expect_value(t, len(info.shares[0]), X25519MLKEM768_CLIENT_SHARE_SIZE)
		testing.expect_value(t, info.share_groups[1], group_x25519)
		testing.expect_value(t, len(info.shares[1]), 32)
	} else {
		testing.expect_value(t, info.share_groups[0], group_x25519)
		testing.expect_value(t, len(info.shares[0]), 32)
	}
	cert := decode_hex(t, ed_cert_hex)
	defer delete(cert)
	srv := make_srv(t, cert)
	sh_msg: [2048]u8 = {}
	sh_len := 0
	shared: [64]u8 = {}
	defer crypto.zero_explicit(&shared, size_of(shared))
	if choose_hybrid {
		client_share := info.shares[0]
		server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
		hyb_secret, hok := hyb_server_hybrid_share(client_share, server_share[:])
		if !testing.expect(t, hok, "server hybrid share") {
			return
		}
		defer crypto.zero_explicit(&hyb_secret, size_of(hyb_secret))
		copy(shared[:], hyb_secret[:])
		sh_len, _ = hyb_build_server_hello(
			sh_msg[:], info.session, GROUP_X25519MLKEM768, server_share[:], false, nil,
		)
	} else {
		client_share: []u8 = info.shares[0]
		if hybrid_on {
			client_share = info.shares[1]
		}
		srv_priv: ecdh.Private_Key = {}
		defer ecdh.private_key_clear(&srv_priv)
		if !testing.expect(t, ecdh.private_key_generate(&srv_priv, .X25519), "server x25519 key") {
			return
		}
		spub: [32]u8 = ---
		ecdh.private_key_public_bytes(&srv_priv, spub[:])
		peer: ecdh.Public_Key = {}
		if !testing.expect(t, ecdh.public_key_set_bytes(&peer, .X25519, client_share), "client x25519 pub") {
			return
		}
		if !testing.expect(t, ecdh.ecdh(&srv_priv, &peer, shared[:32]), "server x25519 ecdh") {
			return
		}
		sh_len, _ = hyb_build_server_hello(
			sh_msg[:], info.session, group_x25519, spub[:], false, nil,
		)
	}
	if !testing.expect(t, sh_len > 0, "build server hello") {
		return
	}
	shared_len := choose_hybrid ? 64 : 32
	hash.init(&srv.tr, .SHA256)
	hash.update(&srv.tr, ch)
	hash.update(&srv.tr, sh_msg[:sh_len])
	if !hyb_finish_server_keys(t, &srv, shared[:shared_len]) {
		return
	}
	wire: [2048]u8 = {}
	shn, s_err := record_write_plain(wire[:], content_handshake, TLS12_VERSION, sh_msg[:sh_len])
	if !testing.expect_value(t, s_err, Error.None) {
		return
	}
	send_buf: [4096]u8 = {}
	consumed, out_n, ev, ferr := client_feed(&client, wire[:shn], send_buf[:])
	testing.expect_value(t, ferr, Error.Need_More_Data)
	testing.expect_value(t, consumed, shn)
	testing.expect_value(t, out_n, 0)
	testing.expect_value(t, ev.kind, Event_Kind.None)
	testing.expect_value(t, client_state(&client), State.Wait_Encrypted_Extensions)
	testing.expect_value(t, client_negotiated_group(&client), expected_group)
	if hybrid_on {
		expect_zero(t, state_bytes(&hybrid_state), "hybrid state zero after ServerHello")
		testing.expect(t, client.cfg.hybrid == nil, "hybrid pointer released after ServerHello")
	}
	flight_n, fok := srv_build_flight(&srv, wire[:])
	if !testing.expect(t, fok, "server flight") {
		return
	}
	consumed, out_n, ev, ferr = client_feed(&client, wire[:flight_n], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, consumed, flight_n)
	testing.expect_value(t, ev.kind, Event_Kind.Handshake_Complete)
	testing.expect_value(t, client_state(&client), State.Connected)
	testing.expect_value(t, client_negotiated_group(&client), expected_group)
	testing.expect(t, out_n > 6, "client flight written")
	testing.expect(t, bytes.equal(client.handshake_secret[:32], srv.handshake_secret[:32]), "handshake secret agrees")
	testing.expect(t, client.hash_len == 32 && srv.hash_len == 32, "hash lengths")
}

@(test)
test_hybrid_loopback_chosen :: proc(t: ^testing.T) {
	hyb_run_loopback_choice(t, true, true)
}

@(test)
test_hybrid_loopback_x25519_chosen :: proc(t: ^testing.T) {
	hyb_run_loopback_choice(t, true, false)
}

@(test)
test_hybrid_loopback_hrr_p256 :: proc(t: ^testing.T) {
	hybrid_state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&hybrid_state)
	alpn_arr := [1]string{"http/1.1"}
	cfg := Client_Config{
		server_name = "localhost",
		alpn = alpn_arr[:],
		insecure_skip_verify = true,
		hybrid = &hybrid_state,
	}
	client: Client = {}
	defer client_reset(&client)
	testing.expect_value(t, client_init(&client, cfg), Error.None)
	hello: [2048]u8 = {}
	hn, herr := client_start_handshake(&client, hello[:])
	if !testing.expectf(t, herr == .None, "start handshake: %v", herr) {
		return
	}
	ch := hello[5:hn]
	info, pok := hyb_parse_client_hello(ch)
	if !testing.expect(t, pok, "parse CH1") {
		return
	}
	cert := decode_hex(t, ed_cert_hex)
	defer delete(cert)
	srv := make_srv(t, cert)
	hrr_msg: [256]u8 = {}
	hrr_len, _ := hyb_build_server_hello(
		hrr_msg[:], info.session, group_secp256r1, nil, true, transmute([]u8)string("abcd"),
	)
	if !testing.expect(t, hrr_len > 0, "build HRR") {
		return
	}
	ch_digest: [48]u8 = ---
	hash.init(&srv.tr, .SHA256)
	hash.update(&srv.tr, ch)
	hash.final(&srv.tr, ch_digest[:32], true)
	msg_hash: [36]u8 = ---
	msg_hash[0] = hs_message_hash
	msg_hash[3] = 32
	copy(msg_hash[4:], ch_digest[:32])
	hash.init(&srv.tr, .SHA256)
	hash.update(&srv.tr, msg_hash[:])
	hash.update(&srv.tr, hrr_msg[:hrr_len])
	wire: [2048]u8 = {}
	hrn, _ := record_write_plain(wire[:], content_handshake, TLS12_VERSION, hrr_msg[:hrr_len])
	send_buf: [4096]u8 = {}
	out_n: int
	consumed, sw, ev, ferr := client_feed(&client, wire[:hrn], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, consumed, hrn)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	testing.expect_value(t, client_state(&client), State.Wait_Server_Hello)
	testing.expect(t, sw > 5 && send_buf[0] == content_handshake, "CH2 record written")
	expect_zero(t, state_bytes(&hybrid_state), "hybrid state zero after HRR")
	testing.expect(t, client.cfg.hybrid == nil, "hybrid pointer released after HRR")
	ch2 := send_buf[5:sw]
	info2, pok2 := hyb_parse_client_hello(ch2)
	if !testing.expect(t, pok2, "parse CH2") {
		return
	}
	testing.expect_value(t, info2.group_count, 3)
	testing.expect_value(t, info2.share_count, 1)
	testing.expect_value(t, info2.share_groups[0], group_secp256r1)
	testing.expect_value(t, len(info2.shares[0]), 65)
	ck, cok := find_ext_msg(ch2, ext_cookie)
	testing.expect(t, cok && len(ck) == 6 && string(ck[2:6]) == "abcd", "CH2 cookie")
	hash.update(&srv.tr, ch2)
	peer: ecdh.Public_Key = {}
	if !testing.expect(t, ecdh.public_key_set_bytes(&peer, .SECP256R1, info2.shares[0]), "CH2 p256 share") {
		return
	}
	srv_priv: ecdh.Private_Key = {}
	defer ecdh.private_key_clear(&srv_priv)
	if !testing.expect(t, ecdh.private_key_generate(&srv_priv, .SECP256R1), "server p256 key") {
		return
	}
	spub: [65]u8 = ---
	ecdh.private_key_public_bytes(&srv_priv, spub[:])
	shared: [64]u8 = {}
	defer crypto.zero_explicit(&shared, size_of(shared))
	if !testing.expect(t, ecdh.ecdh(&srv_priv, &peer, shared[:32]), "server p256 ecdh") {
		return
	}
	sh_msg: [256]u8 = {}
	sh_len, _ := hyb_build_server_hello(sh_msg[:], info2.session, group_secp256r1, spub[:], false, nil)
	if !testing.expect(t, sh_len > 0, "build final ServerHello") {
		return
	}
	hash.update(&srv.tr, sh_msg[:sh_len])
	if !hyb_finish_server_keys(t, &srv, shared[:32]) {
		return
	}
	shn, _ := record_write_plain(wire[:], content_handshake, TLS12_VERSION, sh_msg[:sh_len])
	consumed, out_n, ev, ferr = client_feed(&client, wire[:shn], send_buf[:])
	testing.expect_value(t, ferr, Error.Need_More_Data)
	testing.expect_value(t, consumed, shn)
	testing.expect_value(t, out_n, 0)
	testing.expect_value(t, ev.kind, Event_Kind.None)
	testing.expect_value(t, client_state(&client), State.Wait_Encrypted_Extensions)
	testing.expect_value(t, client_negotiated_group(&client), Named_Group.SECP256R1)
	flight_n, fok := srv_build_flight(&srv, wire[:])
	if !testing.expect(t, fok, "server flight") {
		return
	}
	consumed, out_n, ev, ferr = client_feed(&client, wire[:flight_n], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, consumed, flight_n)
	testing.expect_value(t, ev.kind, Event_Kind.Handshake_Complete)
	testing.expect_value(t, client_state(&client), State.Connected)
	testing.expect_value(t, client_negotiated_group(&client), Named_Group.SECP256R1)
	testing.expect(t, out_n > 6, "client flight written")
	testing.expect(t, bytes.equal(client.handshake_secret[:32], srv.handshake_secret[:32]), "handshake secret agrees")
}
