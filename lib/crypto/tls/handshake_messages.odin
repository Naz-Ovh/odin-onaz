package onaz_tls

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/cert_store"
import "core:crypto/ecdh"
import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:crypto/rsa"
import "core:crypto/x509"
import "core:time"

// handle_server_hello completes the key exchange and installs handshake keys.
handle_server_hello :: proc(c: ^Client, msg: []u8, hdr: Server_Hello_Header) -> Error {
	r: Reader
	reader_init(&r, hdr.exts)
	got_version := false
	got_keyshare := false
	group: u16 = 0
	key_bytes: []u8 = nil
	for reader_remaining(&r) > 0 {
		typ, data, ok := next_ext(&r)
		if !ok {
			return .Protocol_Violation
		}
		switch typ {
		case ext_supported_versions:
			if got_version || len(data) != 2 {
				return .Protocol_Violation
			}
			got_version = true
			if get_u16(data) != TLS13_VERSION {
				return .Unsupported_Version
			}
		case ext_key_share:
			if got_keyshare || len(data) < 4 {
				return .Protocol_Violation
			}
			got_keyshare = true
			group = get_u16(data)
			klen := int(get_u16(data[2:4]))
			if klen != len(data) - 4 {
				return .Protocol_Violation
			}
			key_bytes = data[4:]
		case:
			return .Protocol_Violation
		}
	}
	if !got_version || !got_keyshare {
		return .Protocol_Violation
	}
	hash_algo, aead_algo, hok := suite_params(hdr.suite)
	if !hok {
		return .Unsupported_Cipher
	}
	curve: ecdh.Curve
	switch group {
	case group_x25519:
		if !c.has_x25519 {
			return .Protocol_Violation
		}
		curve = .X25519
	case group_secp256r1:
		if !c.has_p256 {
			return .Protocol_Violation
		}
		curve = .SECP256R1
	case:
		return .Unsupported_Group
	}
	pub: ecdh.Public_Key = {}
	if !ecdh.public_key_set_bytes(&pub, curve, key_bytes) {
		return .Handshake_Failed
	}
	shared: [64]u8 = ---
	defer crypto.zero_explicit(&shared, size_of(shared))
	ss_len := ecdh.SHARED_SECRET_SIZES[curve]
	if group == group_x25519 {
		if !ecdh.ecdh(&c.x25519_priv, &pub, shared[:ss_len]) {
			return .Handshake_Failed
		}
	} else {
		if !ecdh.ecdh(&c.p256_priv, &pub, shared[:ss_len]) {
			return .Handshake_Failed
		}
	}
	ecdh.private_key_clear(&c.x25519_priv)
	ecdh.private_key_clear(&c.p256_priv)
	c.has_x25519 = false
	c.has_p256 = false
	c.suite = hdr.suite
	c.hash_algo = hash_algo
	c.aead_algo = aead_algo
	c.hash_len = hash.DIGEST_SIZES[hash_algo]
	c.key_len = aead.KEY_SIZES[aead_algo]
	if !c.hrr_done {
		if hash_algo == .SHA256 {
			hash.clone(&c.transcript, &c.ch_hash256)
		} else {
			hash.clone(&c.transcript, &c.ch_hash384)
		}
		hash.update(&c.transcript, msg)
		hash.reset(&c.ch_hash256)
		hash.reset(&c.ch_hash384)
	} else {
		hash.update(&c.transcript, msg)
	}
	early: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&early, size_of(early))
	hs_secret: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&hs_secret, size_of(hs_secret))
	transcript_hash: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&transcript_hash, size_of(transcript_hash))
	if err := key_schedule_extract_early(hash_algo, early[:c.hash_len]); err != .None {
		return err
	}
	if err := key_schedule_advance(hash_algo, early[:c.hash_len], shared[:ss_len], hs_secret[:c.hash_len]); err != .None {
		return err
	}
	copy(c.handshake_secret[:c.hash_len], hs_secret[:c.hash_len])
	hash.final(&c.transcript, transcript_hash[:c.hash_len], true)
	if err := key_schedule_traffic_secret(
		hash_algo, c.handshake_secret[:c.hash_len], "c hs traffic",
		transcript_hash[:c.hash_len], c.client_hs_secret[:c.hash_len],
	); err != .None {
		return err
	}
	if err := key_schedule_traffic_secret(
		hash_algo, c.handshake_secret[:c.hash_len], "s hs traffic",
		transcript_hash[:c.hash_len], c.server_hs_secret[:c.hash_len],
	); err != .None {
		return err
	}
	if err := record_init_keys(c, true, c.client_hs_secret[:c.hash_len]); err != .None {
		return err
	}
	if err := record_init_keys(c, false, c.server_hs_secret[:c.hash_len]); err != .None {
		return err
	}
	c.state = .Wait_Encrypted_Extensions
	return .None
}

