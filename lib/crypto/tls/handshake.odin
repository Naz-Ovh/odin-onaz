package onaz_tls

import "core:bytes"
import "core:crypto"
import "core:crypto/ecdh"
import "core:crypto/hash"

hs_client_hello :: u8(1)
hs_server_hello :: u8(2)
hs_new_session_ticket :: u8(4)
hs_encrypted_extensions :: u8(8)
hs_certificate :: u8(11)
hs_certificate_request :: u8(13)
hs_certificate_verify :: u8(15)
hs_finished :: u8(20)
hs_key_update :: u8(24)
hs_message_hash :: u8(254)

ext_server_name :: u16(0)
ext_supported_groups :: u16(10)
ext_signature_algorithms :: u16(13)
ext_alpn :: u16(16)
ext_supported_versions :: u16(43)
ext_cookie :: u16(44)
ext_key_share :: u16(51)

group_x25519 :: u16(0x001d)
group_secp256r1 :: u16(0x0017)

sig_ecdsa_p256_sha256 :: u16(0x0403)
sig_ecdsa_p384_sha384 :: u16(0x0503)
sig_rsa_pss_rsae_sha256 :: u16(0x0804)
sig_rsa_pss_rsae_sha384 :: u16(0x0805)
sig_rsa_pss_rsae_sha512 :: u16(0x0806)
sig_ed25519 :: u16(0x0807)

SERVER_VERIFY_CONTEXT :: "TLS 1.3, server CertificateVerify"

HELLO_RETRY_RANDOM := [32]u8{
	0xcf, 0x21, 0xad, 0x74, 0xe5, 0x9a, 0x61, 0x11,
	0xbe, 0x1d, 0x8c, 0x02, 0x1e, 0x65, 0xb8, 0x91,
	0xc2, 0xa2, 0x11, 0x16, 0x7a, 0xbb, 0x8c, 0x5e,
	0x07, 0x9e, 0x09, 0xe2, 0xc8, 0xa8, 0x33, 0x9c,
}

FEED_SEND_MIN :: 512

// Feed_State carries the current feed call's output buffer and result.
Feed_State :: struct {
	send_buf:   []u8,
	out_pos:    int,
	event:      Event,
	stopped:    bool,
	result_err: Error,
}

