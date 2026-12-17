package onaz_tls

import "core:bytes"
import "core:crypto/ecdh"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:testing"

parse_client_hello :: proc(ch: []u8) -> (session: []u8, pub: []u8, ok: bool) {
	if len(ch) < 4 || ch[0] != hs_client_hello {
		return nil, nil, false
	}
	r: Reader
	reader_init(&r, ch[4:])
	if _, vok := reader_u16(&r); !vok {
		return nil, nil, false
	}
	if _, rok := reader_bytes(&r, 32); !rok {
		return nil, nil, false
	}
	sid_len, slok := reader_u8(&r)
	if !slok {
		return nil, nil, false
	}
	sid, sidok := reader_bytes(&r, int(sid_len))
	if !sidok {
		return nil, nil, false
	}
	cs_len, csok := reader_u16(&r)
	if !csok {
		return nil, nil, false
	}
	if _, cok := reader_bytes(&r, int(cs_len)); !cok {
		return nil, nil, false
	}
	cm_len, cmok := reader_u8(&r)
	if !cmok {
		return nil, nil, false
	}
	if _, cmb := reader_bytes(&r, int(cm_len)); !cmb {
		return nil, nil, false
	}
	ext_len, eok := reader_u16(&r)
	if !eok {
		return nil, nil, false
	}
	exts, exok := reader_bytes(&r, int(ext_len))
	if !exok || reader_remaining(&r) != 0 {
		return nil, nil, false
	}
	er: Reader
	reader_init(&er, exts)
	for reader_remaining(&er) > 0 {
		typ, ext_data, xok := next_ext(&er)
		if !xok {
			return nil, nil, false
		}
		if typ == ext_key_share {
			kr: Reader
			reader_init(&kr, ext_data)
			if _, lok := reader_u16(&kr); !lok {
				return nil, nil, false
			}
			grp, gok := reader_u16(&kr)
			klen, klok := reader_u16(&kr)
			key, keyok := reader_bytes(&kr, int(klen))
			if !gok || !klok || !keyok || grp != group_x25519 {
				return nil, nil, false
			}
			return sid, key, true
		}
	}
	return nil, nil, false
}

find_ext_msg :: proc(msg: []u8, want: u16) -> (ext_data: []u8, ok: bool) {
	if len(msg) < 4 {
		return nil, false
	}
	r: Reader
	reader_init(&r, msg[4:])
	if want == ext_supported_versions || want == ext_server_name || want == ext_signature_algorithms ||
	   want == ext_supported_groups || want == ext_key_share || want == ext_alpn || want == ext_cookie {
		// ClientHello layout before extensions.
	}
	if _, vok := reader_u16(&r); !vok {
		return nil, false
	}
	if _, rok := reader_bytes(&r, 32); !rok {
		return nil, false
	}
	sid_len, slok := reader_u8(&r)
	if !slok {
		return nil, false
	}
	if _, sidok := reader_bytes(&r, int(sid_len)); !sidok {
		return nil, false
	}
	cs_len, csok := reader_u16(&r)
	if !csok {
		return nil, false
	}
	if _, cok := reader_bytes(&r, int(cs_len)); !cok {
		return nil, false
	}
	cm_len, cmok := reader_u8(&r)
	if !cmok {
		return nil, false
	}
	if _, cmb := reader_bytes(&r, int(cm_len)); !cmb {
		return nil, false
	}
	ext_len, eok := reader_u16(&r)
	if !eok {
		return nil, false
	}
	exts, exok := reader_bytes(&r, int(ext_len))
	if !exok {
		return nil, false
	}
	er: Reader
	reader_init(&er, exts)
	for reader_remaining(&er) > 0 {
		typ, found_data, xok := next_ext(&er)
		if !xok {
			return nil, false
		}
		if typ == want {
			return found_data, true
		}
	}
	return nil, false
}

