package tls12

import "base:runtime"
import "core:crypto"
import "core:crypto/aead"
import "core:crypto/cert_store"
import "core:crypto/ecdh"
import "core:crypto/ecdsa"
import "core:crypto/hash"
import "core:crypto/x509"
import "core:net"
import "core:testing"
import "core:thread"
import "core:time"

Resume_Mode :: enum {
	Off,
	Ticket,
	Session_Id,
}

Srv :: struct {
	listen:    net.TCP_Socket,
	allocator: runtime.Allocator,
	suite:     Cipher_Suite,
	group:     u16,
	use_ems:   bool,
	use_alpn:  bool,
	corrupt:   bool,
	resume_mode: Resume_Mode,
	decline_resume: bool,
	resume_ems_omit: bool,
	resume_corrupt_master: bool,
	expect_conns: int,
	saved_master: [48]byte,
	saved_sid: [32]byte,
	saved_ticket: []byte,
	have_saved: bool,
	ticket_seq: int,
	full_count: int,
	resumed_count: int,
	priv:      ecdsa.Private_Key,
	cert_der:  []byte,
	failed:    bool,
	got_app:   [dynamic]byte,
}

Srv_Conn :: struct {
	st:      State,
	info:    Suite_Info,
	tx_seq:  u64,
	rx_seq:  u64,
	fd:      net.TCP_Socket,
}

srv_peer_key :: proc(sc: ^Srv_Conn, sending: bool) -> []byte {
	if sending {
		return sc.st.server_key[:sc.info.key_size]
	}
	return sc.st.client_key[:sc.info.key_size]
}

srv_encrypt :: proc(sc: ^Srv_Conn, typ: byte, plain: []byte, out: []byte) -> int {
	explicit_size := sc.info.explicit_size
	wire_len := 5 + explicit_size + len(plain) + TAG_SIZE
	out[0] = typ
	put_u16be(out[1:3], VERSION_1_2)
	put_u16be(out[3:5], u16(explicit_size + len(plain) + TAG_SIZE))
	explicit: []byte
	if explicit_size == 8 {
		put_u64be(out[5:13], sc.tx_seq)
		explicit = out[5:13]
	}
	nonce: [12]byte
	record_nonce(&sc.st, false, explicit, sc.tx_seq, nonce[:])
	aad: [13]byte
	build_aad(aad[:], sc.tx_seq, typ, VERSION_1_2, len(plain))
	ct_off := 5 + explicit_size
	aead.seal_oneshot(sc.info.aead_algo, out[ct_off:ct_off + len(plain)], out[ct_off + len(plain):wire_len], srv_peer_key(sc, true), nonce[:], aad[:], plain)
	sc.tx_seq += 1
	return wire_len
}

srv_decrypt :: proc(sc: ^Srv_Conn, typ: byte, version: u16, payload: []byte, out: []byte) -> (int, bool) {
	explicit_size := sc.info.explicit_size
	if len(payload) < explicit_size + TAG_SIZE {
		return 0, false
	}
	plain_len := len(payload) - explicit_size - TAG_SIZE
	explicit: []byte
	if explicit_size == 8 {
		explicit = payload[:8]
	}
	nonce: [12]byte
	record_nonce(&sc.st, true, explicit, sc.rx_seq, nonce[:])
	aad: [13]byte
	build_aad(aad[:], sc.rx_seq, typ, version, plain_len)
	ct := payload[explicit_size:explicit_size + plain_len]
	tag := payload[len(payload) - TAG_SIZE:]
	ok := aead.open_oneshot(sc.info.aead_algo, out[:plain_len], srv_peer_key(sc, false), nonce[:], aad[:], ct, tag)
	if !ok {
		return 0, false
	}
	sc.rx_seq += 1
	return plain_len, true
}

srv_send_plain :: proc(fd: net.TCP_Socket, typ: byte, payload: []byte) -> bool {
	return send_plain_record(fd, typ, VERSION_1_2, payload) == nil
}

srv_send_enc :: proc(sc: ^Srv_Conn, typ: byte, plain: []byte) -> bool {
	wire: [MAX_CIPHERTEXT + 5]byte
	n := srv_encrypt(sc, typ, plain, wire[:])
	return write_all_tcp(sc.fd, wire[:n]) == nil
}