// write_client_hello appends a ClientHello handshake message to dst.
write_client_hello :: proc(
	c:    ^Client,
	dst:  []u8,
	group: u16,
	priv: ^ecdh.Private_Key,
	cookie: []u8,
) -> (written: int, err: Error) {
	w: Writer
	writer_init(&w, dst)
	if !writer_u8(&w, hs_client_hello) || !writer_u24(&w, 0) || !writer_u16(&w, TLS12_VERSION) {
		return 0, .Output_Too_Small
	}
	if !writer_bytes(&w, c.random[:]) || !writer_u8(&w, SESSION_ID_LEN) || !writer_bytes(&w, c.session_id[:]) {
		return 0, .Output_Too_Small
	}
	if !writer_u16(&w, 6) || !writer_u16(&w, 0x1301) || !writer_u16(&w, 0x1302) || !writer_u16(&w, 0x1303) {
		return 0, .Output_Too_Small
	}
	if !writer_u8(&w, 1) || !writer_u8(&w, 0) {
		return 0, .Output_Too_Small
	}
	ext_off := w.len
	if !writer_u16(&w, 0) {
		return 0, .Output_Too_Small
	}
	// supported_versions
	if !writer_u16(&w, ext_supported_versions) || !writer_u16(&w, 3) ||
	   !writer_u8(&w, 2) || !writer_u16(&w, TLS13_VERSION) {
		return 0, .Output_Too_Small
	}
	// server_name
	if len(c.cfg.server_name) > 0 {
		host_len := len(c.cfg.server_name)
		if !writer_u16(&w, ext_server_name) || !writer_u16(&w, u16(5 + host_len)) ||
		   !writer_u16(&w, u16(3 + host_len)) || !writer_u8(&w, 0) || !writer_u16(&w, u16(host_len)) ||
		   !writer_bytes(&w, transmute([]u8)c.cfg.server_name) {
			return 0, .Output_Too_Small
		}
	}
	// signature_algorithms
	if !writer_u16(&w, ext_signature_algorithms) || !writer_u16(&w, 14) ||
	   !writer_u16(&w, 12) ||
	   !writer_u16(&w, sig_ecdsa_p256_sha256) || !writer_u16(&w, sig_ecdsa_p384_sha384) ||
	   !writer_u16(&w, sig_ed25519) || !writer_u16(&w, sig_rsa_pss_rsae_sha256) ||
	   !writer_u16(&w, sig_rsa_pss_rsae_sha384) || !writer_u16(&w, sig_rsa_pss_rsae_sha512) {
		return 0, .Output_Too_Small
	}
	// supported_groups
	if c.cfg.hybrid != nil {
		if !writer_u16(&w, ext_supported_groups) || !writer_u16(&w, 8) ||
		   !writer_u16(&w, 6) || !writer_u16(&w, GROUP_X25519MLKEM768) ||
		   !writer_u16(&w, group_x25519) || !writer_u16(&w, group_secp256r1) {
			return 0, .Output_Too_Small
		}
	} else if !writer_u16(&w, ext_supported_groups) || !writer_u16(&w, 6) ||
	   !writer_u16(&w, 4) || !writer_u16(&w, group_x25519) || !writer_u16(&w, group_secp256r1) {
		return 0, .Output_Too_Small
	}
	// key_share (reuse of the X25519 component is allowed by RFC 9954 Section 3.2;
	// this sends an independent X25519 key instead)
	if kerr := write_client_key_share(&w, c, group, priv); kerr != .None {
		return 0, kerr
	}
	// ALPN
	if len(c.cfg.alpn) > 0 {
		alpn_len := 0
		for p in c.cfg.alpn {
			alpn_len += 1 + len(p)
		}
		if !writer_u16(&w, ext_alpn) || !writer_u16(&w, u16(2 + alpn_len)) ||
		   !writer_u16(&w, u16(alpn_len)) {
			return 0, .Output_Too_Small
		}
		for p in c.cfg.alpn {
			if !writer_u8(&w, u8(len(p))) || !writer_bytes(&w, transmute([]u8)p) {
				return 0, .Output_Too_Small
			}
		}
	}
	// cookie (HelloRetryRequest)
	if len(cookie) > 0 {
		if len(cookie) > 0xfffd {
			return 0, .Invalid_Argument
		}
		if !writer_u16(&w, ext_cookie) || !writer_u16(&w, u16(2 + len(cookie))) ||
		   !writer_u16(&w, u16(len(cookie))) || !writer_bytes(&w, cookie) {
			return 0, .Output_Too_Small
		}
	}
	if !writer_set_u16(&w, ext_off, u16(w.len - (ext_off + 2))) {
		return 0, .Output_Too_Small
	}
	if !writer_set_u24(&w, 1, w.len - 4) {
		return 0, .Output_Too_Small
	}
	return w.len, .None
}