@(test)
test_client_hello_hrr :: proc(t: ^testing.T) {
	cfg := Client_Config{server_name = "localhost", insecure_skip_verify = true}
	c: Client
	testing.expect_value(t, client_init(&c, cfg), Error.None)
	hello: [1024]u8 = {}
	wn, err := client_start_handshake(&c, hello[:])
	testing.expect_value(t, err, Error.None)
	session, cpub, ok := parse_client_hello(hello[5:wn])
	testing.expect(t, ok && len(cpub) == 32, "parse client hello")
	_ = cpub
	sh_msg: [256]u8 = {}
	w: Writer
	writer_init(&w, sh_msg[:])
	writer_u8(&w, hs_server_hello)
	len_off := w.len
	writer_u24(&w, 0)
	writer_u16(&w, TLS12_VERSION)
	writer_bytes(&w, HELLO_RETRY_RANDOM[:])
	writer_u8(&w, SESSION_ID_LEN)
	writer_bytes(&w, session)
	writer_u16(&w, 0x1301)
	writer_u8(&w, 0)
	ext_off := w.len
	writer_u16(&w, 0)
	writer_u16(&w, ext_supported_versions)
	writer_u16(&w, 2)
	writer_u16(&w, TLS13_VERSION)
	writer_u16(&w, ext_key_share)
	writer_u16(&w, 2)
	writer_u16(&w, group_secp256r1)
	writer_u16(&w, ext_cookie)
	writer_u16(&w, 6)
	writer_u16(&w, 4)
	writer_bytes(&w, transmute([]u8)string("abcd"))
	writer_set_u16(&w, ext_off, u16(w.len - (ext_off + 2)))
	writer_set_u24(&w, len_off, w.len - 4)
	hrr_len := w.len
	wire: [512]u8 = {}
	hn, rerr := record_write_plain(wire[:], content_handshake, TLS12_VERSION, sh_msg[:hrr_len])
	testing.expect_value(t, rerr, Error.None)
	send_buf: [4096]u8 = {}
	consumed, sw, ev, ferr := client_feed(&c, wire[:hn], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, consumed, hn)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	testing.expect_value(t, client_state(&c), State.Wait_Server_Hello)
	testing.expect(t, sw > 5, "CH2 written")
	testing.expect_value(t, send_buf[0], content_handshake)
	ch2 := send_buf[5:sw]
	ks, ksok := find_ext_msg(ch2, ext_key_share)
	testing.expect(t, ksok && len(ks) == 4 + 2 + 65, "CH2 p256 keyshare")
	if ksok && len(ks) >= 6 {
		testing.expect_value(t, get_u16(ks[2:4]), group_secp256r1)
		testing.expect_value(t, int(get_u16(ks[4:6])), 65)
	}
	ck, cok := find_ext_msg(ch2, ext_cookie)
	testing.expect(t, cok && len(ck) == 6, "CH2 cookie")
	if cok && len(ck) == 6 {
		testing.expect_value(t, int(get_u16(ck[:2])), 4)
		testing.expect(t, string(ck[2:6]) == "abcd", "cookie value")
	}
}

make_srv :: proc(t: ^testing.T, cert: []u8) -> Test_Server {
	srv: Test_Server = {}
	srv.rec.hash_algo = .SHA256
	srv.rec.aead_algo = .AES_GCM_128
	srv.rec.hash_len = 32
	srv.rec.key_len = 16
	srv.hash_algo = .SHA256
	srv.aead_algo = .AES_GCM_128
	srv.hash_len = 32
	srv.key_len = 16
	srv.cert = cert
	seed := decode_hex(t, ed_seed_hex)
	defer delete(seed)
	if !testing.expect(t, ed25519.private_key_set_bytes(&srv.ed_priv, seed), "ed key") {
		return srv
	}
	return srv
}

