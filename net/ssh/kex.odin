// SSH key exchange: algorithm negotiation, strict-KEX signalling,
// exchange hash, RFC 4253 key derivation, and ephemeral key agreement for
// mlkem768x25519-sha256, curve25519-sha256 and ecdh-sha2-nistp256.
package ssh

import "core:crypto"
import "core:crypto/ecdh"
import "core:crypto/hash"
import "core:crypto/mlkem"
import "core:crypto/x25519"

// Kex_Method is the negotiated key exchange algorithm.
Kex_Method :: enum u8 {
	None,
	MLKEM768_X25519_SHA256,
	Curve25519_SHA256,
	ECDH_NISTP256_SHA256,
}

// Host_Key_Alg is the negotiated server host key (signature) algorithm.
Host_Key_Alg :: enum u8 {
	None,
	Ed25519,
	ECDSA_P256,
	ECDSA_P384,
	RSA_SHA2_512,
	RSA_SHA2_256,
}

// KEX algorithm names and extension markers.
KEX_ALG_MLKEM768_X25519_SHA256 :: "mlkem768x25519-sha256"
KEX_ALG_CURVE25519_SHA256 :: "curve25519-sha256"
KEX_ALG_ECDH_SHA2_NISTP256 :: "ecdh-sha2-nistp256"
KEX_EXT_INFO_C :: "ext-info-c"
KEX_EXT_INFO_S :: "ext-info-s"
KEX_STRICT_C :: "kex-strict-c-v00@openssh.com"
KEX_STRICT_S :: "kex-strict-s-v00@openssh.com"

// Default algorithm lists advertised by the transport.
KEX_ALGS_DEFAULT :: "mlkem768x25519-sha256,curve25519-sha256,ecdh-sha2-nistp256"
HOST_KEY_ALGS_DEFAULT :: "ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,rsa-sha2-512,rsa-sha2-256"
CIPHERS_DEFAULT :: "chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes128-ctr"
MACS_DEFAULT :: "hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com"

// MLKEM768_X25519_PUB_SIZE is ek(1184) + x25519(32); reply is ct(1088)+32.
MLKEM768_X25519_PUB_SIZE :: 1184 + 32
MLKEM768_X25519_REPLY_SIZE :: 1088 + 32
MLKEM768_EK_SIZE :: 1184
MLKEM768_CT_SIZE :: 1088
X25519_SIZE :: 32
ECDH_P256_PUB_SIZE :: 65

// Kex_Proposals holds borrowed views into one KEXINIT payload.
Kex_Proposals :: struct {
	kex:                 []u8,
	host_key:            []u8,
	enc_c2s:             []u8,
	enc_s2c:             []u8,
	mac_c2s:             []u8,
	mac_s2c:             []u8,
	comp_c2s:            []u8,
	comp_s2c:            []u8,
	lang_c2s:            []u8,
	lang_s2c:            []u8,
	first_kex_follows:   bool,
	reserved:            u32,
}

// Kex_Negotiated is the result of algorithm selection.
Kex_Negotiated :: struct {
	method:             Kex_Method,
	host_key_alg:       Host_Key_Alg,
	cipher_c2s:         Cipher_Kind,
	cipher_s2c:         Cipher_Kind,
	mac_c2s:            Mac_Kind,
	mac_s2c:            Mac_Kind,
	strict_kex:         bool,
	skip_first_packet:  bool,
}

// Kex_Context holds ephemeral key material and exchanged public/secret values.
Kex_Context :: struct {
	method:         Kex_Method,
	c25519_priv:    [X25519_SIZE]u8,
	ecdh_priv:      ecdh.Private_Key,
	mlkem_dk:       mlkem.Decapsulation_Key,
	client_pub:     [MLKEM768_X25519_PUB_SIZE]u8,
	client_pub_len: int,
	server_pub:     [MLKEM768_X25519_REPLY_SIZE]u8,
	server_pub_len: int,
	k_encoded:      [64]u8,
	k_encoded_len:  int,
}

// kex_reset zeroes all KEX secrets and ephemeral state.
kex_reset :: proc(kex: ^Kex_Context) {
	if kex == nil {
		return
	}
	crypto.zero_explicit(kex, size_of(Kex_Context))
}