// handshake_start generates keys and writes the initial ClientHello record.
handshake_start :: proc(c: ^Client, out: []u8) -> (written: int, err: Error) {
	if len(out) < RECORD_HEADER_LEN {
		x25519mlkem768_clear(c.cfg.hybrid)
		return 0, .Output_Too_Small
	}
	if !crypto.HAS_RAND_BYTES {
		x25519mlkem768_clear(c.cfg.hybrid)
		return 0, .Handshake_Failed
	}
	crypto.rand_bytes(c.random[:])
	crypto.rand_bytes(c.session_id[:])
	ecdh.private_key_clear(&c.x25519_priv)
	if !ecdh.private_key_generate(&c.x25519_priv, .X25519) {
		x25519mlkem768_clear(c.cfg.hybrid)
		return 0, .Handshake_Failed
	}
	c.has_x25519 = true
	c.negotiated_group = .None
	n, werr := write_client_hello(c, out[RECORD_HEADER_LEN:], group_x25519, &c.x25519_priv, nil)
	if werr != .None {
		ecdh.private_key_clear(&c.x25519_priv)
		c.has_x25519 = false
		x25519mlkem768_clear(c.cfg.hybrid)
		return 0, werr
	}
	if n > MAX_PLAINTEXT_LEN {
		ecdh.private_key_clear(&c.x25519_priv)
		c.has_x25519 = false
		x25519mlkem768_clear(c.cfg.hybrid)
		return 0, .Record_Overflow
	}
	if herr := record_plain_header(out, content_handshake, TLS10_VERSION, n); herr != .None {
		ecdh.private_key_clear(&c.x25519_priv)
		c.has_x25519 = false
		x25519mlkem768_clear(c.cfg.hybrid)
		return 0, herr
	}
	ch := out[RECORD_HEADER_LEN:RECORD_HEADER_LEN + n]
	hash.init(&c.ch_hash256, .SHA256)
	hash.update(&c.ch_hash256, ch)
	hash.init(&c.ch_hash384, .SHA384)
	hash.update(&c.ch_hash384, ch)
	c.hs_len = 0
	c.hrr_done = false
	c.hrr_suite = 0
	c.state = .Wait_Server_Hello
	return RECORD_HEADER_LEN + n, .None
}

// next_ext reads one extension TLV from r.
next_ext :: proc(r: ^Reader) -> (typ: u16, ext_data: []u8, ok: bool) {
	typ, ok = reader_u16(r)
	if !ok {
		return 0, nil, false
	}
	l, lok := reader_u16(r)
	if !lok {
		return 0, nil, false
	}
	dok: bool
	ext_data, dok = reader_bytes(r, int(l))
	if !dok {
		return 0, nil, false
	}
	return typ, ext_data, true
}

// Server_Hello_Header is the parsed common part of ServerHello and HRR.
Server_Hello_Header :: struct {
	random: [RANDOM_LEN]u8,
	suite:  Cipher_Suite,
	exts:   []u8,
}

// parse_sh_header validates the common ServerHello fields.
parse_sh_header :: proc(c: ^Client, body: []u8) -> (hdr: Server_Hello_Header, err: Error) {
	r: Reader
	reader_init(&r, body)
	ver, vok := reader_u16(&r)
	if !vok {
		return {}, .Protocol_Violation
	}
	if ver != TLS12_VERSION {
		return {}, .Unsupported_Version
	}
	rand_bytes, rok := reader_bytes(&r, RANDOM_LEN)
	if !rok {
		return {}, .Protocol_Violation
	}
	copy(hdr.random[:], rand_bytes)
	sid_len, slok := reader_u8(&r)
	if !slok || int(sid_len) != SESSION_ID_LEN {
		return {}, .Protocol_Violation
	}
	sid, sidok := reader_bytes(&r, SESSION_ID_LEN)
	if !sidok || !bytes.equal(sid, c.session_id[:]) {
		return {}, .Protocol_Violation
	}
	suite_u16, suok := reader_u16(&r)
	if !suok {
		return {}, .Protocol_Violation
	}
	if _, _, salk := suite_params(Cipher_Suite(suite_u16)); !salk {
		return {}, .Unsupported_Cipher
	}
	if c.hrr_done && u16(c.hrr_suite) != suite_u16 {
		return {}, .Protocol_Violation
	}
	hdr.suite = Cipher_Suite(suite_u16)
	comp, cok := reader_u8(&r)
	if !cok || comp != 0 {
		return {}, .Protocol_Violation
	}
	ext_len, eok := reader_u16(&r)
	if !eok {
		return {}, .Protocol_Violation
	}
	exts, exok := reader_bytes(&r, int(ext_len))
	if !exok || reader_remaining(&r) != 0 {
		return {}, .Protocol_Violation
	}
	hdr.exts = exts
	return hdr, .None
}

