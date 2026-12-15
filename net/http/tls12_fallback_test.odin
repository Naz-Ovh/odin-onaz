package http

import "base:runtime"
import "core:crypto"
import "core:crypto/aead"
import "core:crypto/cert_store"
import "core:crypto/ecdh"
import "core:crypto/ecdsa"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:crypto/tls"
import "core:crypto/x509"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:crypto/tls12"

// Loopback TLS 1.2-only server for the fallback tests: the first
// connection gets a protocol_version alert (as a 1.2-only server
// answers a TLS 1.3 ClientHello), later connections run a real
// TLS 1.2 handshake (ECDHE-ECDSA-AES128-GCM-SHA256, X25519, EMS,
// ALPN http/1.1) and serve one canned response per app record.

// The fallback tests share the package root-store override, so they
// must not run concurrently with each other.
fb_test_mu: sync.Mutex

Fb_Srv :: struct {
	listen:      net.TCP_Socket,
	allocator:   runtime.Allocator,
	san:         string,
	refuse_first: bool,
	expect_conns: int,
	resume_mode: bool,
	offer_sid:   []byte,
	next_sid:    [32]byte,
	saved_sid:   [32]byte,
	saved_master: [48]byte,
	have_saved:  bool,
	full_count:  int,
	resumed_count: int,
	priv:        ecdsa.Private_Key,
	cert_der:    []byte,
	failed:      bool,
	mu:          sync.Mutex,
	conns:       int,
	requests:    [dynamic]byte,
}

Fb_Conn :: struct {
	fd:     net.TCP_Socket,
	ck:     [32]byte,
	sk:     [32]byte,
	civ:    [4]byte,
	siv:    [4]byte,
	tx_seq: u64,
	rx_seq: u64,
}

fb_count_inc :: proc(srv: ^Fb_Srv) -> int {
	sync.lock(&srv.mu)
	defer sync.unlock(&srv.mu)
	srv.conns += 1
	return srv.conns - 1
}

fb_count :: proc(srv: ^Fb_Srv) -> int {
	sync.lock(&srv.mu)
	defer sync.unlock(&srv.mu)
	return srv.conns
}

fb_put16 :: proc(dst: []byte, v: u16) {
	dst[0] = byte(v >> 8)
	dst[1] = byte(v)
}

fb_put24 :: proc(d: ^[dynamic]byte, v: int) {
	append(d, byte(v >> 16), byte(v >> 8), byte(v))
}

fb_read_exact :: proc(fd: net.TCP_Socket, buf: []byte) -> bool {
	got := 0
	for got < len(buf) {
		n, err := net.recv_tcp(fd, buf[got:])
		if err != nil || n <= 0 {
			return false
		}
		got += n
	}
	return true
}

