package main

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/ecdh"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:crypto/hkdf"
import "core:crypto/hmac"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:time"
import tls "onaz:crypto/tls"

PLAINTEXT_RECORD :: 16384
RECORD_HEADER :: 5
AEAD_TAG :: 16
MAX_RECORD :: RECORD_HEADER + PLAINTEXT_RECORD + 1 + AEAD_TAG
ENC_RECORDS :: 8192
DEC_BATCH_RECORDS :: 512
DEC_PASSES :: 8
HS_ITERS :: 200
HS_WARMUP :: 10
HELLO_RETRY_RANDOM := [32]u8{
	0xcf, 0x21, 0xad, 0x74, 0xe5, 0x9a, 0x61, 0x11, 0xbe, 0x1d, 0x8c, 0x02, 0x1e, 0x65, 0xb8, 0x91,
	0xc2, 0xa2, 0x11, 0x16, 0x7a, 0xbb, 0x8c, 0x5e, 0x07, 0x9e, 0x09, 0xe2, 0xc8, 0xa8, 0x33, 0x9c,
}
SERVER_VERIFY_CONTEXT :: "TLS 1.3, server CertificateVerify"
EXT_SUPPORTED_VERSIONS :: u16(43)
EXT_KEY_SHARE :: u16(51)
GROUP_X25519 :: u16(0x001d)
GROUP_P256 :: u16(0x0017)
SIG_ED25519 :: u16(0x0807)
ED_CERT_HEX :: "3082011b3081cea003020102021468bb04cd87fa6eb0642a95614935b0016f29109c300506032b657030143112301006035504030c096c6f63616c686f7374301e170d3236313231363139323233325a170d3336313231333139323233325a30143112301006035504030c096c6f63616c686f7374302a300506032b6570032100c118e408787677feb775481b6271e2e5d6b1d58d5b0f6ad5bb052ed04e888482a3323030301d0603551d0e04160414221816aef98e2b1988573b3caa3bf2a71a5dccdd300f0603551d130101ff040530030101ff300506032b657003410096d5def12a1dfceacb4775d21033909b72e1a464ff11df043cbd3ffa6e7375c30a60f54533f9a87c993d4b917ca8bb9d14834dee62141761a03ee6ca4810c80f"
ED_SEED_HEX :: "e3a1fdf3135a3f9200462f425cdf477597c716458e495dcbf69390b5617ac097"

Aead_Row :: struct {
	suite:      string,
	enc_cpu_ms: f64,
	enc_mbs:    f64,
	dec_cpu_ms: f64,
	dec_mbs:    f64,
	peak_kib:   int,
	ok:         bool,
}
Handshake_Row :: struct {
	mode:     string,
	wall_ms:  f64,
	cpu_ms:   f64,
	iters:    int,
	peak_kib: int,
	ok:       bool,
}
Bench_Server :: struct {
	suite:            tls.Cipher_Suite,
	hash_algo:        hash.Algorithm,
	aead_algo:        aead.Algorithm,
	hash_len:         int,
	key_len:          int,
	cert:             []u8,
	ed_priv:          ed25519.Private_Key,
	transcript:       hash.Context,
	session_id:       [32]u8,
	sid_len:          int,
	handshake_secret: [48]u8,
	server_hs_secret: [48]u8,
	tx_key:           [32]u8,
	tx_iv:            [12]u8,
	app_key:          [32]u8,
	app_iv:           [12]u8,
}
Client_Hello :: struct {
	msg:            []u8,
	session_id:     []u8,
	keyshare_group: u16,
	keyshare:       []u8,
}
Out :: struct {
	buf: []u8,
	n:   int,
}

take :: proc(d: []u8, p: ^int, n: int) -> (b: []u8, ok: bool) {
	if n < 0 || p^ < 0 || p^ > len(d) || n > len(d) - p^ { return nil, false }
	b = d[p^:p^ + n]
	p^ += n
	return b, true
}

get16_at :: proc(b: []u8) -> u16 {
	return (u16(b[0]) << 8) | u16(b[1])
}

get16 :: proc(d: []u8, p: ^int) -> (v: u16, ok: bool) {
	b, bok := take(d, p, 2)
	if !bok { return 0, false }
	return get16_at(b), true
}

put_u16 :: proc(b: []u8, v: u16) {
	b[0] = u8(v >> 8)
	b[1] = u8(v)
}