// read one encrypted record; returns its content type and plaintext len.
srv_recv_enc :: proc(sc: ^Srv_Conn, out: []byte) -> (byte, int, bool) {
	wire: [MAX_CIPHERTEXT]byte
	typ, version, payload, err := read_record_raw(sc.fd, wire[:])
	if err != nil {
		return 0, 0, false
	}
	n, ok := srv_decrypt(sc, typ, version, payload, out)
	return typ, n, ok
}

shift_time :: proc(t: time.Time, d: time.Duration) -> time.Time {
	return transmute(time.Time)(transmute(i64)t + i64(d))
}

make_test_cert :: proc(srv: ^Srv) -> bool {
	allocator := srv.allocator
	if !ecdsa.private_key_generate(&srv.priv, .SECP256R1) {
		return false
	}
	pub: [65]byte
	ecdsa.private_key_public_bytes(&srv.priv, pub[:])
	bc, e1 := x509.marshal_ext_basic_constraints(true, -1, true, allocator)
	if e1 != nil {
		return false
	}
	defer delete(bc, allocator)
	ku, e2 := x509.marshal_ext_key_usage({.Digital_Signature, .Key_Cert_Sign}, true, allocator)
	if e2 != nil {
		return false
	}
	defer delete(ku, allocator)
	eku, e3 := x509.marshal_ext_ext_key_usage({.Server_Auth}, false, allocator)
	if e3 != nil {
		return false
	}
	defer delete(eku, allocator)
	san, e4 := x509.marshal_ext_san([]string{"localhost"}, nil, false, allocator)
	if e4 != nil {
		return false
	}
	defer delete(san, allocator)
	now := time.now()
	dn := []x509.DN_Attribute{{type = .Common_Name, value = "localhost"}}
	exts := [][]byte{bc, ku, eku, san}
	tbs, e5 := x509.marshal_tbs_certificate(x509.TBS_Certificate{
		serial = []byte{1},
		signature_algorithm = .ECDSA_SHA256,
		issuer = dn,
		not_before = shift_time(now, -48 * time.Hour),
		not_after = shift_time(now, 365 * 24 * time.Hour),
		subject = dn,
		public_key = x509.Public_Key{algorithm = .ECDSA_P256, ec_point = pub[:]},
		extensions = exts,
	}, allocator)
	if e5 != nil {
		return false
	}
	defer delete(tbs, allocator)
	sig, sok := ecdsa.sign_asn1(&srv.priv, .SHA256, tbs, allocator)
	if !sok {
		return false
	}
	defer delete(sig, allocator)
	cert, e6 := x509.marshal_certificate(tbs, .ECDSA_SHA256, sig, allocator)
	if e6 != nil {
		return false
	}
	srv.cert_der = cert
	return true
}

srv_build_server_hello :: proc(
	srv: ^Srv,
	allocator: runtime.Allocator,
	session_id: []byte,
	use_ems: bool,
) -> (msg: [dynamic]byte, server_random: [32]byte, ok: bool) {
	crypto.rand_bytes(server_random[:])
	sh_body, merr := make([dynamic]byte, 0, 128, allocator)
	if merr != nil {
		return {}, server_random, false
	}
	defer delete(sh_body)
	put_u16d(&sh_body, VERSION_1_2)
	append(&sh_body, ..server_random[:])
	append(&sh_body, byte(len(session_id)))
	append(&sh_body, ..session_id)
	put_u16d(&sh_body, u16(srv.suite))
	append(&sh_body, 0)
	ext, eerr := make([dynamic]byte, 0, 64, allocator)
	if eerr != nil {
		return {}, server_random, false
	}
	defer delete(ext)
	if use_ems {
		append(&ext, 0, 23, 0, 0)
	}
	if srv.use_alpn {
		append(&ext, 0, 16, 0, 11, 0, 9, 8)
		append(&ext, ..transmute([]byte)string("http/1.1"))
	}
	put_u16d(&sh_body, u16(len(ext)))
	append(&sh_body, ..ext[:])
	made, merr2 := make([dynamic]byte, 0, len(sh_body) + 4, allocator)
	if merr2 != nil {
		return {}, server_random, false
	}
	msg = made
	append(&msg, byte(HS_SERVER_HELLO))
	put_u24d(&msg, len(sh_body))
	append(&msg, ..sh_body[:])
	return msg, server_random, true
}