// handle_certificate_request parses CertificateRequest and saves its context.
handle_certificate_request :: proc(c: ^Client, msg: []u8) -> Error {
	r: Reader
	reader_init(&r, msg[4:])
	ctx_len, cok := reader_u8(&r)
	if !cok {
		return .Protocol_Violation
	}
	ctx, ctxok := reader_bytes(&r, int(ctx_len))
	if !ctxok {
		return .Protocol_Violation
	}
	ext_len, eok := reader_u16(&r)
	if !eok {
		return .Protocol_Violation
	}
	exts, xok := reader_bytes(&r, int(ext_len))
	if !xok || reader_remaining(&r) != 0 {
		return .Protocol_Violation
	}
	er: Reader
	reader_init(&er, exts)
	got_sig_algs := false
	for reader_remaining(&er) > 0 {
		typ, data, ok := next_ext(&er)
		if !ok {
			return .Protocol_Violation
		}
		if typ == ext_signature_algorithms {
			if got_sig_algs || len(data) < 4 {
				return .Protocol_Violation
			}
			got_sig_algs = true
			list_len := int(get_u16(data))
			if list_len != len(data) - 2 || list_len % 2 != 0 {
				return .Protocol_Violation
			}
		}
	}
	if !got_sig_algs {
		return .Protocol_Violation
	}
	copy(c.cert_req_ctx[:], ctx)
	c.cert_req_ctx_len = len(ctx)
	c.got_cert_request = true
	return .None
}

// copy_leaf_pub saves the leaf public key for CertificateVerify.
copy_leaf_pub :: proc(c: ^Client, cert: ^x509.Certificate) -> bool {
	c.leaf = {}
	c.leaf.alg = cert.public_key_algorithm
	switch cert.public_key_algorithm {
	case .RSA:
		if len(cert.rsa_n) == 0 || len(cert.rsa_n) > MAX_RSA_N ||
		   len(cert.rsa_e) == 0 || len(cert.rsa_e) > MAX_RSA_E {
			return false
		}
		copy(c.leaf.rsa_n[:], cert.rsa_n)
		c.leaf.rsa_n_len = len(cert.rsa_n)
		copy(c.leaf.rsa_e[:], cert.rsa_e)
		c.leaf.rsa_e_len = len(cert.rsa_e)
	case .ECDSA_P256, .ECDSA_P384:
		if len(cert.ec_point) == 0 || len(cert.ec_point) > MAX_EC_POINT {
			return false
		}
		copy(c.leaf.ec_point[:], cert.ec_point)
		c.leaf.ec_len = len(cert.ec_point)
	case .Ed25519:
		if len(cert.ec_point) != 32 {
			return false
		}
		copy(c.leaf.ec_point[:], cert.ec_point)
		c.leaf.ec_len = len(cert.ec_point)
	case .Unknown, .ECDSA_P521:
		return false
	}
	return true
}

// verify_cert_chain verifies certs with the callback or the system trust store.
verify_cert_chain :: proc(c: ^Client, certs: [][]u8) -> Error {
	if c.cfg.insecure_skip_verify {
		cert, xerr := x509.parse(certs[0], context.allocator)
		if xerr != .None {
			return .Certificate_Verify_Failed
		}
		defer x509.destroy(&cert)
		if !copy_leaf_pub(c, &cert) {
			return .Certificate_Verify_Failed
		}
		return .None
	}
	if c.cfg.verify_cert != nil {
		cert, xerr := x509.parse(certs[0], context.allocator)
		if xerr != .None {
			return .Certificate_Verify_Failed
		}
		defer x509.destroy(&cert)
		if !copy_leaf_pub(c, &cert) {
			return .Certificate_Verify_Failed
		}
		if !c.cfg.verify_cert(certs, c.cfg.server_name, c.cfg.verify_user_data) {
			return .Certificate_Verify_Failed
		}
		return .None
	}
	parsed: [MAX_CERTIFICATES]x509.Certificate = {}
	count := 0
	defer {
		for i in 0 ..< count {
			x509.destroy(&parsed[i])
		}
	}
	for i in 0 ..< len(certs) {
		cert, xerr := x509.parse(certs[i], context.allocator)
		if xerr != .None {
			return .Certificate_Verify_Failed
		}
		parsed[count] = cert
		count += 1
	}
	if !copy_leaf_pub(c, &parsed[0]) {
		return .Certificate_Verify_Failed
	}
	inters: [MAX_CERTIFICATES]^x509.Certificate = ---
	for i in 1 ..< count {
		inters[i - 1] = &parsed[i]
	}
	verr := cert_store.verify(nil, &parsed[0], inters[:count - 1], c.cfg.server_name, time.now(), context.allocator)
	if verr != nil {
		return .Certificate_Verify_Failed
	}
	return .None
}