wr_u8 :: proc(o: ^Out, v: u8) -> bool {
	if o.n < 0 || o.n >= len(o.buf) { return false }
	o.buf[o.n] = v
	o.n += 1
	return true
}

wr_u16 :: proc(o: ^Out, v: u16) -> bool {
	if o.n < 0 || o.n > len(o.buf) - 2 { return false }
	put_u16(o.buf[o.n:o.n + 2], v)
	o.n += 2
	return true
}

wr_u24 :: proc(o: ^Out, v: int) -> bool {
	if o.n < 0 || o.n > len(o.buf) - 3 || v < 0 || v > 0xffffff { return false }
	o.buf[o.n] = u8(v >> 16)
	o.buf[o.n + 1] = u8(v >> 8)
	o.buf[o.n + 2] = u8(v)
	o.n += 3
	return true
}

wr_bytes :: proc(o: ^Out, b: []u8) -> bool {
	if o.n < 0 || o.n > len(o.buf) || len(b) > len(o.buf) - o.n { return false }
	copy(o.buf[o.n:], b)
	o.n += len(b)
	return true
}

set_u16_at :: proc(b: []u8, off: int, v: u16) {
	put_u16(b[off:off + 2], v)
}

set_u24_at :: proc(b: []u8, off: int, v: int) {
	b[off] = u8(v >> 16)
	b[off + 1] = u8(v >> 8)
	b[off + 2] = u8(v)
}

next_ext :: proc(d: []u8, p: ^int) -> (typ: u16, data: []u8, ok: bool) {
	typ, ok = get16(d, p)
	if !ok { return 0, nil, false }
	n, nok := get16(d, p)
	if !nok { return 0, nil, false }
	data, ok = take(d, p, int(n))
	if !ok { return 0, nil, false }
	return typ, data, true
}

suite_params :: proc(suite: tls.Cipher_Suite) -> (hash.Algorithm, aead.Algorithm, int, bool) {
	switch suite {
	case .TLS_AES_128_GCM_SHA256:
		return .SHA256, .AES_GCM_128, 16, true
	case .TLS_AES_256_GCM_SHA384:
		return .SHA384, .AES_GCM_256, 32, true
	case .TLS_CHACHA20_POLY1305_SHA256:
		return .SHA256, .CHACHA20POLY1305, 32, true
	}
	return .Invalid, .Invalid, 0, false
}

hkdf_label :: proc(ha: hash.Algorithm, secret: []u8, label: string, ctx: []u8, dst: []u8) {
	info: [200]u8 = ---
	n := 0
	info[0] = u8(len(dst) >> 8)
	info[1] = u8(len(dst))
	n = 2
	info[n] = u8(6 + len(label))
	n += 1
	copy(info[n:], "tls13 ")
	n += 6
	copy(info[n:], label)
	n += len(label)
	info[n] = u8(len(ctx))
	n += 1
	copy(info[n:], ctx)
	n += len(ctx)
	hkdf.expand(ha, secret, info[:n], dst)
}

advance_secret :: proc(ha: hash.Algorithm, secret, ikm, dst: []u8) {
	hl := hash.DIGEST_SIZES[ha]
	empty: [48]u8 = ---
	derived: [48]u8 = ---
	hash.hash_bytes_to_buffer(ha, nil, empty[:hl])
	hkdf_label(ha, secret, "derived", empty[:hl], derived[:hl])
	hkdf.extract(ha, derived[:hl], ikm, dst[:hl])
}

finished_mac :: proc(ha: hash.Algorithm, base_secret, transcript, out: []u8) {
	hl := hash.DIGEST_SIZES[ha]
	key: [48]u8 = ---
	hkdf_label(ha, base_secret, "finished", nil, key[:hl])
	hmac.sum(ha, out[:hl], transcript[:hl], key[:hl])
}

derive_key_iv :: proc(ha: hash.Algorithm, aa: aead.Algorithm, secret, key, iv: []u8) {
	hkdf_label(ha, secret, "key", nil, key)
	hkdf_label(ha, secret, "iv", nil, iv)
}

make_nonce :: proc(iv: [12]u8, seq: u64, out: ^[12]u8) {
	out^ = iv
	for i in 0 ..< 8 {
		out[4 + i] ~= u8(seq >> uint((7 - i) * 8))
	}
}