srv_build_certificate :: proc(srv: ^Srv, allocator: runtime.Allocator) -> ([dynamic]byte, bool) {
	msg, merr := make([dynamic]byte, 0, len(srv.cert_der) + 10, allocator)
	if merr != nil {
		return {}, false
	}
	append(&msg, byte(HS_CERTIFICATE))
	put_u24d(&msg, len(srv.cert_der) + 6)
	put_u24d(&msg, len(srv.cert_der) + 3)
	put_u24d(&msg, len(srv.cert_der))
	append(&msg, ..srv.cert_der)
	return msg, true
}

srv_read_client_hello :: proc(
	fd: net.TCP_Socket,
	allocator: runtime.Allocator,
) -> (ch_msg: [dynamic]byte, client_random: [32]byte, ok: bool) {
	wire: [MAX_CIPHERTEXT]byte
	typ, _, payload, rerr := read_record_raw(fd, wire[:])
	if rerr != nil || typ != CONTENT_HANDSHAKE || len(payload) < 38 {
		return {}, client_random, false
	}
	made, merr := make([dynamic]byte, 0, len(payload), allocator)
	if merr != nil {
		return {}, client_random, false
	}
	ch_msg = made
	append(&ch_msg, ..payload)
	copy(client_random[:], payload[6:38])
	return ch_msg, client_random, true
}