srv_build_flight :: proc(srv: ^Test_Server, record_out: []u8) -> (written: int, ok: bool) {
	flight: [2048]u8 = {}
	w: Writer
	writer_init(&w, flight[:])
	// EncryptedExtensions with ALPN http/1.1.
	start := w.len
	writer_u8(&w, hs_encrypted_extensions)
	l_off := w.len
	writer_u24(&w, 0)
	body := w.len
	writer_u16(&w, 0)
	writer_u16(&w, ext_alpn)
	writer_u16(&w, 11)
	writer_u16(&w, 9)
	writer_u8(&w, 8)
	writer_bytes(&w, transmute([]u8)string("http/1.1"))
	writer_set_u16(&w, body, u16(w.len - (body + 2)))
	writer_set_u24(&w, l_off, w.len - start - 4)
	hash.update(&srv.tr, flight[start:w.len])
	// Certificate.
	start = w.len
	writer_u8(&w, hs_certificate)
	l_off = w.len
	writer_u24(&w, 0)
	writer_u8(&w, 0)
	list_off := w.len
	writer_u24(&w, 0)
	list_body := w.len
	writer_u24(&w, len(srv.cert))
	writer_bytes(&w, srv.cert)
	writer_u16(&w, 0)
	writer_set_u24(&w, list_off, w.len - list_body)
	writer_set_u24(&w, l_off, w.len - start - 4)
	hash.update(&srv.tr, flight[start:w.len])
	// CertificateVerify.
	digest: [48]u8 = ---
	hash.final(&srv.tr, digest[:srv.hash_len], true)
	content: [64 + 34 + 48]u8 = ---
	for i in 0 ..< 64 {
		content[i] = 0x20
	}
	ctx_bytes := transmute([]u8)string(SERVER_VERIFY_CONTEXT)
	copy(content[64:], ctx_bytes)
	cn := 64 + len(ctx_bytes)
	content[cn] = 0
	cn += 1
	copy(content[cn:], digest[:srv.hash_len])
	cn += srv.hash_len
	sig: [64]u8 = ---
	ed25519.sign(&srv.ed_priv, content[:cn], sig[:])
	start = w.len
	writer_u8(&w, hs_certificate_verify)
	l_off = w.len
	writer_u24(&w, 0)
	writer_u16(&w, sig_ed25519)
	writer_u16(&w, 64)
	writer_bytes(&w, sig[:])
	writer_set_u24(&w, l_off, w.len - start - 4)
	hash.update(&srv.tr, flight[start:w.len])
	// Finished.
	hash.final(&srv.tr, digest[:srv.hash_len], true)
	verify: [48]u8 = ---
	key_schedule_finished_mac(srv.hash_algo, srv.server_hs_secret[:srv.hash_len], digest[:srv.hash_len], verify[:srv.hash_len])
	start = w.len
	writer_u8(&w, hs_finished)
	l_off = w.len
	writer_u24(&w, 0)
	writer_bytes(&w, verify[:srv.hash_len])
	writer_set_u24(&w, l_off, w.len - start - 4)
	hash.update(&srv.tr, flight[start:w.len])
	// Application secrets.
	app_digest: [48]u8 = ---
	hash.final(&srv.tr, app_digest[:srv.hash_len], true)
	zeros: [48]u8 = {}
	key_schedule_advance(srv.hash_algo, srv.handshake_secret[:srv.hash_len], zeros[:srv.hash_len], srv.master_secret[:srv.hash_len])
	key_schedule_traffic_secret(srv.hash_algo, srv.master_secret[:srv.hash_len], "c ap traffic", app_digest[:srv.hash_len], srv.client_app_secret[:srv.hash_len])
	key_schedule_traffic_secret(srv.hash_algo, srv.master_secret[:srv.hash_len], "s ap traffic", app_digest[:srv.hash_len], srv.server_app_secret[:srv.hash_len])
	key_schedule_traffic_secret(srv.hash_algo, srv.master_secret[:srv.hash_len], "exp master", app_digest[:srv.hash_len], srv.exporter_master[:srv.hash_len])
	n, err := record_encrypt_inner(&srv.rec, record_out, content_handshake, flight[:w.len])
	if err != .None {
		return 0, false
	}
	if ikey_err := record_init_keys(&srv.rec, true, srv.server_app_secret[:srv.hash_len]); ikey_err != .None {
		return 0, false
	}
	return n, true
}

