// X25519MLKEM768 (group 0x11EC) key shares and shared secret per RFC 10024
// Sections 4.1-4.3 and 7.1, and RFC 9954 Sections 3.2-3.3.
package onaz_tls

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/ecdh"
import "core:crypto/hash"
import "core:crypto/mlkem"

GROUP_X25519MLKEM768 :: u16(0x11EC)
X25519MLKEM768_CLIENT_SHARE_SIZE :: 1184 + 32
X25519MLKEM768_SERVER_SHARE_SIZE :: 1088 + 32
X25519MLKEM768_SECRET_SIZE :: 64
X25519MLKEM768_MLKEM_EK_SIZE :: 1184
X25519MLKEM768_MLKEM_CT_SIZE :: 1088

// X25519MLKEM768_State holds the client ephemeral ML-KEM and X25519 keys.
X25519MLKEM768_State :: struct {
	mlkem_dk:    mlkem.Decapsulation_Key,
	x25519_priv: ecdh.Private_Key,
}

// x25519mlkem768_clear wipes the client private key state.
x25519mlkem768_clear :: proc(state: ^X25519MLKEM768_State) {
	if state == nil {
		return
	}
	crypto.zero_explicit(state, size_of(X25519MLKEM768_State))
}

// x25519mlkem768_abort clears state and out, then returns err.
@(private, require_results)
x25519mlkem768_abort :: proc(state: ^X25519MLKEM768_State, out: []u8, err: Error) -> Error {
	x25519mlkem768_clear(state)
	if len(out) > 0 {
		crypto.zero_explicit(raw_data(out), len(out))
	}
	return err
}

// x25519mlkem768_client_share generates client keys and writes the ML-KEM-768
// encapsulation key followed by the X25519 public key into out (1216 bytes).
@(require_results)
x25519mlkem768_client_share :: proc(state: ^X25519MLKEM768_State, out: []u8) -> Error {
	if state == nil {
		return .Invalid_Argument
	}
	x25519mlkem768_clear(state)
	if len(out) != X25519MLKEM768_CLIENT_SHARE_SIZE {
		return .Invalid_Argument
	}
	if !mlkem.decapsulation_key_generate(&state.mlkem_dk, .ML_KEM_768) {
		x25519mlkem768_clear(state)
		return .Handshake_Failed
	}
	if !ecdh.private_key_generate(&state.x25519_priv, .X25519) {
		x25519mlkem768_clear(state)
		return .Handshake_Failed
	}
	mlkem.decapsulation_key_encaps_bytes(&state.mlkem_dk, out[:X25519MLKEM768_MLKEM_EK_SIZE])
	ecdh.private_key_public_bytes(&state.x25519_priv, out[X25519MLKEM768_MLKEM_EK_SIZE:])
	return .None
}

// x25519mlkem768_shared_secret decapsulates server_share (ML-KEM ciphertext
// followed by X25519 public key) into the 64-byte ML-KEM || X25519 secret.
@(require_results)
x25519mlkem768_shared_secret :: proc(state: ^X25519MLKEM768_State, server_share, out: []u8) -> Error {
	if state == nil ||
	   len(server_share) != X25519MLKEM768_SERVER_SHARE_SIZE ||
	   len(out) != X25519MLKEM768_SECRET_SIZE {
		return x25519mlkem768_abort(state, out, .Invalid_Argument)
	}
	if mlkem.params(&state.mlkem_dk) != .ML_KEM_768 || ecdh.curve(&state.x25519_priv) != .X25519 {
		return x25519mlkem768_abort(state, out, .Invalid_State)
	}
	mlkem_secret: [32]u8 = {}
	defer crypto.zero_explicit(&mlkem_secret, size_of(mlkem_secret))
	x25519_secret: [32]u8 = {}
	defer crypto.zero_explicit(&x25519_secret, size_of(x25519_secret))
	secret: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	defer crypto.zero_explicit(&secret, size_of(secret))
	if !mlkem.decaps(&state.mlkem_dk, server_share[:X25519MLKEM768_MLKEM_CT_SIZE], mlkem_secret[:]) {
		return x25519mlkem768_abort(state, out, .Handshake_Failed)
	}
	peer: ecdh.Public_Key = {}
	if !ecdh.public_key_set_bytes(&peer, .X25519, server_share[X25519MLKEM768_MLKEM_CT_SIZE:]) {
		return x25519mlkem768_abort(state, out, .Handshake_Failed)
	}
	if !ecdh.ecdh(&state.x25519_priv, &peer, x25519_secret[:]) {
		return x25519mlkem768_abort(state, out, .Handshake_Failed)
	}
	copy(secret[:32], mlkem_secret[:])
	copy(secret[32:], x25519_secret[:])
	copy(out, secret[:])
	return .None
}