fb_write_all :: proc(fd: net.TCP_Socket, data: []byte) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(fd, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

fb_send_plain :: proc(fd: net.TCP_Socket, typ: byte, payload: []byte) -> bool {
	header: [5]byte
	header[0] = typ
	fb_put16(header[1:3], 0x0303)
	fb_put16(header[3:5], u16(len(payload)))
	if !fb_write_all(fd, header[:]) {
		return false
	}
	if len(payload) > 0 {
		return fb_write_all(fd, payload)
	}
	return true
}

fb_read_record :: proc(fd: net.TCP_Socket, buf: []byte) -> (typ: byte, payload: []byte, ok: bool) {
	header: [5]byte
	if !fb_read_exact(fd, header[:]) {
		return 0, nil, false
	}
	length := int(header[3]) * 256 + int(header[4])
	if length > len(buf) {
		return header[0], nil, false
	}
	if !fb_read_exact(fd, buf[:length]) {
		return header[0], nil, false
	}
	return header[0], buf[:length], true
}

fb_prf :: proc(secret, label, seed, out: []byte) {
	full_seed: [128]byte
	copy(full_seed[:len(label)], label)
	copy(full_seed[len(label):len(label) + len(seed)], seed)
	a: [32]byte
	hmac.sum(.SHA256, a[:], full_seed[:len(label) + len(seed)], secret)
	written := 0
	for written < len(out) {
		ctx: hmac.Context
		hmac.init(&ctx, .SHA256, secret)
		hmac.update(&ctx, a[:])
		hmac.update(&ctx, full_seed[:len(label) + len(seed)])
		block: [32]byte
		hmac.final(&ctx, block[:])
		want := min(32, len(out) - written)
		copy(out[written:written + want], block[:want])
		written += want
		if written < len(out) {
			hmac.sum(.SHA256, a[:], a[:], secret)
		}
	}
}

fb_aad :: proc(aad: []byte, seq: u64, typ: byte, plain_len: int) {
	for i in 0 ..< 8 {
		aad[7 - i] = byte(seq >> uint(i * 8))
	}
	aad[8] = typ
	fb_put16(aad[9:11], 0x0303)
	fb_put16(aad[11:13], u16(plain_len))
}

fb_encrypt :: proc(sc: ^Fb_Conn, typ: byte, plain: []byte) -> bool {
	wire: [4352]byte
	wire[0] = typ
	fb_put16(wire[1:3], 0x0303)
	fb_put16(wire[3:5], u16(8 + len(plain) + 16))
	for i in 0 ..< 8 {
		wire[5 + 7 - i] = byte(sc.tx_seq >> uint(i * 8))
	}
	nonce: [12]byte
	copy(nonce[:4], sc.siv[:])
	copy(nonce[4:], wire[5:13])
	aad: [13]byte
	fb_aad(aad[:], sc.tx_seq, typ, len(plain))
	aead.seal_oneshot(.AES_GCM_128, wire[13:13 + len(plain)], wire[13 + len(plain):13 + len(plain) + 16], sc.sk[:16], nonce[:], aad[:], plain)
	sc.tx_seq += 1
	return fb_write_all(sc.fd, wire[:13 + len(plain) + 16])
}

fb_decrypt :: proc(sc: ^Fb_Conn, typ: byte, payload: []byte, out: []byte) -> (int, bool) {
	if len(payload) < 24 {
		return 0, false
	}
	plain_len := len(payload) - 8 - 16
	nonce: [12]byte
	copy(nonce[:4], sc.civ[:])
	copy(nonce[4:], payload[:8])
	aad: [13]byte
	fb_aad(aad[:], sc.rx_seq, typ, plain_len)
	ok := aead.open_oneshot(.AES_GCM_128, out[:plain_len], sc.ck[:16], nonce[:], aad[:], payload[8:8 + plain_len], payload[len(payload) - 16:])
	if !ok {
		return 0, false
	}
	sc.rx_seq += 1
	return plain_len, true
}

fb_shift_time :: proc(t: time.Time, d: time.Duration) -> time.Time {
	return transmute(time.Time)(transmute(i64)t + i64(d))
}

fb_make_cert :: proc(srv: ^Fb_Srv) -> bool {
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
	defer runtime.delete(bc, allocator)
	ku, e2 := x509.marshal_ext_key_usage({.Digital_Signature, .Key_Cert_Sign}, true, allocator)
	if e2 != nil {
		return false
	}
	defer runtime.delete(ku, allocator)
	eku, e3 := x509.marshal_ext_ext_key_usage({.Server_Auth}, false, allocator)
	if e3 != nil {
		return false
	}
	defer runtime.delete(eku, allocator)
	san, e4 := x509.marshal_ext_san([]string{srv.san}, nil, false, allocator)
	if e4 != nil {
		return false
	}
	defer runtime.delete(san, allocator)
	now := time.now()
	dn := []x509.DN_Attribute{{type = .Common_Name, value = srv.san}}
	exts := [][]byte{bc, ku, eku, san}
	tbs, e5 := x509.marshal_tbs_certificate(x509.TBS_Certificate{
		serial = []byte{1},
		signature_algorithm = .ECDSA_SHA256,
		issuer = dn,
		not_before = fb_shift_time(now, -48 * time.Hour),
		not_after = fb_shift_time(now, 365 * 24 * time.Hour),
		subject = dn,
		public_key = x509.Public_Key{algorithm = .ECDSA_P256, ec_point = pub[:]},
		extensions = exts,
	}, allocator)
	if e5 != nil {
		return false
	}
	defer runtime.delete(tbs, allocator)
	sig, sok := ecdsa.sign_asn1(&srv.priv, .SHA256, tbs, allocator)
	if !sok {
		return false
	}
	defer runtime.delete(sig, allocator)
	cert, e6 := x509.marshal_certificate(tbs, .ECDSA_SHA256, sig, allocator)
	if e6 != nil {
		return false
	}
	srv.cert_der = cert
	return true
}

fb_handshake12 :: proc(fd: net.TCP_Socket, srv: ^Fb_Srv) -> (Fb_Conn, bool) {
	sc: Fb_Conn
	sc.fd = fd
	allocator := srv.allocator
	wire: [MAX_CIPHERTEXT_FB]byte
	typ, payload, ok := fb_read_record(fd, wire[:])
	if !ok || typ != 22 || len(payload) < 38 {
		return sc, false
	}
	ch_msg: [dynamic]byte
	defer runtime.delete(ch_msg)
	{
		made, merr := make([dynamic]byte, 0, len(payload), allocator)
		if merr != nil {
			return sc, false
		}
		ch_msg = made
	}
	append(&ch_msg, ..payload)
	client_random: [32]byte
	copy(client_random[:], payload[6:38])
	if srv.resume_mode {
		return fb_handshake12_v2(fd, srv, ch_msg[:], client_random[:])
	}
	transcript: hash.Context
	hash.init(&transcript, .SHA256)
	hash.update(&transcript, ch_msg[:])
	priv_ptr, server_random, ok1 := fb_send_flight12(fd, srv, client_random[:], &transcript, allocator)
	if !ok1 {
		return sc, false
	}
	defer ecdh.private_key_clear(priv_ptr)
	defer free(priv_ptr, allocator)
	client_pub, ok2 := fb_read_flight12(fd, &transcript, wire[:], allocator)
	if !ok2 {
		return sc, false
	}
	master: [48]byte
	if !fb_derive_keys12(&sc, priv_ptr, client_pub[:], client_random[:], server_random[:], &transcript, master[:], allocator) {
		return sc, false
	}
	if !fb_finish12(&sc, &transcript, master[:], wire[:]) {
		crypto.zero_explicit(&master, size_of(master))
		return sc, false
	}
	crypto.zero_explicit(&master, size_of(master))
	return sc, true
}

fb_send_flight12 :: proc(
	fd: net.TCP_Socket,
	srv: ^Fb_Srv,
	client_random: []byte,
	transcript: ^hash.Context,
	allocator: runtime.Allocator,
) -> (priv_ptr: ^ecdh.Private_Key, server_random: [32]byte, ok: bool) {
	crypto.rand_bytes(server_random[:])
	sh_body, merr := make([dynamic]byte, 0, 128, allocator)
	if merr != nil {
		return nil, server_random, false
	}
	defer runtime.delete(sh_body)
	fb_put16d(&sh_body, 0x0303)
	append(&sh_body, ..server_random[:])
	append(&sh_body, byte(len(srv.offer_sid)))
	append(&sh_body, ..srv.offer_sid)
	fb_put16d(&sh_body, 0xC02B)
	append(&sh_body, 0)
	ext, eerr := make([dynamic]byte, 0, 64, allocator)
	if eerr != nil {
		return nil, server_random, false
	}
	defer runtime.delete(ext)
	append(&ext, 0, 23, 0, 0)
	append(&ext, 0, 16, 0, 11, 0, 9, 8)
	append(&ext, ..transmute([]byte)string("http/1.1"))
	fb_put16d(&sh_body, u16(len(ext)))
	append(&sh_body, ..ext[:])
	sh_msg, merr2 := make([dynamic]byte, 0, len(sh_body) + 4, allocator)
	if merr2 != nil {
		return nil, server_random, false
	}
	defer runtime.delete(sh_msg)
	append(&sh_msg, byte(2))
	fb_put24(&sh_msg, len(sh_body))
	append(&sh_msg, ..sh_body[:])
	hash.update(transcript, sh_msg[:])
	if !fb_send_plain(fd, 22, sh_msg[:]) {
		return nil, server_random, false
	}

	cert_msg, cerr := make([dynamic]byte, 0, len(srv.cert_der) + 10, allocator)
	if cerr != nil {
		return nil, server_random, false
	}
	defer runtime.delete(cert_msg)
	append(&cert_msg, byte(11))
	fb_put24(&cert_msg, len(srv.cert_der) + 6)
	fb_put24(&cert_msg, len(srv.cert_der) + 3)
	fb_put24(&cert_msg, len(srv.cert_der))
	append(&cert_msg, ..srv.cert_der)
	if !fb_send_plain(fd, 22, cert_msg[:]) {
		return nil, server_random, false
	}
	hash.update(transcript, cert_msg[:])

	ptr, perr := new(ecdh.Private_Key, allocator)
	priv_ptr = ptr
	if perr != nil {
		return nil, server_random, false
	}
	if !ecdh.private_key_generate(priv_ptr, .X25519) {
		free(priv_ptr, allocator)
		return nil, server_random, false
	}
	params: [36]byte
	params[0] = 3
	fb_put16(params[1:3], 29)
	params[3] = 32
	ecdh.private_key_public_bytes(priv_ptr, params[4:36])
	signed: [100]byte
	copy(signed[:32], client_random)
	copy(signed[32:64], server_random[:])
	copy(signed[64:], params[:36])
	sig, sok := ecdsa.sign_asn1(&srv.priv, .SHA256, signed[:], allocator)
	if !sok {
		ecdh.private_key_clear(priv_ptr)
		free(priv_ptr, allocator)
		return nil, server_random, false
	}
	ske_msg, serr := make([dynamic]byte, 0, len(sig) + 48, allocator)
	if serr != nil {
		runtime.delete(sig, allocator)
		ecdh.private_key_clear(priv_ptr)
		free(priv_ptr, allocator)
		return nil, server_random, false
	}
	defer runtime.delete(ske_msg)
	append(&ske_msg, byte(12))
	fb_put24(&ske_msg, 36 + 4 + len(sig))
	append(&ske_msg, ..params[:36])
	fb_put16d(&ske_msg, 0x0403)
	fb_put16d(&ske_msg, u16(len(sig)))
	append(&ske_msg, ..sig)
	runtime.delete(sig, allocator)
	if !fb_send_plain(fd, 22, ske_msg[:]) {
		ecdh.private_key_clear(priv_ptr)
		free(priv_ptr, allocator)
		return nil, server_random, false
	}
	hash.update(transcript, ske_msg[:])

	shd := [4]byte{14, 0, 0, 0}
	if !fb_send_plain(fd, 22, shd[:]) {
		ecdh.private_key_clear(priv_ptr)
		free(priv_ptr, allocator)
		return nil, server_random, false
	}
	hash.update(transcript, shd[:])
	return priv_ptr, server_random, true
}

fb_read_flight12 :: proc(
	fd: net.TCP_Socket,
	transcript: ^hash.Context,
	wire: []byte,
	allocator: runtime.Allocator,
) -> (client_pub: [32]byte, ok: bool) {
	flight, merr := make([dynamic]byte, 0, 1024, allocator)
	if merr != nil {
		return client_pub, false
	}
	defer runtime.delete(flight)
	have_pub := false
	for {
		ctyp, cpayload, cok := fb_read_record(fd, wire)
		if !cok {
			return client_pub, false
		}
		if ctyp == 20 {
			break
		}
		if ctyp != 22 {
			return client_pub, false
		}
		buf := cpayload
		for len(buf) >= 4 {
			mlen := (int(buf[1]) << 16) | (int(buf[2]) << 8) | int(buf[3])
			if len(buf) < 4 + mlen {
				return client_pub, false
			}
			msg := buf[:4 + mlen]
			if msg[0] == 16 {
				if mlen != 33 || msg[4] != 32 {
					return client_pub, false
				}
				copy(client_pub[:], msg[5:37])
				have_pub = true
			}
			hash.update(transcript, msg)
			buf = buf[4 + mlen:]
		}
	}
	return client_pub, have_pub
}

fb_derive_keys12 :: proc(
	sc: ^Fb_Conn,
	priv_ptr: ^ecdh.Private_Key,
	client_pub: []byte,
	client_random: []byte,
	server_random: []byte,
	transcript: ^hash.Context,
	out_master: []byte,
	allocator: runtime.Allocator,
) -> bool {
	peer: ecdh.Public_Key
	if !ecdh.public_key_set_bytes(&peer, .X25519, client_pub) {
		return false
	}
	shared: [32]byte
	if !ecdh.ecdh(priv_ptr, &peer, shared[:]) {
		return false
	}
	sess: [32]byte
	{
		clone_ctx: hash.Context
		hash.clone(&clone_ctx, transcript)
		hash.final(&clone_ctx, sess[:])
	}
	fb_prf(shared[:], transmute([]byte)string("extended master secret"), sess[:], out_master)
	kb: [40]byte
	rand_seed: [64]byte
	copy(rand_seed[:32], server_random)
	copy(rand_seed[32:], client_random)
	fb_prf(out_master, transmute([]byte)string("key expansion"), rand_seed[:], kb[:])
	copy(sc.ck[:], kb[0:16])
	copy(sc.sk[:], kb[16:32])
	copy(sc.civ[:], kb[32:36])
	copy(sc.siv[:], kb[36:40])
	_ = allocator
	crypto.zero_explicit(&shared, size_of(shared))
	return true
}

fb_finish12 :: proc(sc: ^Fb_Conn, transcript: ^hash.Context, master: []byte, wire: []byte) -> bool {
	fin_plain: [64]byte
	ftyp, fpayload, fok := fb_read_record(sc.fd, wire)
	if !fok {
		return false
	}
	fn, dok := fb_decrypt(sc, ftyp, fpayload, fin_plain[:])
	if !dok || ftyp != 22 || fn != 16 || fin_plain[0] != 20 {
		return false
	}
	thash: [32]byte
	{
		clone_ctx: hash.Context
		hash.clone(&clone_ctx, transcript)
		hash.final(&clone_ctx, thash[:])
	}
	expected: [12]byte
	fb_prf(master, transmute([]byte)string("client finished"), thash[:], expected[:])
	if crypto.compare_constant_time(expected[:], fin_plain[4:16]) != 1 {
		return false
	}
	hash.update(transcript, fin_plain[:fn])

	ccs := [1]byte{1}
	if !fb_send_plain(sc.fd, 20, ccs[:]) {
		return false
	}
	{
		clone_ctx: hash.Context
		hash.clone(&clone_ctx, transcript)
		hash.final(&clone_ctx, thash[:])
	}
	fb_prf(master, transmute([]byte)string("server finished"), thash[:], expected[:])
	sfin: [16]byte
	sfin[0] = 20
	sfin[3] = 12
	copy(sfin[4:], expected[:])
	return fb_encrypt(sc, 22, sfin[:])
}

MAX_CIPHERTEXT_FB :: 18432

fb_put16d :: proc(d: ^[dynamic]byte, v: u16) {
	append(d, byte(v >> 8), byte(v))
}

fb_serve_app :: proc(sc: ^Fb_Conn, srv: ^Fb_Srv) -> bool {
	response := transmute([]byte)string("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: keep-alive\r\n\r\nhello")
	buf: [16384]byte
	for {
		typ, payload, ok := fb_read_record(sc.fd, buf[:])
		if !ok {
			return false
		}
		plain: [16384]byte
		n, dok := fb_decrypt(sc, typ, payload, plain[:])
		if !dok {
			return false
		}
		if typ == 21 {
			return n == 2 && plain[1] == 0
		}
		if typ != 23 {
			return false
		}
		append(&srv.requests, ..plain[:n])
		if !fb_encrypt(sc, 23, response) {
			return false
		}
	}
}

fb_thread :: proc(data: rawptr) {
	srv := (^Fb_Srv)(data)
	for idx := 0; idx < srv.expect_conns; idx += 1 {
		client, _, aerr := net.accept_tcp(srv.listen)
		if aerr != nil {
			srv.failed = true
			return
		}
		n := fb_count_inc(srv)
		if n == 0 && srv.refuse_first {
			wire: [MAX_CIPHERTEXT_FB]byte
			_, _, rok := fb_read_record(client, wire[:])
			if rok {
				alert := [2]byte{2, 70}
			fb_send_plain(client, 21, alert[:])
			}
			net.close(client)
			continue
		}
		sc, ok := fb_handshake12(client, srv)
		if !ok || !fb_serve_app(&sc, srv) {
			srv.failed = true
			net.close(client)
			return
		}
		net.close(client)
	}
}

start_fb_server :: proc(
	t: ^testing.T,
	san: string,
	refuse_first: bool,
	expect_conns: int,
) -> (srv: ^Fb_Srv, store: ^cert_store.Store, url: string, th: ^thread.Thread) {
	return start_fb_server_ex(t, san, refuse_first, expect_conns, true)
}

start_fb_server_ex :: proc(
	t: ^testing.T,
	san: string,
	refuse_first: bool,
	expect_conns: int,
	install_global: bool,
) -> (srv: ^Fb_Srv, store: ^cert_store.Store, url: string, th: ^thread.Thread) {
	sync.lock(&fb_test_mu)
	allocator := context.allocator
	srv_ptr, nerr := new(Fb_Srv, allocator)
	testing.expect(t, nerr == nil, "fb srv alloc")
	srv = srv_ptr
	srv.allocator = allocator
	srv.san = san
	srv.refuse_first = refuse_first
	srv.expect_conns = expect_conns
	got, gerr := make([dynamic]byte, 0, allocator)
	testing.expect(t, gerr == nil, "fb requests make")
	srv.requests = got
	testing.expect(t, fb_make_cert(srv), "fb cert failed")
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "fb listen failed")
	srv.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "fb bound failed")
	store_ptr, serr := new(cert_store.Store, allocator)
	testing.expect(t, serr == nil, "fb store alloc")
	store = store_ptr
	cert_store.init(store, allocator)
	aerr := cert_store.append_der(store, srv.cert_der)
	testing.expect(t, aerr == nil, "fb store append")
	if install_global {
		set_tls_root_store(store)
	}
	th = thread.create_and_start_with_data(rawptr(srv), fb_thread)
	b := strings_builder_make(allocator)
	strings_write(&b, "https://localhost:")
	write_u64_to_builder(&b, u64(ep.port))
	url = strings_to_string(b)
	return srv, store, url, th
}