// kex_method_from_name maps an SSH KEX algorithm name to its enum.
@(require_results)
kex_method_from_name :: proc(name: string) -> (Kex_Method, bool) {
	switch name {
	case KEX_ALG_MLKEM768_X25519_SHA256:
		return .MLKEM768_X25519_SHA256, true
	case KEX_ALG_CURVE25519_SHA256:
		return .Curve25519_SHA256, true
	case KEX_ALG_ECDH_SHA2_NISTP256:
		return .ECDH_NISTP256_SHA256, true
	}
	return .None, false
}

// kex_method_name returns the SSH algorithm name of method.
@(require_results)
kex_method_name :: proc(method: Kex_Method) -> string {
	switch method {
	case .MLKEM768_X25519_SHA256:
		return KEX_ALG_MLKEM768_X25519_SHA256
	case .Curve25519_SHA256:
		return KEX_ALG_CURVE25519_SHA256
	case .ECDH_NISTP256_SHA256:
		return KEX_ALG_ECDH_SHA2_NISTP256
	case .None:
		return ""
	}
	return ""
}

// host_key_alg_from_name maps an SSH host key algorithm name to its enum.
@(require_results)
host_key_alg_from_name :: proc(name: string) -> (Host_Key_Alg, bool) {
	switch name {
	case "ssh-ed25519":
		return .Ed25519, true
	case "ecdsa-sha2-nistp256":
		return .ECDSA_P256, true
	case "ecdsa-sha2-nistp384":
		return .ECDSA_P384, true
	case "rsa-sha2-512":
		return .RSA_SHA2_512, true
	case "rsa-sha2-256":
		return .RSA_SHA2_256, true
	}
	return .None, false
}

// host_key_alg_name returns the SSH algorithm name of alg.
@(require_results)
host_key_alg_name :: proc(alg: Host_Key_Alg) -> string {
	switch alg {
	case .Ed25519:
		return SIG_ALG_ED25519
	case .ECDSA_P256:
		return SIG_ALG_ECDSA_P256
	case .ECDSA_P384:
		return SIG_ALG_ECDSA_P384
	case .RSA_SHA2_512:
		return SIG_ALG_RSA_SHA2_512
	case .RSA_SHA2_256:
		return SIG_ALG_RSA_SHA2_256
	case .None:
		return ""
	}
	return ""
}

// kex_client_pub_size returns the client ephemeral public value size.
@(require_results)
kex_client_pub_size :: proc(method: Kex_Method) -> int {
	switch method {
	case .MLKEM768_X25519_SHA256:
		return MLKEM768_X25519_PUB_SIZE
	case .Curve25519_SHA256:
		return X25519_SIZE
	case .ECDH_NISTP256_SHA256:
		return ECDH_P256_PUB_SIZE
	case .None:
		return 0
	}
	return 0
}

// kex_server_pub_size returns the server ephemeral public value size.
@(require_results)
kex_server_pub_size :: proc(method: Kex_Method) -> int {
	switch method {
	case .MLKEM768_X25519_SHA256:
		return MLKEM768_X25519_REPLY_SIZE
	case .Curve25519_SHA256:
		return X25519_SIZE
	case .ECDH_NISTP256_SHA256:
		return ECDH_P256_PUB_SIZE
	case .None:
		return 0
	}
	return 0
}

// kex_hash_alg returns the exchange hash algorithm of method.
@(require_results)
kex_hash_alg :: proc(method: Kex_Method) -> hash.Algorithm {
	switch method {
	case .MLKEM768_X25519_SHA256, .Curve25519_SHA256, .ECDH_NISTP256_SHA256:
		return .SHA256
	case .None:
		return .Invalid
	}
	return .Invalid
}

