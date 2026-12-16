// Transport key-exchange handlers, key derivation and packet dispatch.
package ssh

import "core:crypto"
import "core:crypto/hash"

@(private, require_results)
host_key_alg_matches_private :: proc(alg: Host_Key_Alg, key: ^Private_Key) -> bool {
	if key == nil || !key.valid {
		return false
	}
	switch alg {
	case .Ed25519:
		return key.kind == .Ed25519
	case .ECDSA_P256:
		return key.kind == .ECDSA_P256
	case .ECDSA_P384:
		return key.kind == .ECDSA_P384
	case .RSA_SHA2_512, .RSA_SHA2_256:
		return key.kind == .RSA
	case .None:
		return false
	}
	return false
}

@(private, require_results)
host_key_alg_matches_public :: proc(alg: Host_Key_Alg, key: ^Public_Key) -> bool {
	if key == nil || !key.valid {
		return false
	}
	switch alg {
	case .Ed25519:
		return key.kind == .Ed25519
	case .ECDSA_P256:
		return key.kind == .ECDSA_P256
	case .ECDSA_P384:
		return key.kind == .ECDSA_P384
	case .RSA_SHA2_512, .RSA_SHA2_256:
		return key.kind == .RSA
	case .None:
		return false
	}
	return false
}

@(private, require_results)
derive_direction_cipher :: proc(
	t: ^Transport,
	kind: Cipher_Kind,
	mac: Mac_Kind,
	is_send: bool,
	exchange_hash: []u8,
	out_cs: ^Packet_Cipher,
) -> Error {
	ctos := (t.role == .Client) == is_send
	iv_label, key_label, mac_label: u8 = 'A', 'C', 'E'
	if !ctos {
		iv_label, key_label, mac_label = 'B', 'D', 'F'
	}
	alg := kex_hash_alg(t.negotiated.method)
	params := cipher_params(kind)
	key_buf: [64]u8 = {}
	iv_buf: [16]u8 = {}
	mac_buf: [64]u8 = {}
	defer crypto.zero_explicit(&key_buf, size_of(key_buf))
	defer crypto.zero_explicit(&iv_buf, size_of(iv_buf))
	defer crypto.zero_explicit(&mac_buf, size_of(mac_buf))
	kenc := t.kex.k_encoded[:t.kex.k_encoded_len]
	sid := t.session_id[:t.session_id_len]
	if params.iv_len > 0 {
		if err := kex_derive_key(iv_buf[:params.iv_len], iv_label, kenc, exchange_hash, sid, alg); err != .None {
			return err
		}
	}
	if params.key_len > 0 {
		if err := kex_derive_key(key_buf[:params.key_len], key_label, kenc, exchange_hash, sid, alg); err != .None {
			return err
		}
	}
	mac_key_len := 0
	if !cipher_is_aead(kind) {
		mlen, _, _ := mac_params(mac)
		if mlen <= 0 || mlen > len(mac_buf) {
			return .Unsupported_Algorithm
		}
		mac_key_len = mlen
		if err := kex_derive_key(mac_buf[:mac_key_len], mac_label, kenc, exchange_hash, sid, alg); err != .None {
			return err
		}
	}
	return cipher_setup(
		out_cs,
		cipher_kind_name(kind),
		mac_kind_name(mac),
		key_buf[:params.key_len],
		iv_buf[:params.iv_len],
		mac_buf[:mac_key_len],
	)
}

@(private, require_results)
install_new_keys :: proc(t: ^Transport, exchange_hash: []u8) -> Error {
	if t.session_id_len == 0 {
		if len(exchange_hash) > len(t.session_id) {
			return .Invalid_Argument
		}
		copy(t.session_id[:len(exchange_hash)], exchange_hash)
		t.session_id_len = len(exchange_hash)
	}
	send_c2s := t.role == .Client
	send_kind := t.negotiated.cipher_c2s if send_c2s else t.negotiated.cipher_s2c
	send_mac := t.negotiated.mac_c2s if send_c2s else t.negotiated.mac_s2c
	recv_kind := t.negotiated.cipher_s2c if send_c2s else t.negotiated.cipher_c2s
	recv_mac := t.negotiated.mac_s2c if send_c2s else t.negotiated.mac_c2s
	if err := derive_direction_cipher(t, send_kind, send_mac, true, exchange_hash, &t.next_send_cipher); err != .None {
		return err
	}
	return derive_direction_cipher(t, recv_kind, recv_mac, false, exchange_hash, &t.next_recv_cipher)
}