stop_fb_server :: proc(t: ^testing.T, srv: ^Fb_Srv, store: ^cert_store.Store, th: ^thread.Thread, expect_failure := false) {
	set_tls_root_store(nil)
	net.shutdown(srv.listen, .Both)
	net.close(srv.listen)
	thread.join(th)
	thread.destroy(th)
	sync.unlock(&fb_test_mu)
	if !expect_failure {
		testing.expect(t, !srv.failed, "fb server thread failed")
	}
	cert_store.destroy(store)
	free(store, srv.allocator)
	runtime.delete(srv.cert_der, srv.allocator)
	ecdsa.private_key_clear(&srv.priv)
	runtime.delete(srv.requests)
	free(srv, srv.allocator)
}

strings_builder_make :: proc(allocator: runtime.Allocator) -> strings.Builder {
	return strings.builder_make(allocator)
}

strings_write :: proc(b: ^strings.Builder, s: string) {
	strings.write_string(b, s)
}

strings_to_string :: proc(b: strings.Builder) -> string {
	return strings.to_string(b)
}

fb_roundtrip :: proc(t: ^testing.T, url: string) -> Conn {
	conn: Conn
	derr := dial(&conn, url)
	testing.expect(t, derr == nil, "fb dial failed")
	testing.expect(t, send(&conn, Request{method = .GET, url = url}) == nil, "fb send failed")
	resp, rerr := read_head(&conn)
	if !testing.expect(t, rerr == nil, "fb read_head failed") {
		return conn
	}
	defer free_response(resp)
	testing.expect_value(t, int(resp.status), 200)
	buf := make([]byte, 64, context.allocator)
	defer runtime.delete(buf)
	n, done, berr := read_body(&conn, buf)
	testing.expect(t, berr == nil, "fb read_body failed")
	testing.expect(t, done, "fb body not done")
	testing.expect_value(t, string(buf[:n]), "hello")
	return conn
}