// handle_certificate parses the server Certificate message and verifies the chain.
handle_certificate :: proc(c: ^Client, msg: []u8) -> Error {
	r: Reader
	reader_init(&r, msg[4:])
	ctx_len, cok := reader_u8(&r)
	if !cok {
		return .Protocol_Violation
	}
	ctx, ctxok := reader_bytes(&r, int(ctx_len))
	if !ctxok {
		return .Protocol_Violation
	}
	if len(ctx) != 0 {
		return .Protocol_Violation
	}
	list_len, lok := reader_u24(&r)
	if !lok {
		return .Protocol_Violation
	}
	list, listok := reader_bytes(&r, list_len)
	if !listok || reader_remaining(&r) != 0 {
		return .Protocol_Violation
	}
	certs: [MAX_CERTIFICATES][]u8 = ---
	count := 0
	lr: Reader
	reader_init(&lr, list)
	for reader_remaining(&lr) > 0 {
		clen, clok := reader_u24(&lr)
		if !clok || clen == 0 {
			return .Protocol_Violation
		}
		der, derok := reader_bytes(&lr, clen)
		if !derok {
			return .Protocol_Violation
		}
		ext_len, eok := reader_u16(&lr)
		if !eok {
			return .Protocol_Violation
		}
		if _, exok := reader_bytes(&lr, int(ext_len)); !exok {
			return .Protocol_Violation
		}
		if count >= MAX_CERTIFICATES {
			return .Protocol_Violation
		}
		certs[count] = der
		count += 1
	}
	if count == 0 {
		return .Handshake_Failed
	}
	return verify_cert_chain(c, certs[:count])
}

