package http

import "base:runtime"
import "core:crypto"
import "core:crypto/ecdh"
import "core:crypto/hash"
import "core:net"
import "core:sync"
import "core:testing"
import "onaz:crypto/tls12"

// Session-ID resumption support for the Fb_Srv loopback server: full
// handshakes issue a random session ID, later handshakes presenting
// it run the abbreviated flight. Used to prove the Pool threads its
// TLS 1.2 session cache into fresh dials.

fb_resume_inc :: proc(srv: ^Fb_Srv, resumed: bool) {
	sync.lock(&srv.mu)
	defer sync.unlock(&srv.mu)
	if resumed {
		srv.resumed_count += 1
	} else {
		srv.full_count += 1
	}
}

fb_resume_counts :: proc(srv: ^Fb_Srv) -> (full: int, resumed: int) {
	sync.lock(&srv.mu)
	defer sync.unlock(&srv.mu)
	return srv.full_count, srv.resumed_count
}

fb_handshake12_v2 :: proc(
	fd: net.TCP_Socket,
	srv: ^Fb_Srv,
	ch_msg: []byte,
	client_random: []byte,
) -> (Fb_Conn, bool) {
	sc: Fb_Conn
	sc.fd = fd
	allocator := srv.allocator
	transcript: hash.Context
	hash.init(&transcript, .SHA256)
	hash.update(&transcript, ch_msg)

	ch_sid: []byte
	if len(ch_msg) > 38 {
		sid_len := int(ch_msg[38])
		if 39 + sid_len <= len(ch_msg) {
			ch_sid = ch_msg[39:39 + sid_len]
		}
	}
	if srv.have_saved && len(ch_sid) == 32 {
		match := true
		for i in 0 ..< 32 {
			if ch_sid[i] != srv.saved_sid[i] {
				match = false
				break
			}
		}
		if match {
			fb_resume_inc(srv, true)
			ok_res := fb_resume_flight12(fd, srv, &sc, &transcript, client_random)
			return sc, ok_res
		}
	}
	fb_resume_inc(srv, false)

	crypto.rand_bytes(srv.next_sid[:])
	srv.offer_sid = srv.next_sid[:]
	priv_ptr, server_random, ok1 := fb_send_flight12(fd, srv, client_random, &transcript, allocator)
	if !ok1 {
		return sc, false
	}
	defer ecdh.private_key_clear(priv_ptr)
	defer free(priv_ptr, allocator)
	wire: [MAX_CIPHERTEXT_FB]byte
	client_pub, ok2 := fb_read_flight12(fd, &transcript, wire[:], allocator)
	if !ok2 {
		return sc, false
	}
	master: [48]byte
	if !fb_derive_keys12(&sc, priv_ptr, client_pub[:], client_random, server_random[:], &transcript, master[:], allocator) {
		return sc, false
	}
	copy(srv.saved_master[:], master[:])
	copy(srv.saved_sid[:], srv.next_sid[:])
	srv.have_saved = true
	if !fb_finish12(&sc, &transcript, master[:], wire[:]) {
		crypto.zero_explicit(&master, size_of(master))
		return sc, false
	}
	crypto.zero_explicit(&master, size_of(master))
	return sc, true
}