@(private)
encode_mpint_wire :: proc(out: []u8, mag: []u8) -> (n: int, ok: bool) {
	i := 0
	for i < len(mag) && mag[i] == 0 {
		i += 1
	}
	if i == len(mag) {
		return 0, false
	}
	body := mag[i:]
	prefix := body[0] & 0x80 != 0
	need := 4 + len(body) + (1 if prefix else 0)
	if len(out) < need || u64(len(body)) > 0x7fffffff {
		return 0, false
	}
	write_u32_be(out[:4], u32(len(body) + (1 if prefix else 0)))
	pos := 4
	if prefix {
		out[pos] = 0
		pos += 1
	}
	copy(out[pos:pos + len(body)], body)
	return need, true
}

@(private)
hash_ctx_update_string :: proc(ctx: ^hash.Context, data: []u8) {
	lb: [4]u8 = {}
	write_u32_be(lb[:], u32(len(data)))
	hash.update(ctx, lb[:])
	hash.update(ctx, data)
}

@(private, require_results)
kex_hash_concat_sha256 :: proc(out: []u8, a, b: []u8) -> bool {
	if len(out) != 32 {
		return false
	}
	ctx: hash.Context = {}
	hash.init(&ctx, .SHA256)
	hash.update(&ctx, a)
	hash.update(&ctx, b)
	hash.final(&ctx, out)
	return true
}

// kex_client_generate creates the client's ephemeral key pair and fills
// kex.client_pub/client_pub_len. Call before sending SSH_MSG_KEX_ECDH_INIT.
@(require_results)
kex_client_generate :: proc(kex: ^Kex_Context, method: Kex_Method) -> Error {
	if kex == nil {
		return .Invalid_Argument
	}
	kex.method = method
	switch method {
	case .MLKEM768_X25519_SHA256:
		if !mlkem.decapsulation_key_generate(&kex.mlkem_dk, .ML_KEM_768) {
			return .KEX_Failed
		}
		mlkem.decapsulation_key_encaps_bytes(&kex.mlkem_dk, kex.client_pub[:MLKEM768_EK_SIZE])
		crypto.rand_bytes(kex.c25519_priv[:])
		x25519.scalarmult_basepoint(kex.client_pub[MLKEM768_EK_SIZE:MLKEM768_X25519_PUB_SIZE], kex.c25519_priv[:])
		kex.client_pub_len = MLKEM768_X25519_PUB_SIZE
	case .Curve25519_SHA256:
		crypto.rand_bytes(kex.c25519_priv[:])
		x25519.scalarmult_basepoint(kex.client_pub[:X25519_SIZE], kex.c25519_priv[:])
		kex.client_pub_len = X25519_SIZE
	case .ECDH_NISTP256_SHA256:
		if !ecdh.private_key_generate(&kex.ecdh_priv, .SECP256R1) {
			return .KEX_Failed
		}
		ecdh.private_key_public_bytes(&kex.ecdh_priv, kex.client_pub[:ECDH_P256_PUB_SIZE])
		kex.client_pub_len = ECDH_P256_PUB_SIZE
	case .None:
		return .Invalid_Argument
	}
	return .None
}