// hybrid_clear_client wipes caller-owned hybrid state and drops its pointer.
@(private)
hybrid_clear_client :: proc(c: ^Client) {
	if c == nil || c.cfg.hybrid == nil {
		return
	}
	x25519mlkem768_clear(c.cfg.hybrid)
	c.cfg.hybrid = nil
}

// write_client_key_share writes the key_share extension for a client hello.
@(private)
write_client_key_share :: proc(w: ^Writer, c: ^Client, group: u16, priv: ^ecdh.Private_Key) -> Error {
	if c.cfg.hybrid != nil && group == group_x25519 {
		hybrid_entry := 4 + X25519MLKEM768_CLIENT_SHARE_SIZE
		x_entry := 4 + 32
		entries := hybrid_entry + x_entry
		if !writer_u16(w, ext_key_share) || !writer_u16(w, u16(2 + entries)) ||
		   !writer_u16(w, u16(entries)) ||
		   !writer_u16(w, GROUP_X25519MLKEM768) || !writer_u16(w, X25519MLKEM768_CLIENT_SHARE_SIZE) {
			return .Output_Too_Small
		}
		if w.len < 0 || w.len > len(w.data) || len(w.data) - w.len < X25519MLKEM768_CLIENT_SHARE_SIZE {
			return .Output_Too_Small
		}
		share := w.data[w.len:w.len + X25519MLKEM768_CLIENT_SHARE_SIZE]
		if err := x25519mlkem768_client_share(c.cfg.hybrid, share); err != .None {
			return err
		}
		w.len += X25519MLKEM768_CLIENT_SHARE_SIZE
		pub: [32]u8 = ---
		ecdh.private_key_public_bytes(priv, pub[:])
		if !writer_u16(w, group_x25519) || !writer_u16(w, 32) || !writer_bytes(w, pub[:]) {
			return .Output_Too_Small
		}
		return .None
	}
	pub_len := 0
	pub: [65]u8 = ---
	switch group {
	case group_x25519:
		pub_len = 32
	case group_secp256r1:
		pub_len = 65
	case:
		return .Invalid_Argument
	}
	ecdh.private_key_public_bytes(priv, pub[:pub_len])
	if !writer_u16(w, ext_key_share) || !writer_u16(w, u16(6 + pub_len)) ||
	   !writer_u16(w, u16(4 + pub_len)) || !writer_u16(w, group) ||
	   !writer_u16(w, u16(pub_len)) || !writer_bytes(w, pub[:pub_len]) {
		return .Output_Too_Small
	}
	return .None
}

// hybrid_server_secret decapsulates a hybrid server share, then wipes and
// releases the client hybrid state on both success and error.
@(private, require_results)
hybrid_server_secret :: proc(c: ^Client, key_bytes, out: []u8) -> Error {
	if c == nil || c.cfg.hybrid == nil {
		if len(out) > 0 {
			crypto.zero_explicit(raw_data(out), len(out))
		}
		return .Unsupported_Group
	}
	state := c.cfg.hybrid
	if len(key_bytes) != X25519MLKEM768_SERVER_SHARE_SIZE {
		hybrid_clear_client(c)
		if len(out) > 0 {
			crypto.zero_explicit(raw_data(out), len(out))
		}
		return .Handshake_Failed
	}
	err := x25519mlkem768_shared_secret(state, key_bytes, out)
	x25519mlkem768_clear(state)
	c.cfg.hybrid = nil
	if err != .None {
		if len(out) > 0 {
			crypto.zero_explicit(raw_data(out), len(out))
		}
		return .Handshake_Failed
	}
	return .None
}

// group_named maps a wire group id to the public Named_Group enum.
@(private)
group_named :: proc(group: u16) -> Named_Group {
	switch group {
	case GROUP_X25519MLKEM768:
		return .X25519MLKEM768
	case group_x25519:
		return .X25519
	case group_secp256r1:
		return .SECP256R1
	}
	return .None
}