srv_handshake :: proc(fd: net.TCP_Socket, srv: ^Srv) -> (Srv_Conn, bool) {
	sc: Srv_Conn
	sc.fd = fd
	info, ok := suite_info(srv.suite)
	if !ok {
		return sc, false
	}
	sc.info = info
	sc.st.info = info
	allocator := srv.allocator
	ch_msg, hello_random, ch_ok := srv_read_client_hello(fd, allocator)
	if !ch_ok {
		return sc, false
	}
	defer delete(ch_msg)
	client_random := hello_random[:]
	ch_sid, ch_ticket := srv_parse_client_hello_session(ch_msg[:])
	will_resume := srv_will_resume(srv, ch_sid, ch_ticket)
	new_sid: [32]byte
	if !will_resume && srv.resume_mode == .Session_Id {
		crypto.rand_bytes(new_sid[:])
	}
	sh_sid: []byte
	sh_use_ems := srv.use_ems
	if will_resume {
		sh_use_ems = srv.use_ems && !srv.resume_ems_omit
		if srv.resume_mode == .Session_Id {
			sh_sid = srv.saved_sid[:]
		}
	} else if srv.resume_mode == .Session_Id {
		sh_sid = new_sid[:]
	}
	sh_msg, server_random, sh_ok := srv_build_server_hello(srv, allocator, sh_sid, sh_use_ems)
	if !sh_ok {
		return sc, false
	}
	defer delete(sh_msg)
	algo := info.hash_algo
	transcript: hash.Context
	hash.init(&transcript, algo)
	hash.update(&transcript, ch_msg[:])
	hash.update(&transcript, sh_msg[:])
	if will_resume {
		if srv_do_resume(fd, srv, &sc, &transcript, sh_msg[:], client_random, server_random[:]) {
			return sc, true
		}
		return sc, false
	}
	ems_hash: [hash.MAX_DIGEST_SIZE]byte
	ems_slice: []byte
	if !srv_send_plain(fd, CONTENT_HANDSHAKE, sh_msg[:]) {
		return sc, false
	}
	cert_msg, cert_ok := srv_build_certificate(srv, allocator)
	if !cert_ok {
		return sc, false
	}
	defer delete(cert_msg)
	if !srv_send_plain(fd, CONTENT_HANDSHAKE, cert_msg[:]) {
		return sc, false
	}
	hash.update(&transcript, cert_msg[:])

	ske_msg, srv_priv_ptr, srv_curve, pub_len, ske_ok := srv_build_ske(srv, client_random, server_random[:], allocator)
	if !ske_ok {
		return sc, false
	}
	defer delete(ske_msg)
	defer ecdh.private_key_clear(srv_priv_ptr)
	defer free(srv_priv_ptr, allocator)
	if !srv_send_plain(fd, CONTENT_HANDSHAKE, ske_msg[:]) {
		return sc, false
	}
	hash.update(&transcript, ske_msg[:])

	shd := [4]byte{byte(HS_SERVER_HELLO_DONE), 0, 0, 0}
	if !srv_send_plain(fd, CONTENT_HANDSHAKE, shd[:]) {
		return sc, false
	}
	hash.update(&transcript, shd[:])

	wire: [MAX_CIPHERTEXT]byte
	client_pub, client_pub_len, flight_ok := srv_read_client_flight(fd, &transcript, wire[:], pub_len, allocator)
	if !flight_ok {
		return sc, false
	}

	// Shared secret and keys.
	client_pub_key: ecdh.Public_Key
	if !ecdh.public_key_set_bytes(&client_pub_key, srv_curve, client_pub[:client_pub_len]) {
		return sc, false
	}
	shared: [32]byte
	if !ecdh.ecdh(srv_priv_ptr, &client_pub_key, shared[:]) {
		return sc, false
	}
	cr_arr: [32]byte
	copy(cr_arr[:], client_random)
	master: [48]byte
	if srv.use_ems {
		transcript_hash_now(&transcript, ems_hash[:hash.DIGEST_SIZES[algo]])
		ems_slice = ems_hash[:hash.DIGEST_SIZES[algo]]
	}
	derive_master_secret(algo, shared[:], cr_arr[:], server_random[:], ems_slice, master[:])
	kb_buf: [160]byte
	kb := derive_key_block(algo, info, master[:], cr_arr[:], server_random[:], kb_buf[:])
	copy(sc.st.client_key[:], kb.client_key)
	copy(sc.st.server_key[:], kb.server_key)
	copy(sc.st.client_iv[:], kb.client_iv)
	copy(sc.st.server_iv[:], kb.server_iv)
	crypto.zero_explicit(&kb_buf, size_of(kb_buf))
	crypto.zero_explicit(&shared, size_of(shared))

	srv.full_count += 1
	copy(srv.saved_master[:], master[:])
	if srv.resume_mode == .Session_Id {
		copy(srv.saved_sid[:], new_sid[:])
	}
	srv.have_saved = true
	nst_msg: [dynamic]byte
	if srv.resume_mode == .Ticket {
		ticket_buf: [32]byte
		ticket_bytes := srv_next_ticket(srv, ticket_buf[:])
		made_nst, nst_ok := srv_build_nst(ticket_bytes, allocator)
		if !nst_ok {
			return sc, false
		}
		nst_msg = made_nst
		if !srv_send_plain(fd, CONTENT_HANDSHAKE, nst_msg[:]) {
			delete(nst_msg)
			return sc, false
		}
		srv_store_ticket(srv, ticket_bytes)
	}

	// The NewSessionTicket enters the transcript only after the
	// client Finished is verified (it is included in the server
	// Finished transcript, not the client's).
	fin_ok := false
	if srv.resume_mode == .Ticket {
		fin_ok = srv_finish_exchange_nst(&sc, &transcript, master[:], algo, nst_msg[:])
	} else {
		fin_ok = srv_finish_exchange(&sc, &transcript, master[:], algo)
	}
	if len(nst_msg) > 0 {
		delete(nst_msg)
	}
	if !fin_ok {
		return sc, false
	}
	crypto.zero_explicit(&master, size_of(master))
	return sc, true
}