@(private, require_results)
unexpected_kex_error :: proc(t: ^Transport) -> Error {
	if t.strict_kex && !t.initial_done {
		return .Strict_KEX_Violation
	}
	return .Protocol_Error
}

@(private, require_results)
handle_kexinit :: proc(t: ^Transport, payload: []u8, seq_used: u32, send_buf: []u8) -> (out: int, err: Error) {
	if len(payload) > len(t.peer_kexinit_buf) {
		return 0, .Protocol_Error
	}
	if t.phase == .Idle {
		if !t.initial_done {
			return 0, .Invalid_State
		}
		t.sent_newkeys = false
		t.recv_newkeys = false
		t.skip_next_packet = false
		kex_reset(&t.kex)
		wn, werr := transport_send_kexinit(t, send_buf, false)
		if werr != .None {
			return 0, werr
		}
		t.phase = .Wait_Peer_Kexinit
		out += wn
	}
	copy(t.peer_kexinit_buf[:len(payload)], payload)
	t.peer_kexinit_len = len(payload)
	peer_props, perr := parse_kexinit_payload(t.peer_kexinit_buf[:t.peer_kexinit_len])
	if perr != .None {
		return out, perr
	}
	my_props, merr := parse_kexinit_payload(t.my_kexinit_buf[:t.my_kexinit_len])
	if merr != .None {
		return out, merr
	}
	client_props, server_props: ^Kex_Proposals
	if t.role == .Client {
		client_props = &my_props
		server_props = &peer_props
	} else {
		client_props = &peer_props
		server_props = &my_props
	}
	initial_candidate := !t.initial_done
	neg, nerr := negotiate_kex(client_props, server_props, &peer_props, initial_candidate)
	if nerr != .None {
		return out, nerr
	}
	if t.role == .Server && !host_key_alg_matches_private(neg.host_key_alg, t.cfg.host_key) {
		return out, .Unsupported_Algorithm
	}
	if initial_candidate {
		t.strict_kex = neg.strict_kex
		if neg.strict_kex && seq_used != 0 {
			return out, .Strict_KEX_Violation
		}
	}
	t.negotiated = neg
	t.skip_next_packet = neg.skip_first_packet
	if t.role == .Client {
		if t.phase != .Wait_Peer_Kexinit {
			return out, .Protocol_Error
		}
		kex_reset(&t.kex)
		gerr := kex_client_generate(&t.kex, neg.method)
		if gerr != .None {
			return out, gerr
		}
		msg_buf: [MLKEM768_X25519_PUB_SIZE + 8]u8 = {}
		w: Wire_Writer
		writer_init(&w, msg_buf[:])
		if e := writer_u8(&w, SSH_MSG_KEX_ECDH_INIT); e != .None {
			return out, e
		}
		if e := writer_string(&w, t.kex.client_pub[:t.kex.client_pub_len]); e != .None {
			return out, e
		}
		n, ferr := transport_frame_packet(t, send_buf[out:], msg_buf[:writer_len(&w)])
		if ferr != .None {
			return out, ferr
		}
		out += n
		t.phase = .Wait_Peer_Reply
	} else {
		t.phase = .Wait_Peer_Init
	}
	return out, .None
}