@(test)
test_fallback_tls12_end_to_end :: proc(t: ^testing.T) {
	srv, store, url, th := start_fb_server(t, "localhost", true, 2)
	defer runtime.delete(url)
	conn := fb_roundtrip(t, url)
	_, is12 := conn.sock.(tls12.Socket)
	testing.expect(t, is12, "conn did not fall back to TLS 1.2")
	close(&conn)
	stop_fb_server(t, srv, store, th)
}

@(test)
test_fallback_remembers_host :: proc(t: ^testing.T) {
	srv, store, url, th := start_fb_server(t, "localhost", true, 3)
	defer runtime.delete(url)
	conn1 := fb_roundtrip(t, url)
	close(&conn1)
	conn2 := fb_roundtrip(t, url)
	_, is12 := conn2.sock.(tls12.Socket)
	testing.expect(t, is12, "second dial not TLS 1.2")
	close(&conn2)
	testing.expect_value(t, fb_count(srv), 3)
	stop_fb_server(t, srv, store, th)
}

@(test)
test_fallback_cert_failure_no_retry :: proc(t: ^testing.T) {
	srv, store, url, th := start_fb_server(t, "other.test", true, 2)
	defer runtime.delete(url)
	conn: Conn
	err := dial(&conn, url)
	testing.expect(t, err != nil, "bad cert must fail dial")
	is_bad_cert := false
	#partial switch e in err {
	case tls.Error:
		#partial switch v in e {
		case tls.Protocol_Error:
			is_bad_cert = v == .Bad_Certificate
		}
	}
	testing.expect(t, is_bad_cert, "expected Bad_Certificate from TLS 1.2 leg")
	close(&conn)
	stop_fb_server(t, srv, store, th, true)
}