seal_record_raw :: proc(algo: aead.Algorithm, key: []u8, iv: [12]u8, seq: u64, inner_type: u8, pt, out: []u8) -> int {
	ilen := len(pt) + 1
	need := RECORD_HEADER + ilen + AEAD_TAG
	out[0] = 23
	out[1] = 0x03
	out[2] = 0x03
	put_u16(out[3:5], u16(ilen + AEAD_TAG))
	ct := out[RECORD_HEADER:RECORD_HEADER + ilen]
	copy(ct[:len(pt)], pt)
	ct[len(pt)] = inner_type
	tag := out[RECORD_HEADER + ilen:need]
	nonce: [12]u8 = ---
	make_nonce(iv, seq, &nonce)
	aead.seal_oneshot(algo, ct, tag, key, nonce[:], out[:RECORD_HEADER], ct)
	return need
}

write_plain_record :: proc(out: []u8, typ: u8, payload: []u8) -> int {
	need := RECORD_HEADER + len(payload)
	out[0] = typ
	out[1] = 0x03
	out[2] = 0x03
	put_u16(out[3:5], u16(len(payload)))
	copy(out[RECORD_HEADER:need], payload)
	return need
}

parse_client_hello :: proc(msg: []u8) -> (info: Client_Hello, ok: bool) {
	if len(msg) < 4 || msg[0] != 1 || ((int(msg[1]) << 16) | (int(msg[2]) << 8) | int(msg[3])) != len(msg) - 4 { return {}, false }
	p := 4
	if _, vok := get16(msg, &p); !vok { return {}, false }
	if _, rok := take(msg, &p, 32); !rok { return {}, false }
	sid_len, sidl_ok := take(msg, &p, 1)
	if !sidl_ok { return {}, false }
	sid, sidok := take(msg, &p, int(sid_len[0]))
	if !sidok { return {}, false }
	cs_len, csok := get16(msg, &p)
	if !csok { return {}, false }
	if _, cok := take(msg, &p, int(cs_len)); !cok { return {}, false }
	cm_len, cmok := take(msg, &p, 1)
	if !cmok { return {}, false }
	if _, cmb := take(msg, &p, int(cm_len[0])); !cmb { return {}, false }
	ext_len, eok := get16(msg, &p)
	if !eok { return {}, false }
	exts, exok := take(msg, &p, int(ext_len))
	if !exok || p != len(msg) { return {}, false }
	ep := 0
	found := false
	for ep < len(exts) {
		typ, data, xok := next_ext(exts, &ep)
		if !xok { return {}, false }
		if typ != EXT_KEY_SHARE {
			continue
		}
		kp := 0
		if _, lok := get16(data, &kp); !lok { return {}, false }
		for kp < len(data) {
			grp, gok := get16(data, &kp)
			klen, klok := get16(data, &kp)
			key, keyok := take(data, &kp, int(klen))
			if !gok || !klok || !keyok { return {}, false }
			if !found {
				info.keyshare_group = grp
				info.keyshare = key
				found = true
			}
		}
	}
	if !found || len(info.keyshare) == 0 { return {}, false }
	info.msg = msg
	info.session_id = sid
	return info, true
}

write_server_hello_msg :: proc(
	msg: []u8,
	session_id: []u8,
	suite: tls.Cipher_Suite,
	group: u16,
	pub: []u8,
	hrr: bool,
) -> (written: int, ok: bool) {
	o := Out{buf = msg}
	if !wr_u8(&o, 2) || !wr_u24(&o, 0) || !wr_u16(&o, 0x0303) { return 0, false }
	if hrr {
		for b in HELLO_RETRY_RANDOM {
			if !wr_u8(&o, b) { return 0, false }
		}
	} else {
		for i in 0 ..< 32 {
			if !wr_u8(&o, u8(0x80 + i)) { return 0, false }
		}
	}
	if !wr_u8(&o, u8(len(session_id))) || !wr_bytes(&o, session_id) || !wr_u16(&o, u16(suite)) || !wr_u8(&o, 0) { return 0, false }
	ext_off := o.n
	if !wr_u16(&o, 0) || !wr_u16(&o, EXT_SUPPORTED_VERSIONS) || !wr_u16(&o, 2) || !wr_u16(&o, 0x0304) { return 0, false }
	if hrr {
		if !wr_u16(&o, EXT_KEY_SHARE) || !wr_u16(&o, 2) || !wr_u16(&o, group) { return 0, false }
	} else {
		if !wr_u16(&o, EXT_KEY_SHARE) || !wr_u16(&o, u16(4 + len(pub))) ||
		   !wr_u16(&o, group) || !wr_u16(&o, u16(len(pub))) || !wr_bytes(&o, pub) {
			return 0, false
		}
	}
	set_u16_at(msg, ext_off, u16(o.n - (ext_off + 2)))
	set_u24_at(msg, 1, o.n - 4)
	return o.n, true
}