@(private, require_results)
handle_kex_init_msg :: proc(t: ^Transport, payload: []u8, send_buf: []u8) -> (out: int, err: Error) {
	r: Wire_Reader
	reader_init(&r, payload[1:])
	client_pub, cerr := reader_string(&r)
	if cerr != .None || reader_expect_end(&r) != .None {
		return 0, .Protocol_Error
	}
	if e := kex_server_compute(&t.kex, t.negotiated.method, client_pub); e != .None {
		return 0, e
	}
	host_pub, hperr := private_key_public(t.cfg.host_key)
	if hperr != .None {
		return 0, hperr
	}
	host_blob: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	host_blob_len, hberr := public_key_serialize(&host_pub, host_blob[:])
	if hberr != .None {
		return 0, hberr
	}
	hash_alg := kex_hash_alg(t.negotiated.method)
	hash_len := hash.DIGEST_SIZES[hash_alg]
	exchange_hash: [hash.MAX_DIGEST_SIZE]u8 = {}
	defer crypto.zero_explicit(&exchange_hash, size_of(exchange_hash))
	if e := kex_exchange_hash(
		t.negotiated.method,
		t.peer_version_buf[:t.peer_version_len],
		t.ident_buf[:t.ident_len],
		t.peer_kexinit_buf[:t.peer_kexinit_len],
		t.my_kexinit_buf[:t.my_kexinit_len],
		host_blob[:host_blob_len],
		t.kex.client_pub[:t.kex.client_pub_len],
		t.kex.server_pub[:t.kex.server_pub_len],
		t.kex.k_encoded[:t.kex.k_encoded_len],
		exchange_hash[:hash_len],
	); e != .None {
		return 0, e
	}
	sig_buf: [1024]u8 = {}
	sig_len, serr := sign(t.cfg.host_key, host_key_alg_name(t.negotiated.host_key_alg), exchange_hash[:hash_len], sig_buf[:])
	if serr != .None {
		return 0, .KEX_Failed if serr == .Invalid_Key else serr
	}
	reply_buf: [4096]u8 = {}
	rw: Wire_Writer
	writer_init(&rw, reply_buf[:])
	if e := writer_u8(&rw, SSH_MSG_KEX_ECDH_REPLY); e != .None {
		return 0, e
	}
	if e := writer_string(&rw, host_blob[:host_blob_len]); e != .None {
		return 0, e
	}
	if e := writer_string(&rw, t.kex.server_pub[:t.kex.server_pub_len]); e != .None {
		return 0, e
	}
	if e := writer_string(&rw, sig_buf[:sig_len]); e != .None {
		return 0, e
	}
	reply := reply_buf[:writer_len(&rw)]
	if e := install_new_keys(t, exchange_hash[:hash_len]); e != .None {
		return 0, e
	}
	nk_msg: [1]u8 = {SSH_MSG_NEWKEYS}
	reply_wire, rwerr := packet_wire_size(&t.send_cipher, len(reply), t.max_packet_size)
	if rwerr != .None {
		return 0, rwerr
	}
	nk_wire, nwerr := packet_wire_size(&t.send_cipher, 1, t.max_packet_size)
	if nwerr != .None {
		return 0, nwerr
	}
	if len(send_buf) < reply_wire + nk_wire {
		return 0, .Output_Too_Small
	}
	n1, ferr := transport_frame_packet(t, send_buf, reply)
	if ferr != .None {
		return 0, ferr
	}
	n2, ferr2 := transport_frame_packet(t, send_buf[n1:], nk_msg[:])
	if ferr2 != .None {
		return 0, ferr2
	}
	cipher_reset(&t.send_cipher)
	t.send_cipher = t.next_send_cipher
	crypto.zero_explicit(&t.next_send_cipher, size_of(Packet_Cipher))
	if t.strict_kex {
		t.send_seq = 0
	}
	t.sent_newkeys = true
	t.phase = .Wait_Peer_Newkeys
	return n1 + n2, .None
}

@(private, require_results)
handle_kex_reply :: proc(t: ^Transport, payload: []u8, send_buf: []u8) -> (out: int, err: Error) {
	r: Wire_Reader
	reader_init(&r, payload[1:])
	host_key_blob, hkerr := reader_string(&r)
	server_pub, sperr := reader_string(&r)
	sig_blob, sigerr := reader_string(&r)
	if hkerr != .None || sperr != .None || sigerr != .None || reader_expect_end(&r) != .None {
		return 0, .Protocol_Error
	}
	host_pub, pberr := public_key_from_blob(host_key_blob)
	if pberr != .None {
		return 0, pberr
	}
	if !host_key_alg_matches_public(t.negotiated.host_key_alg, &host_pub) {
		return 0, .Invalid_Key
	}
	if t.cfg.verify_host_key != nil && !t.cfg.verify_host_key(host_key_blob, t.cfg.user_data) {
		return 0, .KEX_Failed
	}
	if e := kex_client_compute(&t.kex, server_pub); e != .None {
		return 0, e
	}
	hash_alg := kex_hash_alg(t.negotiated.method)
	hash_len := hash.DIGEST_SIZES[hash_alg]
	exchange_hash: [hash.MAX_DIGEST_SIZE]u8 = {}
	defer crypto.zero_explicit(&exchange_hash, size_of(exchange_hash))
	if e := kex_exchange_hash(
		t.negotiated.method,
		t.ident_buf[:t.ident_len],
		t.peer_version_buf[:t.peer_version_len],
		t.my_kexinit_buf[:t.my_kexinit_len],
		t.peer_kexinit_buf[:t.peer_kexinit_len],
		host_key_blob,
		t.kex.client_pub[:t.kex.client_pub_len],
		t.kex.server_pub[:t.kex.server_pub_len],
		t.kex.k_encoded[:t.kex.k_encoded_len],
		exchange_hash[:hash_len],
	); e != .None {
		return 0, e
	}
	ok, verr := verify(&host_pub, host_key_alg_name(t.negotiated.host_key_alg), exchange_hash[:hash_len], sig_blob)
	if !ok {
		return 0, .Bad_Signature if verr == .None || verr == .Bad_Signature else verr
	}
	if e := install_new_keys(t, exchange_hash[:hash_len]); e != .None {
		return 0, e
	}
	nk_msg: [1]u8 = {SSH_MSG_NEWKEYS}
	n, ferr := transport_frame_packet(t, send_buf, nk_msg[:])
	if ferr != .None {
		return 0, ferr
	}
	cipher_reset(&t.send_cipher)
	t.send_cipher = t.next_send_cipher
	crypto.zero_explicit(&t.next_send_cipher, size_of(Packet_Cipher))
	if t.strict_kex {
		t.send_seq = 0
	}
	t.sent_newkeys = true
	t.phase = .Wait_Peer_Newkeys
	return n, .None
}