@(test)
test_loopback_handshake_and_app :: proc(t: ^testing.T) {
	cert := decode_hex(t, ed_cert_hex)
	defer delete(cert)
	srv := make_srv(t, cert)

	alpn_arr := [1]string{"http/1.1"}
	cfg := Client_Config{server_name = "localhost", alpn = alpn_arr[:], insecure_skip_verify = true}
	client: Client = {}
	testing.expect_value(t, client_init(&client, cfg), Error.None)
	hello: [2048]u8 = {}
	hn, err := client_start_handshake(&client, hello[:])
	testing.expect_value(t, err, Error.None)
	ch := hello[5:hn]
	session, cpub, pok := parse_client_hello(ch)
	testing.expect(t, pok, "parse CH")
	srv_key: ecdh.Private_Key = {}
	testing.expect(t, ecdh.private_key_generate(&srv_key, .X25519), "srv key")
	defer ecdh.private_key_clear(&srv_key)
	spub: [32]u8 = ---
	ecdh.private_key_public_bytes(&srv_key, spub[:])
	pub_k: ecdh.Public_Key = {}
	testing.expect(t, ecdh.public_key_set_bytes(&pub_k, .X25519, cpub), "client pub")
	shared: [32]u8 = ---
	testing.expect(t, ecdh.ecdh(&srv_key, &pub_k, shared[:]), "ecdh")
	hash.init(&srv.tr, .SHA256)
	hash.update(&srv.tr, ch)
	sh_msg: [256]u8 = {}
	sw: Writer
	writer_init(&sw, sh_msg[:])
	writer_u8(&sw, hs_server_hello)
	l_off := sw.len
	writer_u24(&sw, 0)
	writer_u16(&sw, TLS12_VERSION)
	sr: [32]u8 = {}
	for i in 0 ..< 32 {
		sr[i] = u8(0xa0 + i)
	}
	writer_bytes(&sw, sr[:])
	writer_u8(&sw, SESSION_ID_LEN)
	writer_bytes(&sw, session)
	writer_u16(&sw, 0x1301)
	writer_u8(&sw, 0)
	ext_off := sw.len
	writer_u16(&sw, 0)
	writer_u16(&sw, ext_supported_versions)
	writer_u16(&sw, 2)
	writer_u16(&sw, TLS13_VERSION)
	writer_u16(&sw, ext_key_share)
	writer_u16(&sw, 36)
	writer_u16(&sw, group_x25519)
	writer_u16(&sw, 32)
	writer_bytes(&sw, spub[:])
	writer_set_u16(&sw, ext_off, u16(sw.len - (ext_off + 2)))
	writer_set_u24(&sw, l_off, sw.len - 4)
	sh_len := sw.len
	hash.update(&srv.tr, sh_msg[:sh_len])
	sh_digest: [48]u8 = ---
	hash.final(&srv.tr, sh_digest[:32], true)
	early: [48]u8 = {}
	key_schedule_extract_early(.SHA256, early[:32])
	key_schedule_advance(.SHA256, early[:32], shared[:], srv.handshake_secret[:32])
	key_schedule_traffic_secret(.SHA256, srv.handshake_secret[:32], "c hs traffic", sh_digest[:32], srv.client_hs_secret[:32])
	key_schedule_traffic_secret(.SHA256, srv.handshake_secret[:32], "s hs traffic", sh_digest[:32], srv.server_hs_secret[:32])
	testing.expect_value(t, record_init_keys(&srv.rec, true, srv.server_hs_secret[:32]), Error.None)
	testing.expect_value(t, record_init_keys(&srv.rec, false, srv.client_hs_secret[:32]), Error.None)

	wire: [2048]u8 = {}
	shn, shw := record_write_plain(wire[:], content_handshake, TLS12_VERSION, sh_msg[:sh_len])
	testing.expect_value(t, shw, Error.None)
	send_buf: [4096]u8 = {}
	consumed, out_n, ev, ferr := client_feed(&client, wire[:shn], send_buf[:])
	testing.expect_value(t, ferr, Error.Need_More_Data)
	testing.expect_value(t, consumed, shn)
	testing.expect_value(t, out_n, 0)
	testing.expect_value(t, ev.kind, Event_Kind.None)
	testing.expect_value(t, client_state(&client), State.Wait_Encrypted_Extensions)

	flight_n, fok := srv_build_flight(&srv, wire[:])
	testing.expect(t, fok, "build server flight")
	consumed, out_n, ev, ferr = client_feed(&client, wire[:flight_n], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, consumed, flight_n)
	testing.expect_value(t, ev.kind, Event_Kind.Handshake_Complete)
	testing.expect(t, out_n > 6, "client flight written")
	testing.expect_value(t, client_state(&client), State.Connected)
	testing.expect_value(t, client_negotiated_cipher(&client), Cipher_Suite.TLS_AES_128_GCM_SHA256)
	testing.expect(t, client_negotiated_alpn(&client) == "http/1.1", "alpn")

	testing.expect_value(t, send_buf[0], content_change_cipher_spec)
	client_fin_rec := send_buf[6:out_n]
	inner, fin_data, derr := record_decrypt_record(&srv.rec, client_fin_rec)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, inner, content_handshake)
	fin_digest: [48]u8 = ---
	hash.final(&srv.tr, fin_digest[:32], true)
	expect_fin: [48]u8 = ---
	key_schedule_finished_mac(.SHA256, srv.client_hs_secret[:32], fin_digest[:32], expect_fin[:32])
	testing.expect(t, len(fin_data) == 36 && fin_data[0] == hs_finished, "client finished message")
	testing.expect(t, len(fin_data) == 36 && bytes.equal(fin_data[4:36], expect_fin[:32]), "client finished verify")
	testing.expect_value(t, record_init_keys(&srv.rec, false, srv.client_app_secret[:32]), Error.None)

	hello_pt := transmute([]u8)string("hello")
	an, aerr := client_encrypt(&client, wire[:], hello_pt)
	testing.expect_value(t, aerr, Error.None)
	inner_h, data_h, derr_h := record_decrypt_record(&srv.rec, wire[:an])
	testing.expect_value(t, derr_h, Error.None)
	testing.expect_value(t, inner_h, content_application_data)
	testing.expect(t, bytes.equal(data_h, hello_pt), "client app data")

	world_pt := transmute([]u8)string("world")
	bn, berr := record_encrypt_inner(&srv.rec, wire[:], content_application_data, world_pt)
	testing.expect_value(t, berr, Error.None)
	consumed, out_n, ev, ferr = client_feed(&client, wire[:bn], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, consumed, bn)
	testing.expect_value(t, ev.kind, Event_Kind.Application_Data)
	testing.expect(t, bytes.equal(ev.data, world_pt), "server app data")

	exp1: [32]u8 = {}
	exp2: [32]u8 = {}
	testing.expect_value(t, client_channel_binding_exporter(&client, exp1[:]), Error.None)
	testing.expect_value(t, client_channel_binding_exporter(&client, exp2[:]), Error.None)
	testing.expect(t, bytes.equal(exp1[:], exp2[:]), "exporter stable")
	nonzero := false
	for b in exp1 {
		if b != 0 {
			nonzero = true
		}
	}
	testing.expect(t, nonzero, "exporter nonzero")
	tmp: Client = {}
	tmp.hash_algo = .SHA256
	tmp.hash_len = 32
	tmp.exporter_master = srv.exporter_master
	exp3: [32]u8 = {}
	testing.expect_value(t, key_schedule_exporter(&tmp, exp3[:]), Error.None)
	testing.expect(t, bytes.equal(exp1[:], exp3[:]), "exporter matches server")

	// KeyUpdate with update_not_requested, then request_update and client response.
	ku: [5]u8 = {hs_key_update, 0, 0, 1, 0}
	kn, kerr := record_encrypt_inner(&srv.rec, wire[:], content_handshake, ku[:])
	testing.expect_value(t, kerr, Error.None)
	testing.expect_value(t, key_schedule_update_secret(.SHA256, srv.server_app_secret[:32]), Error.None)
	testing.expect_value(t, record_init_keys(&srv.rec, true, srv.server_app_secret[:32]), Error.None)
	consumed, out_n, ev, ferr = client_feed(&client, wire[:kn], send_buf[:])
	testing.expect_value(t, ferr, Error.Need_More_Data)
	testing.expect_value(t, consumed, kn)
	after_pt := transmute([]u8)string("afterku")
	kn, kerr = record_encrypt_inner(&srv.rec, wire[:], content_application_data, after_pt)
	testing.expect_value(t, kerr, Error.None)
	consumed, out_n, ev, ferr = client_feed(&client, wire[:kn], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Application_Data)
	testing.expect(t, bytes.equal(ev.data, after_pt), "data after server key update")

	ku_req: [5]u8 = {hs_key_update, 0, 0, 1, 1}
	kn, kerr = record_encrypt_inner(&srv.rec, wire[:], content_handshake, ku_req[:])
	testing.expect_value(t, kerr, Error.None)
	testing.expect_value(t, key_schedule_update_secret(.SHA256, srv.server_app_secret[:32]), Error.None)
	testing.expect_value(t, record_init_keys(&srv.rec, true, srv.server_app_secret[:32]), Error.None)
	consumed, out_n, ev, ferr = client_feed(&client, wire[:kn], send_buf[:])
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, ev.kind, Event_Kind.Need_Flush)
	testing.expect_value(t, consumed, kn)
	inner_k, ku_resp, kderr := record_decrypt_record(&srv.rec, send_buf[:out_n])
	testing.expect_value(t, kderr, Error.None)
	testing.expect_value(t, inner_k, content_handshake)
	testing.expect(t, len(ku_resp) == 5 && ku_resp[0] == hs_key_update && ku_resp[4] == 0, "key update response")
	testing.expect_value(t, key_schedule_update_secret(.SHA256, srv.client_app_secret[:32]), Error.None)
	testing.expect_value(t, record_init_keys(&srv.rec, false, srv.client_app_secret[:32]), Error.None)
	post_pt := transmute([]u8)string("postku")
	an, aerr = client_encrypt(&client, wire[:], post_pt)
	testing.expect_value(t, aerr, Error.None)
	inner_p, data_p, derr_p := record_decrypt_record(&srv.rec, wire[:an])
	testing.expect_value(t, derr_p, Error.None)
	testing.expect_value(t, inner_p, content_application_data)
	testing.expect(t, bytes.equal(data_p, post_pt), "data after client key update")

	close_n, clerr := client_close_notify(&client, wire[:])
	testing.expect_value(t, clerr, Error.None)
	testing.expect_value(t, client_state(&client), State.Closing)
	inner_c, data_c, derr_c := record_decrypt_record(&srv.rec, wire[:close_n])
	testing.expect_value(t, derr_c, Error.None)
	testing.expect_value(t, inner_c, content_alert)
	testing.expect(t, len(data_c) == 2 && data_c[0] == 1 && data_c[1] == 0, "client close_notify")
	alert_body: [2]u8 = {1, 0}
	sn, serr := record_encrypt_inner(&srv.rec, wire[:], content_alert, alert_body[:])
	testing.expect_value(t, serr, Error.None)
	consumed, out_n, ev, ferr = client_feed(&client, wire[:sn], send_buf[:])
	testing.expect_value(t, ferr, Error.Close_Notify)
	testing.expect_value(t, consumed, sn)
	testing.expect_value(t, ev.kind, Event_Kind.Close_Notify)
	testing.expect_value(t, client_state(&client), State.Closed)
	client_reset(&client)
	testing.expect_value(t, client_state(&client), State.Init)
}