server_init :: proc(s: ^Bench_Server, suite: tls.Cipher_Suite, cert: []u8, seed: []u8) -> bool {
	ha, aa, kl, ok := suite_params(suite)
	if !ok || len(seed) != 32 || !ed25519.private_key_set_bytes(&s.ed_priv, seed) { return false }
	s.suite = suite
	s.hash_algo = ha
	s.aead_algo = aa
	s.hash_len = hash.DIGEST_SIZES[ha]
	s.key_len = kl
	s.cert = cert
	return true
}

server_request_hrr :: proc(s: ^Bench_Server, ch: ^Client_Hello, out_record: []u8) -> (written: int, ok: bool) {
	copy(s.session_id[:], ch.session_id)
	s.sid_len = len(ch.session_id)
	msg: [256]u8 = ---
	mn, mok := write_server_hello_msg(msg[:], ch.session_id, s.suite, GROUP_P256, nil, true)
	if !mok { return 0, false }
	hash.init(&s.transcript, s.hash_algo)
	ch1_digest: [48]u8 = ---
	hash.update(&s.transcript, ch.msg)
	hash.final(&s.transcript, ch1_digest[:s.hash_len], true)
	hash.init(&s.transcript, s.hash_algo)
	mh: [4 + 48]u8 = ---
	mh[0] = 254
	mh[1] = u8(s.hash_len >> 16)
	mh[2] = u8(s.hash_len >> 8)
	mh[3] = u8(s.hash_len)
	copy(mh[4:4 + s.hash_len], ch1_digest[:s.hash_len])
	hash.update(&s.transcript, mh[:4 + s.hash_len])
	hash.update(&s.transcript, msg[:mn])
	return write_plain_record(out_record, 22, msg[:mn]), true
}

server_derive_handshake_keys :: proc(s: ^Bench_Server, shared: []u8, transcript: []u8) {
	hl := s.hash_len
	zeros: [48]u8 = {}
	early: [48]u8 = ---
	hkdf.extract(s.hash_algo, zeros[:hl], zeros[:hl], early[:hl])
	advance_secret(s.hash_algo, early[:hl], shared, s.handshake_secret[:hl])
	hkdf_label(s.hash_algo, s.handshake_secret[:hl], "s hs traffic", transcript, s.server_hs_secret[:hl])
	derive_key_iv(s.hash_algo, s.aead_algo, s.server_hs_secret[:hl], s.tx_key[:s.key_len], s.tx_iv[:])
}