// verify_certificate_verify checks the CertificateVerify signature.
verify_certificate_verify :: proc(c: ^Client, msg: []u8) -> Error {
	r: Reader
	reader_init(&r, msg[4:])
	scheme, sok := reader_u16(&r)
	if !sok {
		return .Protocol_Violation
	}
	sig_len, slok := reader_u16(&r)
	if !slok {
		return .Protocol_Violation
	}
	sig, sigok := reader_bytes(&r, int(sig_len))
	if !sigok || reader_remaining(&r) != 0 {
		return .Protocol_Violation
	}
	hash_algo := hash.Algorithm.Invalid
	key_kind: enum {Invalid, Ed, Ecdsa_P256, Ecdsa_P384, Rsa_Pss}
	switch scheme {
	case sig_ed25519:
		key_kind = .Ed
	case sig_ecdsa_p256_sha256:
		key_kind = .Ecdsa_P256
		hash_algo = .SHA256
	case sig_ecdsa_p384_sha384:
		key_kind = .Ecdsa_P384
		hash_algo = .SHA384
	case sig_rsa_pss_rsae_sha256:
		key_kind = .Rsa_Pss
		hash_algo = .SHA256
	case sig_rsa_pss_rsae_sha384:
		key_kind = .Rsa_Pss
		hash_algo = .SHA384
	case sig_rsa_pss_rsae_sha512:
		key_kind = .Rsa_Pss
		hash_algo = .SHA512
	case:
		return .Unsupported_Signature
	}
	digest: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&digest, size_of(digest))
	hash.final(&c.transcript, digest[:c.hash_len], true)
	content: [64 + len(SERVER_VERIFY_CONTEXT) + 1 + MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&content, size_of(content))
	for i in 0 ..< 64 {
		content[i] = 0x20
	}
	n := 64
	ctx_bytes := transmute([]u8)string(SERVER_VERIFY_CONTEXT)
	copy(content[n:], ctx_bytes)
	n += len(ctx_bytes)
	content[n] = 0
	n += 1
	copy(content[n:], digest[:c.hash_len])
	n += c.hash_len
	ok := false
	switch key_kind {
	case .Invalid:
		return .Unsupported_Signature
	case .Ed:
		if c.leaf.alg != .Ed25519 {
			return .Certificate_Verify_Failed
		}
		pk: ed25519.Public_Key = {}
		defer ed25519.public_key_clear(&pk)
		if !ed25519.public_key_set_bytes(&pk, c.leaf.ec_point[:c.leaf.ec_len]) {
			return .Certificate_Verify_Failed
		}
		ok = ed25519.verify(&pk, content[:n], sig)
	case .Ecdsa_P256, .Ecdsa_P384:
		want_alg := key_kind == .Ecdsa_P256 ? x509.Public_Key_Algorithm.ECDSA_P256 : x509.Public_Key_Algorithm.ECDSA_P384
		curve := key_kind == .Ecdsa_P256 ? ecdsa.Curve.SECP256R1 : ecdsa.Curve.SECP384R1
		if c.leaf.alg != want_alg {
			return .Certificate_Verify_Failed
		}
		pk: ecdsa.Public_Key = {}
		defer ecdsa.public_key_clear(&pk)
		if !ecdsa.public_key_set_bytes(&pk, curve, c.leaf.ec_point[:c.leaf.ec_len]) {
			return .Certificate_Verify_Failed
		}
		ok = ecdsa.verify_asn1(&pk, hash_algo, content[:n], sig)
	case .Rsa_Pss:
		if c.leaf.alg != .RSA {
			return .Certificate_Verify_Failed
		}
		pk: rsa.Public_Key = {}
		defer rsa.public_key_clear(&pk)
		if !rsa.public_key_set_bytes(&pk, c.leaf.rsa_n[:c.leaf.rsa_n_len], c.leaf.rsa_e[:c.leaf.rsa_e_len]) {
			return .Certificate_Verify_Failed
		}
		salt_len := hash.DIGEST_SIZES[hash_algo]
		ok = rsa.verify_pss(&pk, hash_algo, salt_len, content[:n], sig)
	}
	if !ok {
		return .Certificate_Verify_Failed
	}
	return .None
}