@(test)
test_version_refusal_classifier :: proc(t: ^testing.T) {
	cases := []struct {
		err:  tls.Error,
		want: bool,
	}{
		{tls.Error(tls.Protocol_Error.Protocol_Version), true},
		{tls.Error(tls.Protocol_Error.Handshake_Failure), true},
		{tls.Error(tls.Protocol_Error.Illegal_Parameter), true},
		{tls.Error(tls.Protocol_Error.Inappropriate_Fallback), true},
		{tls.Error(tls.Protocol_Error.Unsupported_Extension), true},
		{tls.Error(tls.Protocol_Error.Bad_Certificate), false},
		{tls.Error(tls.Protocol_Error.Certificate_Expired), false},
		{tls.Error(tls.Protocol_Error.Unknown_Ca), false},
		{tls.Error(tls.Protocol_Error.Certificate_Unknown), false},
		{tls.Error(tls.Protocol_Error.Unsupported_Certificate), false},
		{tls.Error(tls.Protocol_Error.Decrypt_Error), false},
		{tls.Error(tls.Protocol_Error.Decode_Error), false},
		{tls.Error(tls.Protocol_Error.Bad_Record_Mac), false},
		{tls.Error(tls.Protocol_Error.Record_Overflow), false},
		{tls.Error(tls.Protocol_Error.Unexpected_Message), true},
		{tls.Error(tls.Protocol_Error.General_Error), false},
		{tls.Error(tls.Protocol_Error.Close_Notify), false},
		{tls.Error(tls.General_Error.Failed_Key_Share_Generation), false},
	}
	for c in cases {
		testing.expect_value(t, tls13_is_version_refusal(wrap_tls_error(c.err)), c.want)
	}
	testing.expect(t, !tls13_is_version_refusal(Http_Error.Timed_Out), "timeout is not a version refusal")
	testing.expect(t, !tls13_is_version_refusal(nil), "nil is not a version refusal")
}

@(test)
test_tls12_host_memory_unit :: proc(t: ^testing.T) {
	testing.expect(t, !host_needs_tls12("memory-unit.invalid", 4321), "unknown host remembered")
	remember_tls12_host("memory-unit.invalid", 4321)
	testing.expect(t, host_needs_tls12("memory-unit.invalid", 4321), "remembered host forgotten")
	testing.expect(t, host_needs_tls12("MEMORY-UNIT.INVALID", 4321), "host key not case-insensitive")
	testing.expect(t, !host_needs_tls12("memory-unit.invalid", 4322), "wrong port remembered")
}