server_build_flight :: proc(s: ^Bench_Server, out_record: []u8) -> (written: int, ok: bool) {
	flight: [2048]u8 = ---
	o := Out{buf = flight[:]}
	ee: [6]u8 = {8, 0, 0, 2, 0, 0}
	if !wr_bytes(&o, ee[:]) { return 0, false }
	hash.update(&s.transcript, ee[:])
	start := o.n
	if !wr_u8(&o, 11) || !wr_u24(&o, 0) || !wr_u8(&o, 0) || !wr_u24(&o, 0) { return 0, false }
	list_start := o.n
	if !wr_u24(&o, len(s.cert)) || !wr_bytes(&o, s.cert) || !wr_u16(&o, 0) { return 0, false }
	set_u24_at(flight[:], start + 5, o.n - list_start)
	set_u24_at(flight[:], start + 1, o.n - (start + 4))
	hash.update(&s.transcript, flight[start:o.n])
	digest: [48]u8 = ---
	hash.final(&s.transcript, digest[:s.hash_len], true)
	content: [64 + len(SERVER_VERIFY_CONTEXT) + 1 + 48]u8 = ---
	for i in 0 ..< 64 {
		content[i] = 0x20
	}
	ctx := transmute([]u8)string(SERVER_VERIFY_CONTEXT)
	cn := 64
	copy(content[cn:], ctx)
	cn += len(ctx)
	content[cn] = 0
	cn += 1
	copy(content[cn:], digest[:s.hash_len])
	cn += s.hash_len
	sig: [64]u8 = ---
	ed25519.sign(&s.ed_priv, content[:cn], sig[:])
	start = o.n
	if !wr_u8(&o, 15) || !wr_u24(&o, 0) || !wr_u16(&o, SIG_ED25519) || !wr_u16(&o, 64) || !wr_bytes(&o, sig[:]) { return 0, false }
	set_u24_at(flight[:], start + 1, o.n - (start + 4))
	hash.update(&s.transcript, flight[start:o.n])
	digest2: [48]u8 = ---
	hash.final(&s.transcript, digest2[:s.hash_len], true)
	verify: [48]u8 = ---
	finished_mac(s.hash_algo, s.server_hs_secret[:s.hash_len], digest2[:s.hash_len], verify[:s.hash_len])
	start = o.n
	if !wr_u8(&o, 20) || !wr_u24(&o, s.hash_len) || !wr_bytes(&o, verify[:s.hash_len]) { return 0, false }
	hash.update(&s.transcript, flight[start:o.n])
	app_digest: [48]u8 = ---
	hash.final(&s.transcript, app_digest[:s.hash_len], true)
	zeros: [48]u8 = {}
	master: [48]u8 = ---
	advance_secret(s.hash_algo, s.handshake_secret[:s.hash_len], zeros[:s.hash_len], master[:s.hash_len])
	app_secret: [48]u8 = ---
	hkdf_label(s.hash_algo, master[:s.hash_len], "s ap traffic", app_digest[:s.hash_len], app_secret[:s.hash_len])
	derive_key_iv(s.hash_algo, s.aead_algo, app_secret[:s.hash_len], s.app_key[:s.key_len], s.app_iv[:])
	rn := seal_record_raw(s.aead_algo, s.tx_key[:s.key_len], s.tx_iv, 0, 22, flight[:o.n], out_record)
	return rn, true
}

server_finish :: proc(
	s: ^Bench_Server,
	client_pub: []u8,
	group: u16,
	out_record: []u8,
) -> (need_ch2: bool, written: int, ok: bool) {
	curve := group == GROUP_X25519 ? ecdh.Curve.X25519 : ecdh.Curve.SECP256R1
	srv_key: ecdh.Private_Key = {}
	defer ecdh.private_key_clear(&srv_key)
	if !ecdh.private_key_generate(&srv_key, curve) { return false, 0, false }
	pub_len := ecdh.PUBLIC_KEY_SIZES[curve]
	spub: [65]u8 = ---
	ecdh.private_key_public_bytes(&srv_key, spub[:pub_len])
	peer: ecdh.Public_Key = {}
	if !ecdh.public_key_set_bytes(&peer, curve, client_pub) { return false, 0, false }
	shared: [64]u8 = ---
	defer crypto.zero_explicit(&shared, size_of(shared))
	ss_len := ecdh.SHARED_SECRET_SIZES[curve]
	if !ecdh.ecdh(&srv_key, &peer, shared[:ss_len]) { return false, 0, false }
	sh_msg: [256]u8 = ---
	sh_len, sh_ok := write_server_hello_msg(sh_msg[:], s.session_id[:s.sid_len], s.suite, group, spub[:pub_len], false)
	if !sh_ok { return false, 0, false }
	sh_rec_n := write_plain_record(out_record, 22, sh_msg[:sh_len])
	hash.update(&s.transcript, sh_msg[:sh_len])
	transcript: [48]u8 = ---
	hash.final(&s.transcript, transcript[:s.hash_len], true)
	server_derive_handshake_keys(s, shared[:ss_len], transcript[:s.hash_len])
	rn, rok := server_build_flight(s, out_record[sh_rec_n:])
	if !rok { return false, 0, false }
	return false, sh_rec_n + rn, true
}

server_start :: proc(
	s: ^Bench_Server,
	ch1_msg: []u8,
	group: ecdh.Curve,
	out_record: []u8,
) -> (need_ch2: bool, written: int, ok: bool) {
	ch, ch_ok := parse_client_hello(ch1_msg)
	if !ch_ok { return false, 0, false }
	if group == .SECP256R1 {
		rn, rok := server_request_hrr(s, &ch, out_record)
		return true, rn, rok
	}
	copy(s.session_id[:], ch.session_id)
	s.sid_len = len(ch.session_id)
	hash.init(&s.transcript, s.hash_algo)
	hash.update(&s.transcript, ch.msg)
	if ch.keyshare_group != GROUP_X25519 { return false, 0, false }
	_, n, wok := server_finish(s, ch.keyshare, GROUP_X25519, out_record)
	return false, n, wok
}