// finish_server_handshake verifies server Finished, sends the client flight and switches keys.
finish_server_handshake :: proc(c: ^Client, msg: []u8, fs: ^Feed_State) -> Error {
	if len(msg) - 4 != c.hash_len {
		return .Handshake_Failed
	}
	hash_len := c.hash_len
	digest: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&digest, size_of(digest))
	hash.final(&c.transcript, digest[:hash_len], true)
	expected: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&expected, size_of(expected))
	if err := key_schedule_finished_mac(
		c.hash_algo, c.server_hs_secret[:hash_len], digest[:hash_len], expected[:hash_len],
	); err != .None {
		return err
	}
	if crypto.compare_constant_time(expected[:hash_len], msg[4:]) != 1 {
		return .Handshake_Failed
	}
	cert_rec_len := 0
	if c.got_cert_request {
		cert_msg_len := 8 + c.cert_req_ctx_len
		cert_rec_len = RECORD_HEADER_LEN + cert_msg_len + 1 + AEAD_TAG_LEN
	}
	fin_msg_len := 4 + hash_len
	fin_rec_len := RECORD_HEADER_LEN + fin_msg_len + 1 + AEAD_TAG_LEN
	need := 6 + cert_rec_len + fin_rec_len
	if len(fs.send_buf) < need {
		return .Output_Too_Small
	}
	hash.update(&c.transcript, msg)
	transcript_hash: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&transcript_hash, size_of(transcript_hash))
	hash.final(&c.transcript, transcript_hash[:hash_len], true)
	zeros: [MAX_HASH_LEN]u8 = {}
	if err := key_schedule_advance(
		c.hash_algo, c.handshake_secret[:hash_len], zeros[:hash_len], c.master_secret[:hash_len],
	); err != .None {
		return err
	}
	if err := key_schedule_traffic_secret(
		c.hash_algo, c.master_secret[:hash_len], "c ap traffic",
		transcript_hash[:hash_len], c.client_app_secret[:hash_len],
	); err != .None {
		return err
	}
	if err := key_schedule_traffic_secret(
		c.hash_algo, c.master_secret[:hash_len], "s ap traffic",
		transcript_hash[:hash_len], c.server_app_secret[:hash_len],
	); err != .None {
		return err
	}
	if err := key_schedule_traffic_secret(
		c.hash_algo, c.master_secret[:hash_len], "exp master",
		transcript_hash[:hash_len], c.exporter_master[:hash_len],
	); err != .None {
		return err
	}
	verify_data: [MAX_HASH_LEN]u8 = ---
	defer crypto.zero_explicit(&verify_data, size_of(verify_data))
	if err := key_schedule_finished_mac(
		c.hash_algo, c.client_hs_secret[:hash_len], transcript_hash[:hash_len], verify_data[:hash_len],
	); err != .None {
		return err
	}
	out_pos := 0
	if _, cerr := record_write_ccs(fs.send_buf[out_pos:]); cerr != .None {
		return cerr
	}
	out_pos += 6
	if c.got_cert_request {
		cert_msg: [8 + 255]u8 = ---
		cert_msg[0] = hs_certificate
		body_len := 4 + c.cert_req_ctx_len
		cert_msg[1] = 0
		cert_msg[2] = 0
		cert_msg[3] = u8(body_len)
		cert_msg[4] = u8(c.cert_req_ctx_len)
		copy(cert_msg[5:5 + c.cert_req_ctx_len], c.cert_req_ctx[:c.cert_req_ctx_len])
		off := 5 + c.cert_req_ctx_len
		cert_msg[off] = 0
		cert_msg[off + 1] = 0
		cert_msg[off + 2] = 0
		cert_len := 8 + c.cert_req_ctx_len
		n, rerr := record_encrypt_inner(c, fs.send_buf[out_pos:], content_handshake, cert_msg[:cert_len])
		if rerr != .None {
			return rerr
		}
		out_pos += n
	}
	fin_msg: [4 + MAX_HASH_LEN]u8 = ---
	fin_msg[0] = hs_finished
	fin_msg[1] = 0
	fin_msg[2] = 0
	fin_msg[3] = u8(hash_len)
	copy(fin_msg[4:4 + hash_len], verify_data[:hash_len])
	fin_len := 4 + hash_len
	n, ferr := record_encrypt_inner(c, fs.send_buf[out_pos:], content_handshake, fin_msg[:fin_len])
	if ferr != .None {
		return ferr
	}
	out_pos += n
	hash.update(&c.transcript, fin_msg[:fin_len])
	if err := record_init_keys(c, false, c.server_app_secret[:hash_len]); err != .None {
		return err
	}
	if err := record_init_keys(c, true, c.client_app_secret[:hash_len]); err != .None {
		return err
	}
	c.state = .Connected
	fs.out_pos = out_pos
	fs.event = Event{kind = .Handshake_Complete}
	fs.stopped = true
	fs.result_err = .None
	return .None
}

// post_handshake_message handles NewSessionTicket and KeyUpdate.
post_handshake_message :: proc(c: ^Client, msg: []u8, fs: ^Feed_State) -> Error {
	switch msg[0] {
	case hs_new_session_ticket:
		return .None
	case hs_key_update:
		if len(msg) != 5 || (msg[4] != 0 && msg[4] != 1) {
			return .Protocol_Violation
		}
		hash_len := c.hash_len
		if err := key_schedule_update_secret(c.hash_algo, c.server_app_secret[:hash_len]); err != .None {
			return err
		}
		if err := record_init_keys(c, false, c.server_app_secret[:hash_len]); err != .None {
			return err
		}
		if msg[4] == 1 {
			ku_msg: [5]u8 = {hs_key_update, 0, 0, 1, 0}
			n, werr := record_encrypt_inner(c, fs.send_buf, content_handshake, ku_msg[:])
			if werr != .None {
				return werr
			}
			if err := key_schedule_update_secret(c.hash_algo, c.client_app_secret[:hash_len]); err != .None {
				return err
			}
			if err := record_init_keys(c, true, c.client_app_secret[:hash_len]); err != .None {
				return err
			}
			fs.out_pos = n
			fs.event = Event{kind = .Need_Flush}
			fs.stopped = true
			fs.result_err = .None
		}
		return .None
	case:
		return .Protocol_Violation
	}
}