srv_build_ske :: proc(
	srv: ^Srv,
	client_random: []byte,
	server_random: []byte,
	allocator: runtime.Allocator,
) -> (msg: [dynamic]byte, priv_ptr: ^ecdh.Private_Key, curve: ecdh.Curve, pub_len: int, ok: bool) {
	ptr, perr := new(ecdh.Private_Key, allocator)
	priv_ptr = ptr
	if perr != nil {
		return {}, nil, .Invalid, 0, false
	}
	curve = srv.group == GROUP_X25519 ? .X25519 : .SECP256R1
	if !ecdh.private_key_generate(priv_ptr, curve) {
		free(priv_ptr, allocator)
		return {}, nil, .Invalid, 0, false
	}
	params: [160]byte
	plen := 0
	params[plen] = 3
	plen += 1
	put_u16be(params[plen:plen + 2], srv.group)
	plen += 2
	pub_len = srv.group == GROUP_X25519 ? 32 : 65
	params[plen] = byte(pub_len)
	plen += 1
	ecdh.private_key_public_bytes(priv_ptr, params[plen:plen + pub_len])
	plen += pub_len

	signed: [256]byte
	copy(signed[:32], client_random)
	copy(signed[32:64], server_random)
	copy(signed[64:], params[:plen])
	sig, sok := ecdsa.sign_asn1(&srv.priv, .SHA256, signed[:64 + plen], allocator)
	if !sok {
		ecdh.private_key_clear(priv_ptr)
		free(priv_ptr, allocator)
		return {}, nil, .Invalid, 0, false
	}
	if srv.corrupt && len(sig) > 0 {
		sig[len(sig) - 1] ~= 1
	}
	made, merr := make([dynamic]byte, 0, plen + len(sig) + 12, allocator)
	if merr != nil {
		delete(sig, allocator)
		ecdh.private_key_clear(priv_ptr)
		free(priv_ptr, allocator)
		return {}, nil, .Invalid, 0, false
	}
	msg = made
	append(&msg, byte(HS_SERVER_KEY_EXCHANGE))
	put_u24d(&msg, plen + 4 + len(sig))
	append(&msg, ..params[:plen])
	put_u16be2(&msg, 0x0403)
	put_u16be2(&msg, u16(len(sig)))
	append(&msg, ..sig)
	delete(sig, allocator)
	return msg, priv_ptr, curve, pub_len, true
}

srv_read_client_flight :: proc(
	fd: net.TCP_Socket,
	transcript: ^hash.Context,
	wire: []byte,
	want_pub_len: int,
	allocator: runtime.Allocator,
) -> (client_pub: [65]byte, client_pub_len: int, ok: bool) {
	flight, merr := make([dynamic]byte, 0, 1024, allocator)
	if merr != nil {
		return client_pub, 0, false
	}
	defer delete(flight)
	fpos := 0
	for {
		ctyp, _, cpayload, cerr := read_record_raw(fd, wire)
		if cerr != nil {
			return client_pub, 0, false
		}
		if ctyp == CONTENT_CHANGE_CIPHER_SPEC {
			break
		}
		if ctyp != CONTENT_HANDSHAKE {
			return client_pub, 0, false
		}
		append(&flight, ..cpayload)
		for {
			avail := len(flight) - fpos
			if avail < 4 {
				break
			}
			mlen := (int(flight[fpos + 1]) << 16) | (int(flight[fpos + 2]) << 8) | int(flight[fpos + 3])
			if avail < 4 + mlen {
				break
			}
			msg := flight[fpos:fpos + 4 + mlen]
			if msg[0] == HS_CLIENT_KEY_EXCHANGE {
				if mlen < 1 {
					return client_pub, 0, false
				}
				client_pub_len = int(msg[4])
				if client_pub_len != want_pub_len || mlen != 1 + client_pub_len {
					return client_pub, 0, false
				}
				copy(client_pub[:], msg[5:5 + client_pub_len])
			}
			hash.update(transcript, msg)
			fpos += 4 + mlen
			if fpos == len(flight) {
				fpos = 0
				clear(&flight)
			}
		}
	}
	if client_pub_len == 0 {
		return client_pub, 0, false
	}
	return client_pub, client_pub_len, true
}