verify_pass_cb :: proc(certs_der: [][]u8, server_name: string, user_data: rawptr) -> bool {
	_ = user_data
	return len(certs_der) == 1 && len(certs_der[0]) > 0 && server_name == "localhost"
}

verify_fail_cb :: proc(certs_der: [][]u8, server_name: string, user_data: rawptr) -> bool {
	_ = certs_der
	_ = server_name
	_ = user_data
	return false
}

@(test)
test_certificate_verification_paths :: proc(t: ^testing.T) {
	cert := decode_hex(t, ed_cert_hex)
	defer delete(cert)
	certs := [1][]u8{cert}
	c: Client = {}
	cfg_fail := Client_Config{server_name = "localhost", verify_cert = verify_fail_cb}
	testing.expect_value(t, client_init(&c, cfg_fail), Error.None)
	testing.expect_value(t, verify_cert_chain(&c, certs[:]), Error.Certificate_Verify_Failed)

	cfg_pass := Client_Config{server_name = "localhost", verify_cert = verify_pass_cb}
	testing.expect_value(t, client_init(&c, cfg_pass), Error.None)
	testing.expect_value(t, verify_cert_chain(&c, certs[:]), Error.None)

	cfg_default := Client_Config{server_name = "localhost"}
	testing.expect_value(t, client_init(&c, cfg_default), Error.None)
	testing.expect_value(t, verify_cert_chain(&c, certs[:]), Error.Certificate_Verify_Failed)

	cfg_empty := Client_Config{}
	testing.expect_value(t, client_init(&c, cfg_empty), Error.Invalid_Argument)
}