// kex_server_compute validates the client value, generates the server
// ephemeral key pair, and fills server_pub and k_encoded.
@(require_results)
kex_server_compute :: proc(kex: ^Kex_Context, method: Kex_Method, client_pub: []u8) -> Error {
	if kex == nil {
		return .Invalid_Argument
	}
	if len(client_pub) != kex_client_pub_size(method) || len(client_pub) > len(kex.client_pub) {
		return .KEX_Failed
	}
	kex.method = method
	copy(kex.client_pub[:len(client_pub)], client_pub)
	kex.client_pub_len = len(client_pub)
	switch method {
	case .MLKEM768_X25519_SHA256:
		kpq: [32]u8 = {}
		kcl: [32]u8 = {}
		ct: [MLKEM768_CT_SIZE]u8 = {}
		defer crypto.zero_explicit(&kpq, size_of(kpq))
		defer crypto.zero_explicit(&kcl, size_of(kcl))
		if !mlkem.encaps_ek_raw_bytes(.ML_KEM_768, client_pub[:MLKEM768_EK_SIZE], kpq[:], ct[:]) {
			return .KEX_Failed
		}
		crypto.rand_bytes(kex.c25519_priv[:])
		x25519.scalarmult_basepoint(kex.server_pub[MLKEM768_CT_SIZE:MLKEM768_X25519_REPLY_SIZE], kex.c25519_priv[:])
		copy(kex.server_pub[:MLKEM768_CT_SIZE], ct[:])
		x25519.scalarmult(kcl[:], kex.c25519_priv[:], client_pub[MLKEM768_EK_SIZE:MLKEM768_X25519_PUB_SIZE])
		if crypto.is_zero_constant_time(kcl[:]) != 0 {
			return .KEX_Failed
		}
		kex.server_pub_len = MLKEM768_X25519_REPLY_SIZE
		khash: [32]u8 = {}
		if !kex_hash_concat_sha256(khash[:], kpq[:], kcl[:]) {
			return .KEX_Failed
		}
		write_u32_be(kex.k_encoded[:4], 32)
		copy(kex.k_encoded[4:36], khash[:])
		kex.k_encoded_len = 36
	case .Curve25519_SHA256:
		crypto.rand_bytes(kex.c25519_priv[:])
		x25519.scalarmult_basepoint(kex.server_pub[:X25519_SIZE], kex.c25519_priv[:])
		kex.server_pub_len = X25519_SIZE
		shared: [X25519_SIZE]u8 = {}
		defer crypto.zero_explicit(&shared, size_of(shared))
		x25519.scalarmult(shared[:], kex.c25519_priv[:], client_pub[:X25519_SIZE])
		if crypto.is_zero_constant_time(shared[:]) != 0 {
			return .KEX_Failed
		}
		n, ok := encode_mpint_wire(kex.k_encoded[:], shared[:])
		if !ok {
			return .KEX_Failed
		}
		kex.k_encoded_len = n
	case .ECDH_NISTP256_SHA256:
		peer: ecdh.Public_Key = {}
		if !ecdh.public_key_set_bytes(&peer, .SECP256R1, client_pub) {
			return .KEX_Failed
		}
		local: ecdh.Private_Key = {}
		defer ecdh.private_key_clear(&local)
		if !ecdh.private_key_generate(&local, .SECP256R1) {
			return .KEX_Failed
		}
		ecdh.private_key_public_bytes(&local, kex.server_pub[:ECDH_P256_PUB_SIZE])
		kex.server_pub_len = ECDH_P256_PUB_SIZE
		shared: [32]u8 = {}
		defer crypto.zero_explicit(&shared, size_of(shared))
		if !ecdh.ecdh(&local, &peer, shared[:]) {
			return .KEX_Failed
		}
		n, ok := encode_mpint_wire(kex.k_encoded[:], shared[:])
		if !ok {
			return .KEX_Failed
		}
		kex.k_encoded_len = n
	case .None:
		return .Invalid_Argument
	}
	return .None
}

// kex_client_compute validates the server value and fills k_encoded using the
// client's stored ephemeral private key.
@(require_results)
kex_client_compute :: proc(kex: ^Kex_Context, server_pub: []u8) -> Error {
	if kex == nil || len(server_pub) != kex_server_pub_size(kex.method) || len(server_pub) > len(kex.server_pub) {
		return .KEX_Failed
	}
	copy(kex.server_pub[:len(server_pub)], server_pub)
	kex.server_pub_len = len(server_pub)
	switch kex.method {
	case .MLKEM768_X25519_SHA256:
		kpq: [32]u8 = {}
		kcl: [32]u8 = {}
		defer crypto.zero_explicit(&kpq, size_of(kpq))
		defer crypto.zero_explicit(&kcl, size_of(kcl))
		if !mlkem.decaps(&kex.mlkem_dk, server_pub[:MLKEM768_CT_SIZE], kpq[:]) {
			return .KEX_Failed
		}
		x25519.scalarmult(kcl[:], kex.c25519_priv[:], server_pub[MLKEM768_CT_SIZE:MLKEM768_X25519_REPLY_SIZE])
		if crypto.is_zero_constant_time(kcl[:]) != 0 {
			return .KEX_Failed
		}
		khash: [32]u8 = {}
		if !kex_hash_concat_sha256(khash[:], kpq[:], kcl[:]) {
			return .KEX_Failed
		}
		write_u32_be(kex.k_encoded[:4], 32)
		copy(kex.k_encoded[4:36], khash[:])
		kex.k_encoded_len = 36
	case .Curve25519_SHA256:
		shared: [X25519_SIZE]u8 = {}
		defer crypto.zero_explicit(&shared, size_of(shared))
		x25519.scalarmult(shared[:], kex.c25519_priv[:], server_pub[:X25519_SIZE])
		if crypto.is_zero_constant_time(shared[:]) != 0 {
			return .KEX_Failed
		}
		n, ok := encode_mpint_wire(kex.k_encoded[:], shared[:])
		if !ok {
			return .KEX_Failed
		}
		kex.k_encoded_len = n
	case .ECDH_NISTP256_SHA256:
		peer: ecdh.Public_Key = {}
		if !ecdh.public_key_set_bytes(&peer, .SECP256R1, server_pub) {
			return .KEX_Failed
		}
		shared: [32]u8 = {}
		defer crypto.zero_explicit(&shared, size_of(shared))
		if !ecdh.ecdh(&kex.ecdh_priv, &peer, shared[:]) {
			return .KEX_Failed
		}
		n, ok := encode_mpint_wire(kex.k_encoded[:], shared[:])
		if !ok {
			return .KEX_Failed
		}
		kex.k_encoded_len = n
	case .None:
		return .Invalid_Argument
	}
	return .None
}