server_continue_hrr :: proc(s: ^Bench_Server, ch2_msg: []u8, out_record: []u8) -> (written: int, ok: bool) {
	ch, ch_ok := parse_client_hello(ch2_msg)
	if !ch_ok || ch.keyshare_group != GROUP_P256 { return 0, false }
	hash.update(&s.transcript, ch.msg)
	_, rn, rok := server_finish(s, ch.keyshare, GROUP_P256, out_record)
	return rn, rok
}

connect_client :: proc(c: ^tls.Client, s: ^Bench_Server, group: ecdh.Curve, send_buf, recv_buf: []u8) -> bool {
	cfg := tls.Client_Config{server_name = "localhost", insecure_skip_verify = true}
	if tls.client_init(c, cfg) != .None { return false }
	wn, err := tls.client_start_handshake(c, send_buf)
	if err != .None || wn <= RECORD_HEADER || send_buf[0] != 22 { return false }
	need_ch2, rn, ok := server_start(s, send_buf[RECORD_HEADER:wn], group, recv_buf)
	if !ok || need_ch2 != (group == .SECP256R1) { return false }
	if need_ch2 {
		consumed, out_n, ev, ferr := tls.client_feed(c, recv_buf[:rn], send_buf)
		if ferr != .None || consumed != rn || ev.kind != .Need_Flush || out_n <= RECORD_HEADER { return false }
		rn2, rok2 := server_continue_hrr(s, send_buf[RECORD_HEADER:out_n], recv_buf)
		if !rok2 { return false }
		consumed2, _, ev2, ferr2 := tls.client_feed(c, recv_buf[:rn2], send_buf)
		if ferr2 != .None || consumed2 != rn2 || ev2.kind != .Handshake_Complete { return false }
	} else {
		consumed, _, ev, ferr := tls.client_feed(c, recv_buf[:rn], send_buf)
		if ferr != .None || consumed != rn || ev.kind != .Handshake_Complete { return false }
	}
	return tls.client_state(c) == .Connected
}

bench_handshake :: proc(template: ^Bench_Server, suite: tls.Cipher_Suite, group: ecdh.Curve, iters: int) -> Handshake_Row {
	row := Handshake_Row{mode = group == .X25519 ? "X25519" : "P-256 HRR", iters = iters}
	send_buf := make([]u8, tls.MAX_CIPHERTEXT_RECORD, context.allocator)
	defer delete(send_buf)
	recv_buf := make([]u8, tls.MAX_CIPHERTEXT_RECORD, context.allocator)
	defer delete(recv_buf)
	client: tls.Client
	srv: Bench_Server
	for _ in 0 ..< HS_WARMUP {
		srv = template^
		if !connect_client(&client, &srv, group, send_buf, recv_buf) { return row }
	}
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for _ in 0 ..< iters {
		srv = template^
		if !connect_client(&client, &srv, group, send_buf, recv_buf) { return row }
	}
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	row.wall_ms = wall * 1000.0 / f64(iters)
	row.cpu_ms = (self_cpu_seconds() - cpu0) * 1000.0 / f64(iters)
	row.peak_kib = current_peak_rss_kb()
	row.ok = wall > 0
	return row
}

bench_encrypt :: proc(template: ^Bench_Server, plaintext: []u8) -> (cpu_ms, mbs: f64, peak_kib: int, ok: bool) {
	send_buf := make([]u8, tls.MAX_CIPHERTEXT_RECORD, context.allocator)
	defer delete(send_buf)
	recv_buf := make([]u8, tls.MAX_CIPHERTEXT_RECORD, context.allocator)
	defer delete(recv_buf)
	out := make([]u8, tls.MAX_CIPHERTEXT_RECORD, context.allocator)
	defer delete(out)
	client: tls.Client
	srv := template^
	if !connect_client(&client, &srv, .X25519, send_buf, recv_buf) { return 0, 0, 0, false }
	for _ in 0 ..< 16 {
		if _, err := tls.client_encrypt(&client, out, plaintext); err != .None { return 0, 0, 0, false }
	}
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for _ in 0 ..< ENC_RECORDS {
		n, err := tls.client_encrypt(&client, out, plaintext)
		if err != .None || n != MAX_RECORD { return 0, 0, 0, false }
	}
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	cpu_ms = (self_cpu_seconds() - cpu0) * 1000.0
	mbs = f64(len(plaintext)) * f64(ENC_RECORDS) / wall / 1.0e6
	peak_kib = current_peak_rss_kb()
	return cpu_ms, mbs, peak_kib, wall > 0
}

