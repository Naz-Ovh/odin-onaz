package tls12

import "base:runtime"
import "core:crypto"
import "core:crypto/cert_store"
import "core:crypto/ecdsa"
import "core:crypto/hash"
import "core:fmt"
import "core:net"
import "core:testing"
import "core:thread"
import "core:time"

// Server-side resumption helpers for the Srv harness (handshake_test.odin):
// ticket mode issues a NewSessionTicket (plaintext, before the server
// CCS, included in the Finished transcript) on every full handshake
// and on resumption; session-ID mode issues a random 32-byte ID.

srv_bytes_equal :: proc(a, b: []byte) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

srv_next_ticket :: proc(srv: ^Srv, buf: []byte) -> []byte {
	srv.ticket_seq += 1
	prefix := transmute([]byte)string("srv-ticket-")
	copy(buf, prefix)
	n := len(prefix)
	digits: [8]byte
	nd := 0
	v := srv.ticket_seq
	if v == 0 {
		digits[0] = '0'
		nd = 1
	}
	for v > 0 {
		digits[nd] = byte('0' + v % 10)
		nd += 1
		v /= 10
	}
	for i in 0 ..< nd {
		buf[n + i] = digits[nd - 1 - i]
	}
	return buf[:n + nd]
}

srv_store_ticket :: proc(srv: ^Srv, ticket: []byte) {
	if len(srv.saved_ticket) > 0 {
		delete(srv.saved_ticket, srv.allocator)
		srv.saved_ticket = nil
	}
	clone, cerr := make([]byte, len(ticket), srv.allocator)
	if cerr != nil {
		return
	}
	copy(clone, ticket)
	srv.saved_ticket = clone
}

srv_build_nst :: proc(ticket: []byte, allocator: runtime.Allocator) -> ([dynamic]byte, bool) {
	msg, merr := make([dynamic]byte, 0, len(ticket) + 12, allocator)
	if merr != nil {
		return {}, false
	}
	append(&msg, byte(HS_NEW_SESSION_TICKET))
	put_u24d(&msg, 6 + len(ticket))
	append(&msg, 0, 0, 0x1c, 0x20) // lifetime_hint 7200
	put_u16be2(&msg, u16(len(ticket)))
	append(&msg, ..ticket)
	return msg, true
}

srv_parse_client_hello_session :: proc(ch: []byte) -> (sid: []byte, ticket: []byte) {
	if len(ch) < 4 + 2 + 32 + 1 {
		return nil, nil
	}
	p := 4 + 2 + 32
	sid_len := int(ch[p])
	p += 1
	if p + sid_len > len(ch) {
		return nil, nil
	}
	sid = ch[p:p + sid_len]
	p += sid_len
	if p + 2 > len(ch) {
		return sid, nil
	}
	cs_len := (int(ch[p]) << 8) | int(ch[p + 1])
	p += 2 + cs_len
	if p >= len(ch) {
		return sid, nil
	}
	comp_len := int(ch[p])
	p += 1 + comp_len
	if p + 2 > len(ch) {
		return sid, nil
	}
	ext_len := (int(ch[p]) << 8) | int(ch[p + 1])
	p += 2
	ext_end := min(len(ch), p + ext_len)
	for p + 4 <= ext_end {
		etype := (int(ch[p]) << 8) | int(ch[p + 1])
		elen := (int(ch[p + 2]) << 8) | int(ch[p + 3])
		p += 4
		if p + elen > ext_end {
			return sid, ticket
		}
		if etype == EXT_SESSION_TICKET && elen > 0 {
			ticket = ch[p:p + elen]
		}
		p += elen
	}
	return sid, ticket
}

srv_will_resume :: proc(srv: ^Srv, sid: []byte, ticket: []byte) -> bool {
	if srv.resume_mode == .Off || !srv.have_saved || srv.decline_resume {
		return false
	}
	switch srv.resume_mode {
	case .Off:
		return false
	case .Ticket:
		return len(ticket) > 0 && srv_bytes_equal(ticket, srv.saved_ticket)
	case .Session_Id:
		return len(sid) == 32 && srv_bytes_equal(sid, srv.saved_sid[:])
	}
	return false
}