// exchange_server_share computes the shared secret for the selected group.
@(private, require_results)
exchange_server_share :: proc(c: ^Client, group: u16, key_bytes, shared: []u8) -> (shared_len: int, err: Error) {
	if group == GROUP_X25519MLKEM768 {
		if c.cfg.hybrid == nil {
			return 0, .Unsupported_Group
		}
		if serr := hybrid_server_secret(c, key_bytes, shared[:X25519MLKEM768_SECRET_SIZE]); serr != .None {
			return 0, serr
		}
		return X25519MLKEM768_SECRET_SIZE, .None
	}
	hybrid_clear_client(c)
	curve: ecdh.Curve
	switch group {
	case group_x25519:
		if !c.has_x25519 {
			return 0, .Protocol_Violation
		}
		curve = .X25519
	case group_secp256r1:
		if !c.has_p256 {
			return 0, .Protocol_Violation
		}
		curve = .SECP256R1
	case:
		return 0, .Unsupported_Group
	}
	pub: ecdh.Public_Key = {}
	if !ecdh.public_key_set_bytes(&pub, curve, key_bytes) {
		return 0, .Handshake_Failed
	}
	ss_len := ecdh.SHARED_SECRET_SIZES[curve]
	if group == group_x25519 {
		if !ecdh.ecdh(&c.x25519_priv, &pub, shared[:ss_len]) {
			return 0, .Handshake_Failed
		}
	} else {
		if !ecdh.ecdh(&c.p256_priv, &pub, shared[:ss_len]) {
			return 0, .Handshake_Failed
		}
	}
	return ss_len, .None
}

// parse_server_hello_share validates ServerHello extensions and extracts key_share.
@(private, require_results)
parse_server_hello_share :: proc(hdr: Server_Hello_Header) -> (group: u16, key_bytes: []u8, err: Error) {
	r: Reader
	reader_init(&r, hdr.exts)
	got_version := false
	got_keyshare := false
	for reader_remaining(&r) > 0 {
		typ, data, ok := next_ext(&r)
		if !ok {
			return 0, nil, .Protocol_Violation
		}
		switch typ {
		case ext_supported_versions:
			if got_version || len(data) != 2 {
				return 0, nil, .Protocol_Violation
			}
			got_version = true
			if get_u16(data) != TLS13_VERSION {
				return 0, nil, .Unsupported_Version
			}
		case ext_key_share:
			if got_keyshare || len(data) < 4 {
				return 0, nil, .Protocol_Violation
			}
			got_keyshare = true
			group = get_u16(data)
			klen := int(get_u16(data[2:4]))
			if klen != len(data) - 4 {
				return 0, nil, .Protocol_Violation
			}
			key_bytes = data[4:]
		case:
			return 0, nil, .Protocol_Violation
		}
	}
	if !got_version || !got_keyshare {
		return 0, nil, .Protocol_Violation
	}
	return group, key_bytes, .None
}

// handle_server_hello completes the key exchange and installs handshake keys.
handle_server_hello :: proc(c: ^Client, msg: []u8, hdr: Server_Hello_Header) -> (err: Error) {
	defer {
		if err != .None {
			hybrid_clear_client(c)
		}
	}
	group, key_bytes, perr := parse_server_hello_share(hdr)
	if perr != .None {
		return perr
	}
	hash_algo, aead_algo, hok := suite_params(hdr.suite)
	if !hok {
		return .Unsupported_Cipher
	}
	shared: [64]u8 = ---
	defer crypto.zero_explicit(&shared, size_of(shared))
	ss_len, xerr := exchange_server_share(c, group, key_bytes, shared[:])
	if xerr != .None {
		return xerr
	}
	ecdh.private_key_clear(&c.x25519_priv)
	ecdh.private_key_clear(&c.p256_priv)
	c.has_x25519 = false
	c.has_p256 = false
	c.suite = hdr.suite
	c.negotiated_group = group_named(group)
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
	if serr := key_schedule_extract_early(hash_algo, early[:c.hash_len]); serr != .None {
		return serr
	}
	if serr := key_schedule_advance(
		hash_algo, early[:c.hash_len], shared[:ss_len], hs_secret[:c.hash_len],
	); serr != .None {
		return serr
	}
	crypto.zero_explicit(&shared, size_of(shared))
	copy(c.handshake_secret[:c.hash_len], hs_secret[:c.hash_len])
	hash.final(&c.transcript, transcript_hash[:c.hash_len], true)
	if terr := key_schedule_traffic_secret(
		hash_algo, c.handshake_secret[:c.hash_len], "c hs traffic",
		transcript_hash[:c.hash_len], c.client_hs_secret[:c.hash_len],
	); terr != .None {
		return terr
	}
	if terr := key_schedule_traffic_secret(
		hash_algo, c.handshake_secret[:c.hash_len], "s hs traffic",
		transcript_hash[:c.hash_len], c.server_hs_secret[:c.hash_len],
	); terr != .None {
		return terr
	}
	if kerr := record_init_keys(c, true, c.client_hs_secret[:c.hash_len]); kerr != .None {
		return kerr
	}
	if kerr := record_init_keys(c, false, c.server_hs_secret[:c.hash_len]); kerr != .None {
		return kerr
	}
	c.state = .Wait_Encrypted_Extensions
	return .None
}