@(private, require_results)
handle_newkeys :: proc(t: ^Transport, payload: []u8) -> (Event, Error) {
	if len(payload) != 1 {
		return Event{}, .Protocol_Error
	}
	if !t.sent_newkeys {
		return Event{}, unexpected_kex_error(t)
	}
	cipher_reset(&t.recv_cipher)
	t.recv_cipher = t.next_recv_cipher
	crypto.zero_explicit(&t.next_recv_cipher, size_of(Packet_Cipher))
	if t.strict_kex {
		t.recv_seq = 0
	}
	t.recv_newkeys = true
	t.phase = .Idle
	kex_reset(&t.kex)
	return Event{kind = .KEX_Complete, msg_type = SSH_MSG_NEWKEYS}, .None
}

@(private, require_results)
dispatch_packet :: proc(t: ^Transport, payload: []u8, seq_used: u32, send_buf: []u8) -> (out: int, ev: Event, err: Error) {
	if len(payload) < 1 {
		return 0, ev, .Protocol_Error
	}
	msg_type := payload[0]
	if msg_type == SSH_MSG_DISCONNECT {
		if len(payload) < 5 {
			return 0, ev, .Protocol_Error
		}
		ev = Event{
			kind            = .Disconnect,
			msg_type        = msg_type,
			payload         = payload[1:],
			disconnect_code = read_u32_be(payload[1:5]),
		}
		return 0, ev, .None
	}
	if msg_type == SSH_MSG_IGNORE || msg_type == SSH_MSG_DEBUG || msg_type == SSH_MSG_UNIMPLEMENTED {
		if t.strict_kex && !t.initial_done {
			return 0, ev, .Strict_KEX_Violation
		}
		return 0, ev, .None
	}
	if msg_type == SSH_MSG_KEXINIT {
		if t.phase != .Idle && t.phase != .Wait_Peer_Kexinit {
			return 0, ev, unexpected_kex_error(t)
		}
		if t.phase == .Idle && !t.initial_done {
			return 0, ev, .Invalid_State
		}
		n, herr := handle_kexinit(t, payload, seq_used, send_buf)
		if herr != .None {
			return n, ev, herr
		}
		return n, ev, .None
	}
	if t.phase != .Idle || !t.initial_done {
		switch msg_type {
		case SSH_MSG_KEX_ECDH_INIT:
			if t.role != .Server || t.phase != .Wait_Peer_Init {
				return 0, ev, unexpected_kex_error(t)
			}
			n, e := handle_kex_init_msg(t, payload, send_buf)
			if e != .None {
				return n, ev, e
			}
			return n, ev, .None
		case SSH_MSG_KEX_ECDH_REPLY:
			if t.role != .Client || t.phase != .Wait_Peer_Reply {
				return 0, ev, unexpected_kex_error(t)
			}
			n, e := handle_kex_reply(t, payload, send_buf)
			if e != .None {
				return n, ev, e
			}
			return n, ev, .None
		case SSH_MSG_NEWKEYS:
			if t.phase != .Wait_Peer_Newkeys {
				return 0, ev, unexpected_kex_error(t)
			}
			kev, ke := handle_newkeys(t, payload)
			if ke != .None {
				return 0, ev, ke
			}
			t.initial_done = true
			return 0, kev, .None
		case:
			return 0, ev, unexpected_kex_error(t)
		}
	}
	ev = Event{kind = .Packet, msg_type = msg_type, payload = payload[1:]}
	return 0, ev, .None
}