feed_decrypt_batch :: proc(client: ^tls.Client, batch: []u8, rec_len, count: int, send_buf: []u8) -> bool {
	for j in 0 ..< count {
		rec := batch[j * rec_len:(j + 1) * rec_len]
		consumed, out_n, ev, ferr := tls.client_feed(client, rec, send_buf)
		if ferr != .None || consumed != rec_len || out_n != 0 ||
		   ev.kind != .Application_Data || len(ev.data) != PLAINTEXT_RECORD {
			return false
		}
	}
	return true
}

bench_decrypt :: proc(template: ^Bench_Server, plaintext, batch: []u8) -> (cpu_ms, mbs: f64, peak_kib: int, ok: bool) {
	rec_len := RECORD_HEADER + len(plaintext) + 1 + AEAD_TAG
	send_buf := make([]u8, tls.MAX_CIPHERTEXT_RECORD, context.allocator)
	defer delete(send_buf)
	recv_buf := make([]u8, tls.MAX_CIPHERTEXT_RECORD, context.allocator)
	defer delete(recv_buf)
	client: tls.Client
	srv: Bench_Server
	wall_total := 0.0
	cpu_total := 0.0
	for pass in 0 ..< DEC_PASSES {
		srv = template^
		if !connect_client(&client, &srv, .X25519, send_buf, recv_buf) { return 0, 0, 0, false }
		for j in 0 ..< DEC_BATCH_RECORDS {
			rec := batch[j * rec_len:(j + 1) * rec_len]
			_ = seal_record_raw(srv.aead_algo, srv.app_key[:srv.key_len], srv.app_iv, u64(j), 23, plaintext, rec)
		}
		if pass == 0 {
			if !feed_decrypt_batch(&client, batch, rec_len, DEC_BATCH_RECORDS, send_buf) { return 0, 0, 0, false }
			continue
		}
		if pass == 1 {
			reset_peak_rss()
		}
		cpu0 := self_cpu_seconds()
		sw := time.tick_now()
		if !feed_decrypt_batch(&client, batch, rec_len, DEC_BATCH_RECORDS, send_buf) { return 0, 0, 0, false }
		wall_total += time.duration_seconds(time.tick_diff(sw, time.tick_now()))
		cpu_total += self_cpu_seconds() - cpu0
	}
	measured := f64(DEC_BATCH_RECORDS) * f64(len(plaintext)) * f64(DEC_PASSES - 1)
	cpu_ms = cpu_total * 1000.0
	mbs = measured / wall_total / 1.0e6
	peak_kib = current_peak_rss_kb()
	return cpu_ms, mbs, peak_kib, wall_total > 0
}

bench_aead :: proc(template: ^Bench_Server, suite: tls.Cipher_Suite, name: string, plaintext, batch: []u8) -> Aead_Row {
	row := Aead_Row{suite = name}
	enc_cpu, enc_mbs, enc_peak, enc_ok := bench_encrypt(template, plaintext)
	row.enc_cpu_ms, row.enc_mbs, row.peak_kib, row.ok = enc_cpu, enc_mbs, enc_peak, enc_ok
	if !row.ok { return row }
	dec_cpu, dec_mbs, dec_peak, dec_ok := bench_decrypt(template, plaintext, batch)
	if !dec_ok {
		row.ok = false
		return row
	}
	row.dec_cpu_ms = dec_cpu
	row.dec_mbs = dec_mbs
	row.peak_kib = max(row.peak_kib, dec_peak)
	return row
}

current_peak_rss_kb :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil || len(data) == 0 { return 0 }
		defer delete(data)
		for i := 0; i + 6 <= len(data); i += 1 {
			if data[i] == 'V' && data[i + 1] == 'm' && data[i + 2] == 'H' &&
			   data[i + 3] == 'W' && data[i + 4] == 'M' && data[i + 5] == ':' {
				k := i + 6
				for k < len(data) && (data[k] == ' ' || data[k] == '\t') { k += 1 }
				v := 0
				for k < len(data) && data[k] >= '0' && data[k] <= '9' {
					v = v * 10 + int(data[k] - '0')
					k += 1
				}
				return v
			}
		}
		return 0
	} else {
		return 0
	}
}