srv_finish_exchange :: proc(
	sc: ^Srv_Conn,
	transcript: ^hash.Context,
	master: []byte,
	algo: hash.Algorithm,
) -> bool {
	hash_len := hash.DIGEST_SIZES[algo]
	fin_plain: [256]byte
	ftyp, fn, fok := srv_recv_enc(sc, fin_plain[:])
	if !fok || ftyp != CONTENT_HANDSHAKE || fn != 4 + FINISHED_VERIFY_SIZE || fin_plain[0] != HS_FINISHED {
		return false
	}
	client_verify: [hash.MAX_DIGEST_SIZE]byte
	transcript_hash_now(transcript, client_verify[:hash_len])
	expected: [hash.MAX_DIGEST_SIZE]byte
	finished_verify_data(algo, master, "client finished", client_verify[:hash_len], expected[:FINISHED_VERIFY_SIZE])
	if crypto.compare_constant_time(expected[:FINISHED_VERIFY_SIZE], fin_plain[4:4 + FINISHED_VERIFY_SIZE]) != 1 {
		return false
	}
	hash.update(transcript, fin_plain[:fn])

	ccs := [1]byte{1}
	if !srv_send_plain(sc.fd, CONTENT_CHANGE_CIPHER_SPEC, ccs[:]) {
		return false
	}
	server_verify: [hash.MAX_DIGEST_SIZE]byte
	transcript_hash_now(transcript, server_verify[:hash_len])
	finished_verify_data(algo, master, "server finished", server_verify[:hash_len], expected[:FINISHED_VERIFY_SIZE])
	sfin: [4 + hash.MAX_DIGEST_SIZE]byte
	sfin[0] = HS_FINISHED
	put_u24d2(sfin[1:4], FINISHED_VERIFY_SIZE)
	copy(sfin[4:], expected[:FINISHED_VERIFY_SIZE])
	return srv_send_enc(sc, CONTENT_HANDSHAKE, sfin[:4 + FINISHED_VERIFY_SIZE])
}

put_u16be2 :: proc(d: ^[dynamic]byte, v: u16) {
	append(d, byte(v >> 8), byte(v))
}