// srv_finish_exchange_nst is srv_finish_exchange with the
// NewSessionTicket added to the transcript between the client and
// server Finished computations (wire order is NST, CCS, Finished;
// the client Finished verification excludes the ticket).
srv_finish_exchange_nst :: proc(
	sc: ^Srv_Conn,
	transcript: ^hash.Context,
	master: []byte,
	algo: hash.Algorithm,
	nst_msg: []byte,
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
	hash.update(transcript, nst_msg)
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

// srv_do_resume runs the abbreviated server flight: ServerHello,
// optional plaintext NewSessionTicket, CCS, encrypted Finished, then
// reads and verifies the client CCS + Finished.
srv_do_resume :: proc(
	fd: net.TCP_Socket,
	srv: ^Srv,
	sc: ^Srv_Conn,
	transcript: ^hash.Context,
	sh_msg: []byte,
	client_random: []byte,
	server_random: []byte,
) -> bool {
	srv.resumed_count += 1
	allocator := srv.allocator
	if !srv_send_plain(fd, CONTENT_HANDSHAKE, sh_msg) {
		return false
	}
	algo := sc.info.hash_algo
	master_local: [48]byte
	copy(master_local[:], srv.saved_master[:])
	if srv.resume_corrupt_master {
		master_local[0] ~= 0xff
	}
	defer crypto.zero_explicit(&master_local, size_of(master_local))
	if srv.resume_mode == .Ticket {
		ticket_buf: [32]byte
		ticket_bytes := srv_next_ticket(srv, ticket_buf[:])
		nst_msg, nst_ok := srv_build_nst(ticket_bytes, allocator)
		if !nst_ok {
			return false
		}
		defer delete(nst_msg)
		if !srv_send_plain(fd, CONTENT_HANDSHAKE, nst_msg[:]) {
			return false
		}
		hash.update(transcript, nst_msg[:])
		srv_store_ticket(srv, ticket_bytes)
	}
	kb_buf: [160]byte
	kb := derive_key_block(algo, sc.info, master_local[:], client_random, server_random, kb_buf[:])
	copy(sc.st.client_key[:], kb.client_key)
	copy(sc.st.server_key[:], kb.server_key)
	copy(sc.st.client_iv[:], kb.client_iv)
	copy(sc.st.server_iv[:], kb.server_iv)
	crypto.zero_explicit(&kb_buf, size_of(kb_buf))

	// Server Finished (transcript includes any NewSessionTicket).
	hash_len := hash.DIGEST_SIZES[algo]
	server_verify: [hash.MAX_DIGEST_SIZE]byte
	transcript_hash_now(transcript, server_verify[:hash_len])
	expected: [hash.MAX_DIGEST_SIZE]byte
	finished_verify_data(algo, master_local[:], "server finished", server_verify[:hash_len], expected[:FINISHED_VERIFY_SIZE])
	sfin: [4 + hash.MAX_DIGEST_SIZE]byte
	sfin[0] = HS_FINISHED
	put_u24d2(sfin[1:4], FINISHED_VERIFY_SIZE)
	copy(sfin[4:], expected[:FINISHED_VERIFY_SIZE])
	ccs := [1]byte{1}
	if !srv_send_plain(fd, CONTENT_CHANGE_CIPHER_SPEC, ccs[:]) {
		return false
	}
	if !srv_send_enc(sc, CONTENT_HANDSHAKE, sfin[:4 + FINISHED_VERIFY_SIZE]) {
		return false
	}
	// The client Finished transcript includes the server Finished.
	hash.update(transcript, sfin[:4 + FINISHED_VERIFY_SIZE])

	// Client CCS, then encrypted client Finished.
	wire: [MAX_CIPHERTEXT]byte
	for {
		ctyp, _, cpayload, cerr := read_record_raw(fd, wire[:])
		if cerr != nil {
			return false
		}
		_ = cpayload
		if ctyp == CONTENT_CHANGE_CIPHER_SPEC {
			break
		}
		return false
	}
	fin_plain: [256]byte
	ftyp, fn, fok := srv_recv_enc(sc, fin_plain[:])
	if !fok || ftyp != CONTENT_HANDSHAKE || fn != 4 + FINISHED_VERIFY_SIZE || fin_plain[0] != HS_FINISHED {
		return false
	}
	client_verify: [hash.MAX_DIGEST_SIZE]byte
	transcript_hash_now(transcript, client_verify[:hash_len])
	finished_verify_data(algo, master_local[:], "client finished", client_verify[:hash_len], expected[:FINISHED_VERIFY_SIZE])
	if crypto.compare_constant_time(expected[:FINISHED_VERIFY_SIZE], fin_plain[4:4 + FINISHED_VERIFY_SIZE]) != 1 {
		return false
	}
	hash.update(transcript, fin_plain[:fn])
	return true
}

start_srv_session :: proc(
	t: ^testing.T,
	mode: Resume_Mode,
	use_ems: bool,
	use_alpn: bool,
	expect_conns: int,
) -> (srv: ^Srv, store: ^cert_store.Store, port: int, th: ^thread.Thread) {
	allocator := context.allocator
	srv_ptr, nerr := new(Srv, allocator)
	testing.expect(t, nerr == nil, "srv alloc")
	srv = srv_ptr
	srv.allocator = allocator
	srv.suite = .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256
	srv.group = GROUP_X25519
	srv.use_ems = use_ems
	srv.use_alpn = use_alpn
	srv.resume_mode = mode
	srv.expect_conns = expect_conns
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

stop_srv_counts :: proc(t: ^testing.T, srv: ^Srv, store: ^cert_store.Store, th: ^thread.Thread, expect_failure := false) -> (full: int, resumed: int) {
	thread.join(th)
	thread.destroy(th)
	net.close(srv.listen)
	full = srv.full_count
	resumed = srv.resumed_count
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
	return full, resumed
}

dial_client_cache :: proc(t: ^testing.T, port: int, store: ^cert_store.Store, host: string, cache: ^Session_Cache, port_key: int) -> (Socket, Error) {
	sock: Socket
	tcp, derr := net.dial_tcp_from_hostname_with_port_override("127.0.0.1", port)
	if !testing.expect(t, derr == nil, "dial failed") {
		return sock, Protocol_Error.Handshake_Failure
	}
	// Bound every test handshake so a protocol mix-up fails fast
	// instead of hanging the suite.
	_ = net.set_option(tcp, .Receive_Timeout, 10 * time.Second)
	_ = net.set_option(tcp, .Send_Timeout, 10 * time.Second)
	err := client_handshake_with_cache(&sock, tcp, host, port_key, store, cache, context.allocator)
	return sock, err
}

srv_ping_pong :: proc(t: ^testing.T, sock: ^Socket) {
	sent, serr := send(sock, transmute([]byte)string("ping"))
	testing.expect(t, serr == nil && sent == 4, "ping send failed")
	buf: [64]byte
	n, rerr := recv(sock, buf[:])
	testing.expect(t, rerr == nil, "pong recv failed")
	testing.expect_value(t, string(buf[:n]), "pong")
}

@(test)
test_session_cache_keying :: proc(t: ^testing.T) {
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	master: [48]byte
	for i in 0 ..< 48 {
		master[i] = byte(i + 1)
	}
	sid := []byte{9, 8, 7}
	ticket := transmute([]byte)string("ticket-bytes")
	serr := session_cache_store(&cache, "Example.COM", 443, .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, true, master[:], sid, ticket, 0, context.allocator)
	testing.expect(t, serr == nil, "store failed")
	cand: Session_Candidate
	testing.expect(t, session_cache_lookup(&cache, "example.com", 443, 100, &cand), "lookup miss same host")
	testing.expect(t, cand.used_ems, "ems flag not stored")
	testing.expect_value(t, cand.session_id_len, 3)
	testing.expect_value(t, string(cand.ticket[:cand.ticket_len]), "ticket-bytes")
	testing.expect(t, cand.master_secret == master, "master mismatch")
	testing.expect(t, session_cache_lookup(&cache, "EXAMPLE.COM", 443, 100, &cand), "lookup miss case variant")
	testing.expect(t, !session_cache_lookup(&cache, "other.com", 443, 100, &cand), "wrong host resumed")
	testing.expect(t, !session_cache_lookup(&cache, "example.com", 8443, 100, &cand), "wrong port resumed")
	testing.expect_value(t, session_cache_count(&cache), 1)
}

@(test)
test_session_cache_expiry_and_replace :: proc(t: ^testing.T) {
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	master: [48]byte
	for i in 0 ..< 48 {
		master[i] = 0x5a
	}
	serr := session_cache_store(&cache, "exp.test", 443, .ECDHE_RSA_WITH_AES_128_GCM_SHA256, false, master[:], []byte{1}, nil, 1000, context.allocator)
	testing.expect(t, serr == nil, "store failed")
	cand: Session_Candidate
	testing.expect(t, session_cache_lookup(&cache, "exp.test", 443, 999, &cand), "lookup miss before expiry")
	testing.expect(t, !session_cache_lookup(&cache, "exp.test", 443, 1000, &cand), "expired entry resumed")
	testing.expect_value(t, session_cache_count(&cache), 0)

	master2: [48]byte
	for i in 0 ..< 48 {
		master2[i] = 0xa5
	}
	testing.expect(t, session_cache_store(&cache, "rep.test", 443, .ECDHE_RSA_WITH_AES_128_GCM_SHA256, false, master[:], []byte{1}, transmute([]byte)string("old"), 0, context.allocator) == nil, "store1 failed")
	testing.expect(t, session_cache_store(&cache, "rep.test", 443, .ECDHE_RSA_WITH_AES_256_GCM_SHA384, true, master2[:], []byte{2, 3}, transmute([]byte)string("new"), 0, context.allocator) == nil, "store2 failed")
	testing.expect_value(t, session_cache_count(&cache), 1)
	testing.expect(t, session_cache_lookup(&cache, "rep.test", 443, 10, &cand), "replaced lookup miss")
	testing.expect(t, cand.master_secret == master2, "replaced master mismatch")
	testing.expect_value(t, string(cand.ticket[:cand.ticket_len]), "new")
	testing.expect_value(t, cand.suite, Cipher_Suite.ECDHE_RSA_WITH_AES_256_GCM_SHA384)
}

@(test)
test_session_cache_eviction_zeroes :: proc(t: ^testing.T) {
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	for i in 0 ..< SESSION_CACHE_MAX_ENTRIES {
		master: [48]byte
		for j in 0 ..< 48 {
			master[j] = byte(i + 1)
		}
		host := fmt.tprintf("h%d.test", i)
		serr := session_cache_store(&cache, host, 443, .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, true, master[:], []byte{byte(i)}, nil, 0, context.allocator)
		testing.expect(t, serr == nil, "store failed")
	}
	testing.expect_value(t, session_cache_count(&cache), SESSION_CACHE_MAX_ENTRIES)
	new_master: [48]byte
	for j in 0 ..< 48 {
		new_master[j] = 0xee
	}
	testing.expect(t, session_cache_store(&cache, "overflow.test", 443, .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, true, new_master[:], []byte{0xff}, nil, 0, context.allocator) == nil, "overflow store failed")
	testing.expect_value(t, session_cache_count(&cache), SESSION_CACHE_MAX_ENTRIES)
	cand: Session_Candidate
	testing.expect(t, !session_cache_lookup(&cache, "h0.test", 443, 10, &cand), "oldest entry not evicted")
	testing.expect(t, session_cache_lookup(&cache, "h1.test", 443, 10, &cand), "second entry wrongly evicted")
	testing.expect(t, session_cache_lookup(&cache, "overflow.test", 443, 10, &cand), "new entry missing")
	for entry in cache.entries {
		testing.expect(t, entry.master_secret[0] != 1, "evicted master secret still present")
	}

	wipe_entry: Session_Entry
	for j in 0 ..< 48 {
		wipe_entry.master_secret[j] = 0x77
	}
	tb, terr := make([]byte, 4, context.allocator)
	testing.expect(t, terr == nil, "ticket make failed")
	copy(tb, transmute([]byte)string("wipe"))
	wipe_entry.ticket = tb
	sidb, serr2 := make([]byte, 2, context.allocator)
	testing.expect(t, serr2 == nil, "sid make failed")
	sidb[0] = 1
	sidb[1] = 2
	wipe_entry.session_id = sidb
	host_clone, herr2 := session_clone_lower_host("wipe.test", context.allocator)
	testing.expect(t, herr2 == nil, "host clone failed")
	wipe_entry.host = host_clone
	session_entry_wipe(&wipe_entry, context.allocator)
	for j in 0 ..< 48 {
		testing.expect(t, wipe_entry.master_secret[j] == 0, "wipe left master bytes")
	}
	testing.expect(t, wipe_entry.ticket == nil && wipe_entry.host == "", "wipe left fields")
}

@(test)
test_loopback_ticket_resume :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv_session(t, .Ticket, true, true, 2)
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	sock1, err1 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err1 == nil, "first handshake failed")
	if err1 == nil {
		testing.expect_value(t, sock1.negotiated_alpn, "http/1.1")
		srv_ping_pong(t, &sock1)
	}
	close(&sock1)
	cand: Session_Candidate
	testing.expect(t, session_cache_lookup(&cache, "localhost", port, time.time_to_unix(time.now()), &cand), "ticket not stored")
	testing.expect(t, cand.ticket_len > 0, "stored ticket empty")
	testing.expect(t, cand.used_ems, "stored ems flag wrong")

	sock2, err2 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err2 == nil, "resumed handshake failed")
	if err2 == nil {
		testing.expect_value(t, sock2.cipher_suite, Cipher_Suite.ECDHE_ECDSA_WITH_AES_128_GCM_SHA256)
		testing.expect_value(t, sock2.negotiated_alpn, "http/1.1")
		srv_ping_pong(t, &sock2)
	}
	close(&sock2)
	full, resumed := stop_srv_counts(t, srv, store, th)
	testing.expect_value(t, full, 1)
	testing.expect_value(t, resumed, 1)
}