reset_peak_rss :: proc() {
	when ODIN_OS == .Linux {
		_ = os.write_entire_file("/proc/self/clear_refs", []u8{'5', '\n'})
	}
}

main :: proc() {
	cert, cerr := hex.decode(transmute([]u8)string(ED_CERT_HEX), context.allocator)
	if cerr != nil {
		fmt.eprintln("cert hex decode failed")
		os.exit(1)
	}
	defer delete(cert)
	seed, serr := hex.decode(transmute([]u8)string(ED_SEED_HEX), context.allocator)
	if serr != nil {
		fmt.eprintln("seed hex decode failed")
		os.exit(1)
	}
	defer delete(seed)
	plaintext := make([]u8, PLAINTEXT_RECORD, context.allocator)
	defer delete(plaintext)
	for i in 0 ..< len(plaintext) {
		plaintext[i] = u8((i * 131 + 17) & 0xff)
	}
	rec_len := RECORD_HEADER + len(plaintext) + 1 + AEAD_TAG
	batch := make([]u8, DEC_BATCH_RECORDS * rec_len, context.allocator)
	defer delete(batch)
	suites := [3]struct {
		suite: tls.Cipher_Suite,
		name:  string,
	}{
		{tls.Cipher_Suite.TLS_AES_128_GCM_SHA256, "TLS_AES_128_GCM_SHA256"},
		{tls.Cipher_Suite.TLS_AES_256_GCM_SHA384, "TLS_AES_256_GCM_SHA384"},
		{tls.Cipher_Suite.TLS_CHACHA20_POLY1305_SHA256, "TLS_CHACHA20_POLY1305_SHA256"},
	}
	fmt.println("tls benchmark: odin -o:speed, in-place AEAD 16 KiB records and in-memory TLS 1.3 handshakes")
	fmt.println("AEAD record throughput (16 KiB payload, encrypt via client_encrypt, decrypt via client_feed)")
	fmt.println("Suite                        Enc CPU ms   Enc MB/s   Dec CPU ms   Dec MB/s   VmHWM KiB")
	fmt.println("----------------------------  -----------  ---------  -----------  ---------  ---------")
	all_ok := true
	for item in suites {
		template: Bench_Server
		if !server_init(&template, item.suite, cert, seed) {
			fmt.eprintln("server init failed:", item.name)
			os.exit(1)
		}
		row := bench_aead(&template, item.suite, item.name, plaintext, batch)
		if !row.ok {
			all_ok = false
		}
		fmt.printfln(
			"%-30s  %11.2f  %9.1f  %11.2f  %9.1f  %9d",
			row.suite, row.enc_cpu_ms, row.enc_mbs, row.dec_cpu_ms, row.dec_mbs, row.peak_kib,
		)
	}
	hs_suite := tls.Cipher_Suite.TLS_AES_128_GCM_SHA256
	hs_template: Bench_Server
	if !server_init(&hs_template, hs_suite, cert, seed) {
		fmt.eprintln("server init failed for handshake")
		os.exit(1)
	}
	fmt.println("")
	fmt.println("Full in-memory TLS 1.3 handshake (client + Ed25519 responder, TLS_AES_128_GCM_SHA256)")
	fmt.println("Mode            Wall ms/hs   CPU ms/hs   Iterations  VmHWM KiB")
	fmt.println("--------------  -----------  ----------  -----------  ---------")
	for group in ([2]ecdh.Curve{.X25519, .SECP256R1}) {
		row := bench_handshake(&hs_template, hs_suite, group, HS_ITERS)
		if !row.ok {
			all_ok = false
		}
		fmt.printfln("%-14s  %11.3f  %10.3f  %10d  %9d", row.mode, row.wall_ms, row.cpu_ms, row.iters, row.peak_kib)
	}
	peak := current_peak_rss_kb()
	fmt.printfln("Overall peak RSS (VmHWM): %d KiB (%.2f MiB)", peak, f64(peak) / 1024.0)
	if !all_ok {
		fmt.eprintln("one or more TLS benchmark scenarios failed")
		os.exit(1)
	}
}