// handle_hello_retry_request processes HRR, builds ClientHello2 and updates the transcript.
handle_hello_retry_request :: proc(c: ^Client, msg: []u8, hdr: Server_Hello_Header, fs: ^Feed_State) -> (err: Error) {
	// HRR selects secp256r1; hybrid state is no longer needed on any exit.
	defer {
		if c.cfg.hybrid != nil {
			x25519mlkem768_clear(c.cfg.hybrid)
			if err != .Output_Too_Small {
				c.cfg.hybrid = nil
			}
		}
	}
	if c.hrr_done {
		return .Protocol_Violation
	}
	r: Reader
	reader_init(&r, hdr.exts)
	got_version := false
	got_keyshare := false
	got_cookie := false
	selected_group: u16 = 0
	cookie: []u8 = nil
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
			if got_keyshare || len(data) != 2 {
				return .Protocol_Violation
			}
			got_keyshare = true
			selected_group = get_u16(data)
		case ext_cookie:
			if got_cookie || len(data) < 3 {
				return .Protocol_Violation
			}
			got_cookie = true
			clen := int(get_u16(data))
			if clen == 0 || clen != len(data) - 2 {
				return .Protocol_Violation
			}
			cookie = data[2:]
		case:
			return .Protocol_Violation
		}
	}
	if !got_version || !got_keyshare {
		return .Protocol_Violation
	}
	if selected_group == group_x25519 || selected_group == GROUP_X25519MLKEM768 {
		return .Protocol_Violation
	}
	if selected_group != group_secp256r1 {
		return .Unsupported_Group
	}
	hash_algo, _, hok := suite_params(hdr.suite)
	if !hok {
		return .Unsupported_Cipher
	}
	hash_len := hash.DIGEST_SIZES[hash_algo]
	ch_digest: [MAX_HASH_LEN]u8 = ---
	if hash_algo == .SHA256 {
		hash.final(&c.ch_hash256, ch_digest[:hash_len], true)
	} else {
		hash.final(&c.ch_hash384, ch_digest[:hash_len], true)
	}
	if len(fs.send_buf) < RECORD_HEADER_LEN {
		return .Output_Too_Small
	}
	tmp_key: ecdh.Private_Key = {}
	if !ecdh.private_key_generate(&tmp_key, .SECP256R1) {
		return .Handshake_Failed
	}
	ch2, cerr := write_client_hello(c, fs.send_buf[RECORD_HEADER_LEN:], group_secp256r1, &tmp_key, cookie)
	if cerr != .None {
		ecdh.private_key_clear(&tmp_key)
		return cerr
	}
	if ch2 > MAX_PLAINTEXT_LEN {
		ecdh.private_key_clear(&tmp_key)
		return .Record_Overflow
	}
	if herr := record_plain_header(fs.send_buf, content_handshake, TLS12_VERSION, ch2); herr != .None {
		ecdh.private_key_clear(&tmp_key)
		return herr
	}
	ecdh.private_key_clear(&c.x25519_priv)
	c.has_x25519 = false
	c.p256_priv = tmp_key
	ecdh.private_key_clear(&tmp_key)
	c.has_p256 = true
	hash.init(&c.transcript, hash_algo)
	msg_hash: [4 + MAX_HASH_LEN]u8 = ---
	msg_hash[0] = hs_message_hash
	msg_hash[1] = u8(hash_len >> 16)
	msg_hash[2] = u8(hash_len >> 8)
	msg_hash[3] = u8(hash_len)
	copy(msg_hash[4:4 + hash_len], ch_digest[:hash_len])
	hash.update(&c.transcript, msg_hash[:4 + hash_len])
	hash.update(&c.transcript, msg)
	ch2_bytes := fs.send_buf[RECORD_HEADER_LEN:RECORD_HEADER_LEN + ch2]
	hash.update(&c.transcript, ch2_bytes)
	hash.reset(&c.ch_hash256)
	hash.reset(&c.ch_hash384)
	c.hrr_done = true
	c.hrr_suite = u16(hdr.suite)
	fs.out_pos = RECORD_HEADER_LEN + ch2
	fs.event = Event{kind = .Need_Flush}
	fs.stopped = true
	fs.result_err = .None
	return .None
}