@(test)
test_loopback_session_id_resume :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv_session(t, .Session_Id, false, false, 2)
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	sock1, err1 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err1 == nil, "first handshake failed")
	if err1 == nil {
		srv_ping_pong(t, &sock1)
	}
	close(&sock1)
	cand: Session_Candidate
	testing.expect(t, session_cache_lookup(&cache, "localhost", port, time.time_to_unix(time.now()), &cand), "session id not stored")
	testing.expect_value(t, cand.session_id_len, 32)
	testing.expect_value(t, cand.ticket_len, 0)

	sock2, err2 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err2 == nil, "resumed handshake failed")
	if err2 == nil {
		srv_ping_pong(t, &sock2)
	}
	close(&sock2)
	full, resumed := stop_srv_counts(t, srv, store, th)
	testing.expect_value(t, full, 1)
	testing.expect_value(t, resumed, 1)
}

@(test)
test_loopback_server_declines_resume :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv_session(t, .Ticket, true, false, 2)
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	sock1, err1 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err1 == nil, "first handshake failed")
	close(&sock1)
	cand: Session_Candidate
	old_ticket: [64]byte
	old_len := 0
	if session_cache_lookup(&cache, "localhost", port, time.time_to_unix(time.now()), &cand) {
		old_len = cand.ticket_len
		copy(old_ticket[:], cand.ticket[:cand.ticket_len])
	}
	testing.expect(t, old_len > 0, "ticket not stored before decline")

	srv.decline_resume = true
	sock2, err2 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err2 == nil, "declined-then-full handshake failed")
	if err2 == nil {
		srv_ping_pong(t, &sock2)
	}
	close(&sock2)
	cand2: Session_Candidate
	testing.expect(t, session_cache_lookup(&cache, "localhost", port, time.time_to_unix(time.now()), &cand2), "new ticket not stored after decline")
	testing.expect(t, !srv_bytes_equal(cand2.ticket[:cand2.ticket_len], old_ticket[:old_len]), "ticket not rotated after decline")
	full, resumed := stop_srv_counts(t, srv, store, th)
	testing.expect_value(t, full, 2)
	testing.expect_value(t, resumed, 0)
}