// fb_resume_flight12 sends ServerHello (echoing the session ID), CCS
// and the encrypted server Finished over keys derived from the saved
// master secret, then verifies the client Finished.
fb_resume_flight12 :: proc(
	fd: net.TCP_Socket,
	srv: ^Fb_Srv,
	sc: ^Fb_Conn,
	transcript: ^hash.Context,
	client_random: []byte,
) -> bool {
	allocator := srv.allocator
	server_random: [32]byte
	crypto.rand_bytes(server_random[:])
	sh_body, merr := make([dynamic]byte, 0, 128, allocator)
	if merr != nil {
		return false
	}
	defer runtime.delete(sh_body)
	fb_put16d(&sh_body, 0x0303)
	append(&sh_body, ..server_random[:])
	append(&sh_body, 32)
	append(&sh_body, ..srv.saved_sid[:])
	fb_put16d(&sh_body, 0xC02B)
	append(&sh_body, 0)
	ext, eerr := make([dynamic]byte, 0, 64, allocator)
	if eerr != nil {
		return false
	}
	defer runtime.delete(ext)
	append(&ext, 0, 23, 0, 0)
	append(&ext, 0, 16, 0, 11, 0, 9, 8)
	append(&ext, ..transmute([]byte)string("http/1.1"))
	fb_put16d(&sh_body, u16(len(ext)))
	append(&sh_body, ..ext[:])
	sh_msg, merr2 := make([dynamic]byte, 0, len(sh_body) + 4, allocator)
	if merr2 != nil {
		return false
	}
	defer runtime.delete(sh_msg)
	append(&sh_msg, byte(2))
	fb_put24(&sh_msg, len(sh_body))
	append(&sh_msg, ..sh_body[:])
	hash.update(transcript, sh_msg[:])
	if !fb_send_plain(fd, 22, sh_msg[:]) {
		return false
	}

	// Keys from the saved master secret.
	master: [48]byte
	copy(master[:], srv.saved_master[:])
	defer crypto.zero_explicit(&master, size_of(master))
	kb: [40]byte
	rand_seed: [64]byte
	copy(rand_seed[:32], server_random[:])
	copy(rand_seed[32:], client_random)
	fb_prf(master[:], transmute([]byte)string("key expansion"), rand_seed[:], kb[:])
	copy(sc.ck[:], kb[0:16])
	copy(sc.sk[:], kb[16:32])
	copy(sc.civ[:], kb[32:36])
	copy(sc.siv[:], kb[36:40])

	// Server Finished first (abbreviated order).
	thash: [32]byte
	{
		clone_ctx: hash.Context
		hash.clone(&clone_ctx, transcript)
		hash.final(&clone_ctx, thash[:])
	}
	expected: [12]byte
	fb_prf(master[:], transmute([]byte)string("server finished"), thash[:], expected[:])
	sfin: [16]byte
	sfin[0] = 20
	sfin[3] = 12
	copy(sfin[4:], expected[:])
	ccs := [1]byte{1}
	if !fb_send_plain(fd, 20, ccs[:]) {
		return false
	}
	if !fb_encrypt(sc, 22, sfin[:]) {
		return false
	}
	hash.update(transcript, sfin[:])

	// Client CCS, then encrypted client Finished.
	wire: [MAX_CIPHERTEXT_FB]byte
	for {
		ctyp, _, cok := fb_read_record(fd, wire[:])
		if !cok {
			return false
		}
		if ctyp == 20 {
			break
		}
		return false
	}
	fin_plain: [64]byte
	ftyp, fpayload, fok := fb_read_record(fd, wire[:])
	if !fok {
		return false
	}
	fn, dok := fb_decrypt(sc, ftyp, fpayload, fin_plain[:])
	if !dok || ftyp != 22 || fn != 16 || fin_plain[0] != 20 {
		return false
	}
	{
		clone_ctx: hash.Context
		hash.clone(&clone_ctx, transcript)
		hash.final(&clone_ctx, thash[:])
	}
	fb_prf(master[:], transmute([]byte)string("client finished"), thash[:], expected[:])
	if crypto.compare_constant_time(expected[:], fin_plain[4:16]) != 1 {
		return false
	}
	return true
}

fb_pool_roundtrip :: proc(t: ^testing.T, pool: ^Pool, url: string) -> ^Conn {
	conn, cerr := pool_checkout(pool, url, {})
	testing.expect(t, cerr == nil, "fb pool checkout failed")
	if conn == nil {
		return nil
	}
	testing.expect(t, send(conn, Request{method = .GET, url = url}) == nil, "fb pool send failed")
	resp, rerr := read_head(conn)
	testing.expect(t, rerr == nil, "fb pool read_head failed")
	testing.expect_value(t, int(resp.status), 200)
	buf, berr := make([]byte, 64)
	testing.expect(t, berr == nil, "fb pool buf failed")
	defer runtime.delete(buf)
	n, done, body_err := read_body(conn, buf)
	testing.expect(t, body_err == nil, "fb pool read_body failed")
	testing.expect(t, done, "fb pool body not done")
	testing.expect_value(t, string(buf[:n]), "hello")
	free_response(resp)
	return conn
}

@(test)
test_pool_tls12_session_resume :: proc(t: ^testing.T) {
	allocator := context.allocator
	srv, store, url, th := start_fb_server(t, "localhost", true, 3)
	defer runtime.delete(url, allocator)
	srv.resume_mode = true
	pool: Pool
	init_pool(&pool, {}, allocator)

	conn1 := fb_pool_roundtrip(t, &pool, url)
	if conn1 != nil {
		// Close instead of checking in: the next checkout dials
		// fresh and must resume via the pool-owned session cache.
		free_pool_conn(conn1)
	}
	conn2 := fb_pool_roundtrip(t, &pool, url)
	if conn2 != nil {
		_, is12 := conn2.sock.(tls12.Socket)
		testing.expect(t, is12, "second pooled conn not TLS 1.2")
		pool_checkin(&pool, conn2)
	}
	pool_close(&pool)
	full, resumed := fb_resume_counts(srv)
	testing.expect_value(t, full, 1)
	testing.expect_value(t, resumed, 1)
	stop_fb_server(t, srv, store, th)
}