// handle_encrypted_extensions validates EE extensions and records ALPN.
handle_encrypted_extensions :: proc(c: ^Client, msg: []u8) -> Error {
	r: Reader
	reader_init(&r, msg[4:])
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
	got_sni := false
	got_alpn := false
	got_groups := false
	for reader_remaining(&er) > 0 {
		typ, data, ok := next_ext(&er)
		if !ok {
			return .Protocol_Violation
		}
		switch typ {
		case ext_supported_groups:
			if got_groups || len(data) < 4 {
				return .Protocol_Violation
			}
			got_groups = true
			glen := int(get_u16(data))
			if glen != len(data) - 2 || glen %% 2 != 0 {
				return .Protocol_Violation
			}
		case ext_server_name:
			if got_sni || len(c.cfg.server_name) == 0 || len(data) != 0 {
				return .Protocol_Violation
			}
			got_sni = true
		case ext_alpn:
			if got_alpn || len(c.cfg.alpn) == 0 || len(data) < 3 {
				return .Protocol_Violation
			}
			got_alpn = true
			alpn_len := int(get_u16(data))
			if alpn_len != len(data) - 2 {
				return .Protocol_Violation
			}
			pr: Reader
			reader_init(&pr, data[2:])
			plen, pok := reader_u8(&pr)
			if !pok || int(plen) == 0 {
				return .Protocol_Violation
			}
			proto_bytes, pbok := reader_bytes(&pr, int(plen))
			if !pbok || reader_remaining(&pr) != 0 {
				return .Protocol_Violation
			}
			proto := transmute(string)proto_bytes
			matched := false
			for candidate in c.cfg.alpn {
				if candidate == proto {
					c.negotiated_alpn = candidate
					matched = true
					break
				}
			}
			if !matched {
				return .Protocol_Violation
			}
		case:
			return .Protocol_Violation
		}
	}
	hash.update(&c.transcript, msg)
	c.state = .Wait_Cert_Or_Finished
	return .None
}

// handshake_process_message dispatches one complete handshake message.
handshake_process_message :: proc(c: ^Client, msg: []u8, fs: ^Feed_State) -> Error {
	msg_type := msg[0]
	switch c.state {
	case .Wait_Server_Hello:
		if msg_type != hs_server_hello {
			return .Protocol_Violation
		}
		hdr, err := parse_sh_header(c, msg[4:])
		if err != .None {
			return err
		}
		if bytes.equal(hdr.random[:], HELLO_RETRY_RANDOM[:]) {
			return handle_hello_retry_request(c, msg, hdr, fs)
		}
		return handle_server_hello(c, msg, hdr)
	case .Wait_Encrypted_Extensions:
		if msg_type != hs_encrypted_extensions {
			return .Protocol_Violation
		}
		return handle_encrypted_extensions(c, msg)
	case .Wait_Cert_Or_Finished:
		if msg_type == hs_certificate_request {
			if c.got_cert_request {
				return .Protocol_Violation
			}
			if err := handle_certificate_request(c, msg); err != .None {
				return err
			}
			hash.update(&c.transcript, msg)
			return .None
		}
		if msg_type != hs_certificate {
			return .Protocol_Violation
		}
		if err := handle_certificate(c, msg); err != .None {
			return err
		}
		hash.update(&c.transcript, msg)
		c.state = .Wait_Cert_Verify
		return .None
	case .Wait_Cert_Verify:
		if msg_type != hs_certificate_verify {
			return .Protocol_Violation
		}
		if err := verify_certificate_verify(c, msg); err != .None {
			return err
		}
		hash.update(&c.transcript, msg)
		c.state = .Wait_Finished
		return .None
	case .Wait_Finished:
		if msg_type != hs_finished {
			return .Protocol_Violation
		}
		return finish_server_handshake(c, msg, fs)
	case .Connected:
		return post_handshake_message(c, msg, fs)
	case .Init, .Closing, .Closed, .Failed:
		return .Invalid_State
	}
	return .Invalid_State
}