@(test)
test_loopback_wrong_port_never_resumes :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv_session(t, .Ticket, true, false, 2)
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	sock1, err1 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err1 == nil, "first handshake failed")
	close(&sock1)

	sock2, err2 := dial_client_cache(t, port, store, "localhost", &cache, port + 9999)
	testing.expect(t, err2 == nil, "wrong-port full handshake failed")
	if err2 == nil {
		srv_ping_pong(t, &sock2)
	}
	close(&sock2)
	full, resumed := stop_srv_counts(t, srv, store, th)
	testing.expect_value(t, full, 2)
	testing.expect_value(t, resumed, 0)
}

@(test)
test_loopback_ems_mismatch_refuses_resume :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv_session(t, .Ticket, true, false, 2)
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	sock1, err1 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err1 == nil, "first handshake failed")
	close(&sock1)

	srv.resume_ems_omit = true
	sock2, err2 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err2 == Error(Protocol_Error.Illegal_Parameter), "EMS mismatch not refused with Illegal_Parameter")
	close(&sock2)
	cand: Session_Candidate
	testing.expect(t, !session_cache_lookup(&cache, "localhost", port, time.time_to_unix(time.now()), &cand), "EMS-mismatched entry kept")
	full, resumed := stop_srv_counts(t, srv, store, th, true)
	testing.expect_value(t, full, 1)
	testing.expect_value(t, resumed, 1)
}

@(test)
test_loopback_resume_bad_finished_fails :: proc(t: ^testing.T) {
	srv, store, port, th := start_srv_session(t, .Ticket, true, false, 2)
	cache: Session_Cache
	defer session_cache_destroy(&cache)
	sock1, err1 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err1 == nil, "first handshake failed")
	close(&sock1)

	srv.resume_corrupt_master = true
	sock2, err2 := dial_client_cache(t, port, store, "localhost", &cache, port)
	testing.expect(t, err2 != nil, "bad resumed Finished accepted")
	close(&sock2)
	cand: Session_Candidate
	testing.expect(t, !session_cache_lookup(&cache, "localhost", port, time.time_to_unix(time.now()), &cand), "bad-Finished entry kept")
	full, resumed := stop_srv_counts(t, srv, store, th, true)
	testing.expect_value(t, full, 1)
	testing.expect_value(t, resumed, 1)
}