srv_contains :: proc(data: []byte, needle: string) -> bool {
	if len(needle) == 0 || len(data) < len(needle) {
		return false
	}
	for i in 0 ..= len(data) - len(needle) {
		match := true
		for j in 0 ..< len(needle) {
			if data[i + j] != needle[j] {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

srv_thread :: proc(data: rawptr) {
	srv := (^Srv)(data)
	want := srv.expect_conns
	if want < 1 {
		want = 1
	}
	handled := 0
	for handled < want {
		client, _, aerr := net.accept_tcp(srv.listen)
		if aerr != nil {
			srv.failed = true
			return
		}
		sc, ok := srv_handshake(client, srv)
		if !ok {
			srv.failed = true
			net.close(client)
			return
		}
		closed_ok := false
		buf: [MAX_PLAINTEXT]byte
		for _ in 0 ..< 8 {
			typ, n, rok := srv_recv_enc(&sc, buf[:])
			if !rok {
				srv.failed = true
				break
			}
			if typ == CONTENT_ALERT {
				if n == 2 && buf[1] == 0 {
					closed_ok = true
				} else {
					srv.failed = true
				}
				break
			}
			if typ != CONTENT_APPLICATION_DATA {
				srv.failed = true
				break
			}
			append(&srv.got_app, ..buf[:n])
			if srv_contains(buf[:n], "ping") {
				if !srv_send_enc(&sc, CONTENT_APPLICATION_DATA, transmute([]byte)string("pong")) {
					srv.failed = true
					break
				}
			}
		}
		net.close(client)
		if !closed_ok {
			srv.failed = true
			return
		}
		handled += 1
	}
}

start_srv :: proc(
	t: ^testing.T,
	suite: Cipher_Suite,
	group: u16,
	use_ems: bool,
	use_alpn: bool,
	corrupt: bool,
) -> (srv: ^Srv, store: ^cert_store.Store, port: int, th: ^thread.Thread) {
	allocator := context.allocator
	srv_ptr, nerr := new(Srv, allocator)
	testing.expect(t, nerr == nil, "srv alloc")
	srv = srv_ptr
	srv.allocator = allocator
	srv.suite = suite
	srv.group = group
	srv.use_ems = use_ems
	srv.use_alpn = use_alpn
	srv.corrupt = corrupt
	got, gerr := make([dynamic]byte, 0, allocator)
	testing.expect(t, gerr == nil, "got_app make")
	srv.got_app = got
	testing.expect(t, make_test_cert(srv), "cert build failed")
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "listen failed")
	srv.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound_endpoint failed")
	port = int(ep.port)
	store_ptr, serr := new(cert_store.Store, allocator)
	testing.expect(t, serr == nil, "store alloc")
	store = store_ptr
	cert_store.init(store, allocator)
	aerr := cert_store.append_der(store, srv.cert_der)
	testing.expect(t, aerr == nil, "store append failed")
	th = thread.create_and_start_with_data(rawptr(srv), srv_thread)
	return srv, store, port, th
}

stop_srv :: proc(t: ^testing.T, srv: ^Srv, store: ^cert_store.Store, th: ^thread.Thread, expect_failure := false) {
	thread.join(th)
	thread.destroy(th)
	net.close(srv.listen)
	if !expect_failure {
		testing.expect(t, !srv.failed, "test server failed")
	}
	cert_store.destroy(store)
	free(store, srv.allocator)
	delete(srv.cert_der, srv.allocator)
	ecdsa.private_key_clear(&srv.priv)
	delete(srv.got_app)
	if len(srv.saved_ticket) > 0 {
		delete(srv.saved_ticket, srv.allocator)
	}
	free(srv, srv.allocator)
}

dial_client :: proc(t: ^testing.T, port: int, store: ^cert_store.Store, host: string) -> (Socket, Error) {
	sock: Socket
	tcp, derr := net.dial_tcp_from_hostname_with_port_override("127.0.0.1", port)
	if !testing.expect(t, derr == nil, "dial failed") {
		return sock, Protocol_Error.Handshake_Failure
	}
	err := client_handshake(&sock, tcp, host, store, context.allocator)
	return sock, err
}

@(test)
test_loopback_aes128_ems_alpn :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv(t, .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, GROUP_X25519, true, true, false)
	sock, err := dial_client(t, port, store, "localhost")
	testing.expect(t, err == nil, "handshake failed")
	if err == nil {
		testing.expect_value(t, sock.cipher_suite, Cipher_Suite.ECDHE_ECDSA_WITH_AES_128_GCM_SHA256)
		testing.expect_value(t, sock.negotiated_alpn, "http/1.1")
		sent, serr := send(&sock, transmute([]byte)string("ping"))
		testing.expect(t, serr == nil && sent == 4, "send failed")
		buf: [64]byte
		n, rerr := recv(&sock, buf[:])
		testing.expect(t, rerr == nil, "recv failed")
		testing.expect_value(t, string(buf[:n]), "pong")
	}
	close(&sock)
	stop_srv(t, srv, store, th)
}

@(test)
test_loopback_chacha_p256_no_ems :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv(t, .ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256, GROUP_SECP256R1, false, false, false)
	sock, err := dial_client(t, port, store, "localhost")
	testing.expect(t, err == nil, "handshake failed")
	if err == nil {
		testing.expect_value(t, sock.negotiated_alpn, "")
		sent, serr := send(&sock, transmute([]byte)string("ping"))
		testing.expect(t, serr == nil && sent == 4, "send failed")
		buf: [64]byte
		n, rerr := recv(&sock, buf[:])
		testing.expect(t, rerr == nil, "recv failed")
		testing.expect_value(t, string(buf[:n]), "pong")
	}
	close(&sock)
	stop_srv(t, srv, store, th)
}

@(test)
test_loopback_aes256_sha384 :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv(t, .ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, GROUP_X25519, true, false, false)
	sock, err := dial_client(t, port, store, "localhost")
	testing.expect(t, err == nil, "handshake failed")
	if err == nil {
		sent, serr := send(&sock, transmute([]byte)string("ping"))
		testing.expect(t, serr == nil && sent == 4, "send failed")
		buf: [64]byte
		n, rerr := recv(&sock, buf[:])
		testing.expect(t, rerr == nil, "recv failed")
		testing.expect_value(t, string(buf[:n]), "pong")
	}
	close(&sock)
	stop_srv(t, srv, store, th)
}

@(test)
test_loopback_wrong_host_rejected :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv(t, .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, GROUP_X25519, true, false, false)
	sock, err := dial_client(t, port, store, "wrong.localhost")
	testing.expect(t, err != nil, "wrong host must be rejected")
	close(&sock)
	stop_srv(t, srv, store, th, true)
}

@(test)
test_loopback_bad_ske_signature_rejected :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv(t, .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, GROUP_X25519, true, false, true)
	sock, err := dial_client(t, port, store, "localhost")
	testing.expect(t, err != nil, "bad signature must be rejected")
	close(&sock)
	stop_srv(t, srv, store, th, true)
}