// kex_exchange_hash computes H per RFC 4253/5656/8731 and the hybrid draft.
@(require_results)
kex_exchange_hash :: proc(
	method: Kex_Method,
	client_version, server_version: []u8,
	client_kexinit, server_kexinit: []u8,
	host_key_blob, client_pub, server_pub: []u8,
	k_encoded: []u8,
	out: []u8,
) -> Error {
	alg := kex_hash_alg(method)
	if alg == .Invalid {
		return .Invalid_State
	}
	bs := hash.DIGEST_SIZES[alg]
	if len(out) != bs {
		return .Invalid_Argument
	}
	ctx: hash.Context = {}
	hash.init(&ctx, alg)
	hash_ctx_update_string(&ctx, client_version)
	hash_ctx_update_string(&ctx, server_version)
	hash_ctx_update_string(&ctx, client_kexinit)
	hash_ctx_update_string(&ctx, server_kexinit)
	hash_ctx_update_string(&ctx, host_key_blob)
	hash_ctx_update_string(&ctx, client_pub)
	hash_ctx_update_string(&ctx, server_pub)
	hash.update(&ctx, k_encoded)
	hash.final(&ctx, out)
	return .None
}

// kex_derive_key expands one RFC 4253 section 7.2 key stream (label A..F)
// into out (at most a few hash blocks).
@(require_results)
kex_derive_key :: proc(
	out: []u8,
	label: u8,
	k_encoded, exchange_hash, session_id: []u8,
	alg: hash.Algorithm,
) -> Error {
	if len(out) == 0 {
		return .None
	}
	bs := hash.DIGEST_SIZES[alg]
	if bs <= 0 || bs > 64 {
		return .Invalid_State
	}
	first: [64]u8 = {}
	defer crypto.zero_explicit(&first, size_of(first))
	ctx: hash.Context = {}
	hash.init(&ctx, alg)
	hash.update(&ctx, k_encoded)
	hash.update(&ctx, exchange_hash)
	lb: [1]u8 = {label}
	hash.update(&ctx, lb[:])
	hash.update(&ctx, session_id)
	hash.final(&ctx, first[:bs])
	have := min(bs, len(out))
	copy(out[:have], first[:have])
	for have < len(out) {
		next: [64]u8 = {}
		defer crypto.zero_explicit(&next, size_of(next))
		ctx2: hash.Context = {}
		hash.init(&ctx2, alg)
		hash.update(&ctx2, k_encoded)
		hash.update(&ctx2, exchange_hash)
		hash.update(&ctx2, out[:have])
		hash.final(&ctx2, next[:bs])
		take := min(bs, len(out) - have)
		copy(out[have:have + take], next[:take])
		have += bs
	}
	return .None
}
