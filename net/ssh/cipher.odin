// SSH packet ciphers and MACs: chacha20-poly1305@openssh.com per
// PROTOCOL.chacha20poly1305, AES-GCM (RFC 5647) and AES-CTR with
// encrypt-then-MAC HMAC-SHA2. All packet work is in-place and allocates
// nothing; packet framing/padding lives here for both directions.
package ssh

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/chacha20"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:crypto/poly1305"

// Cipher_Kind identifies a negotiated SSH cipher.
Cipher_Kind :: enum u8 {
	None,
	ChaCha20_Poly1305,
	AES128_GCM,
	AES256_GCM,
	AES128_CTR,
	AES256_CTR,
}

// Mac_Kind identifies a negotiated SSH MAC (ignored for AEAD ciphers).
Mac_Kind :: enum u8 {
	None,
	HMAC_SHA2_256_ETM,
	HMAC_SHA2_512_ETM,
}


// Cipher_Params reports the key, IV, block and tag sizes of a cipher.
Cipher_Params :: struct {
	key_len:    int,
	iv_len:     int,
	block_size: int,
	auth_len:   int,
}

// cipher_kind_from_name maps an SSH cipher name to its kind.
@(require_results)
cipher_kind_from_name :: proc(name: string) -> (Cipher_Kind, bool) {
	switch name {
	case "none":
		return .None, true
	case "chacha20-poly1305@openssh.com":
		return .ChaCha20_Poly1305, true
	case "aes128-gcm@openssh.com":
		return .AES128_GCM, true
	case "aes256-gcm@openssh.com":
		return .AES256_GCM, true
	case "aes128-ctr":
		return .AES128_CTR, true
	case "aes256-ctr":
		return .AES256_CTR, true
	}
	return .None, false
}

// cipher_kind_name returns the SSH name of kind.
@(require_results)
cipher_kind_name :: proc(kind: Cipher_Kind) -> string {
	switch kind {
	case .None:
		return "none"
	case .ChaCha20_Poly1305:
		return "chacha20-poly1305@openssh.com"
	case .AES128_GCM:
		return "aes128-gcm@openssh.com"
	case .AES256_GCM:
		return "aes256-gcm@openssh.com"
	case .AES128_CTR:
		return "aes128-ctr"
	case .AES256_CTR:
		return "aes256-ctr"
	}
	return ""
}

// cipher_params reports the sizes of a cipher kind.
@(require_results)
cipher_params :: proc(kind: Cipher_Kind) -> Cipher_Params {
	switch kind {
	case .None:
		return {0, 0, 8, 0}
	case .ChaCha20_Poly1305:
		return {64, 0, 8, 16}
	case .AES128_GCM:
		return {16, 12, 16, 16}
	case .AES256_GCM:
		return {32, 12, 16, 16}
	case .AES128_CTR:
		return {16, 16, 16, 0}
	case .AES256_CTR:
		return {32, 16, 16, 0}
	}
	return {}
}

// cipher_is_aead reports whether kind supplies its own authentication tag.
@(require_results)
cipher_is_aead :: proc(kind: Cipher_Kind) -> bool {
	return kind == .ChaCha20_Poly1305 || kind == .AES128_GCM || kind == .AES256_GCM
}

// mac_kind_from_name maps an SSH MAC name to its kind.
@(require_results)
mac_kind_from_name :: proc(name: string) -> (Mac_Kind, bool) {
	switch name {
	case "none":
		return .None, true
	case "hmac-sha2-256-etm@openssh.com":
		return .HMAC_SHA2_256_ETM, true
	case "hmac-sha2-512-etm@openssh.com":
		return .HMAC_SHA2_512_ETM, true
	}
	return .None, false
}

// mac_kind_name returns the SSH name of kind.
@(require_results)
mac_kind_name :: proc(kind: Mac_Kind) -> string {
	switch kind {
	case .None:
		return "none"
	case .HMAC_SHA2_256_ETM:
		return "hmac-sha2-256-etm@openssh.com"
	case .HMAC_SHA2_512_ETM:
		return "hmac-sha2-512-etm@openssh.com"
	}
	return ""
}

// mac_params returns (key_len, tag_len, hash_algorithm) for kind.
@(require_results)
mac_params :: proc(kind: Mac_Kind) -> (key_len: int, tag_len: int, alg: hash.Algorithm) {
	switch kind {
	case .None:
		return 0, 0, .Invalid
	case .HMAC_SHA2_256_ETM:
		return 32, 32, .SHA256
	case .HMAC_SHA2_512_ETM:
		return 64, 64, .SHA512
	}
	return 0, 0, .Invalid
}

// Packet_Cipher is one direction's cipher/MAC state; its zero value is
// valid and means no encryption (initial plaintext KEX).
Packet_Cipher :: struct {
	kind:        Cipher_Kind,
	mac:         Mac_Kind,
	block_size:  int,
	auth_len:    int,
	aad_len:     int,
	chacha_k1:   [32]u8,
	chacha_k2:   [32]u8,
	aes_ctr:     aes.Context_CTR,
	aes_gcm:     aes.Context_GCM,
	gcm_iv:      [12]u8,
	mac_key:     [64]u8,
	mac_key_len: int,
	mac_alg:     hash.Algorithm,
}

// cipher_reset zeroes all key material and returns cs to the none state.
cipher_reset :: proc(cs: ^Packet_Cipher) {
	if cs == nil {
		return
	}
	crypto.zero_explicit(cs, size_of(Packet_Cipher))
}

// cipher_setup initializes one direction from cipher/mac names, key, IV and
// MAC key (mac_key is empty for AEAD and none ciphers).
@(require_results)
cipher_setup :: proc(cs: ^Packet_Cipher, cipher_name, mac_name: string, key, iv, mac_key: []u8) -> Error {
	if cs == nil {
		return .Invalid_Argument
	}
	cipher_kind, cok := cipher_kind_from_name(cipher_name)
	if !cok {
		return .Unsupported_Algorithm
	}
	mac_kind, mok := mac_kind_from_name(mac_name)
	if !mok {
		return .Unsupported_Algorithm
	}
	params := cipher_params(cipher_kind)
	if len(key) != params.key_len || len(iv) != params.iv_len {
		return .Invalid_Argument
	}
	cipher_reset(cs)
	cs.kind = cipher_kind
	cs.block_size = params.block_size
	cs.auth_len = params.auth_len
	cs.aad_len = 0 if cipher_kind == .None else 4
	switch cipher_kind {
	case .None:
		return .None
	case .ChaCha20_Poly1305:
		copy(cs.chacha_k1[:], key[0:32])
		copy(cs.chacha_k2[:], key[32:64])
		cs.mac = .None
	case .AES128_GCM, .AES256_GCM:
		aes.init_gcm(&cs.aes_gcm, key[:params.key_len])
		copy(cs.gcm_iv[:], iv[:12])
		cs.mac = .None
	case .AES128_CTR, .AES256_CTR:
		if !mac_kind_is_etm(mac_kind) {
			return .Unsupported_Algorithm
		}
		mac_key_len, mac_tag_len, mac_alg := mac_params(mac_kind)
		if len(mac_key) != mac_key_len {
			return .Invalid_Argument
		}
		aes.init_ctr(&cs.aes_ctr, key[:params.key_len], iv[:16])
		copy(cs.mac_key[:mac_key_len], mac_key)
		cs.mac_key_len = mac_key_len
		cs.mac_alg = mac_alg
		cs.mac = mac_kind
		cs.auth_len = mac_tag_len
	}
	return .None
}

@(private, require_results)
mac_kind_is_etm :: proc(kind: Mac_Kind) -> bool {
	return kind == .HMAC_SHA2_256_ETM || kind == .HMAC_SHA2_512_ETM
}

@(private, require_results)
cs_block_size :: proc(cs: ^Packet_Cipher) -> int {
	if cs.kind == .None {
		return 8
	}
	return cs.block_size
}

@(private, require_results)
cs_auth_len :: proc(cs: ^Packet_Cipher) -> int {
	if cs.kind == .None {
		return 0
	}
	return cs.auth_len
}

@(private, require_results)
cs_aad_len :: proc(cs: ^Packet_Cipher) -> int {
	if cs.kind == .None {
		return 0
	}
	return cs.aad_len
}

@(private, require_results)
read_u32_be :: proc(b: []u8) -> u32 {
	return (u32(b[0]) << 24) | (u32(b[1]) << 16) | (u32(b[2]) << 8) | u32(b[3])
}

@(private)
write_u32_be :: proc(b: []u8, v: u32) {
	b[0] = u8(v >> 24)
	b[1] = u8(v >> 16)
	b[2] = u8(v >> 8)
	b[3] = u8(v)
}

@(private, require_results)
chacha_nonce :: proc(seq: u32) -> [12]u8 {
	n: [12]u8 = {}
	n[8] = u8(seq >> 24)
	n[9] = u8(seq >> 16)
	n[10] = u8(seq >> 8)
	n[11] = u8(seq)
	return n
}

@(private)
gcm_iv_increment :: proc(iv: ^[12]u8) {
	c: u64 = 0
	for i in 8 ..< 12 {
		c = (c << 8) | u64(iv[i])
	}
	c += 1
	for i := 11; i >= 4; i -= 1 {
		iv[i] = u8(c)
		c >>= 8
	}
}

// packet_wire_size returns the total wire size for a payload after framing.
@(require_results)
packet_wire_size :: proc(cs: ^Packet_Cipher, payload_len: int, max_packet_size: int) -> (total: int, err: Error) {
	if payload_len < 0 {
		return 0, .Invalid_Argument
	}
	aad := cs_aad_len(cs)
	block := cs_block_size(cs)
	if block <= 0 {
		return 0, .Invalid_State
	}
	base := 5 + payload_len - aad
	pad := block - (base % block)
	if pad < 4 {
		pad += block
	}
	plen := 1 + payload_len + pad
	if plen < 6 || plen > max_packet_size || u64(plen) > 0xffffffff {
		return 0, .Bad_Packet_Length
	}
	return 4 + plen + cs_auth_len(cs), .None
}

// packet_peek_length reads (or for chacha decrypts) the packet length field
// and returns total wire bytes needed, or Need_More_Data when buf is short.
@(require_results)
packet_peek_length :: proc(cs: ^Packet_Cipher, seq: u32, buf: []u8, max_packet_size: int) -> (total: int, err: Error) {
	if len(buf) < 4 {
		return 0, .Need_More_Data
	}
	var_len: [4]u8 = {}
	plen_u32: u32
	if cs.kind == .ChaCha20_Poly1305 {
		nonce := chacha_nonce(seq)
		ctx: chacha20.Context = {}
		defer chacha20.reset(&ctx)
		chacha20.init(&ctx, cs.chacha_k2[:], nonce[:])
		copy(var_len[:], buf[:4])
		chacha20.xor_bytes(&ctx, var_len[:], var_len[:])
		plen_u32 = read_u32_be(var_len[:])
	} else {
		plen_u32 = read_u32_be(buf[:4])
	}
	if max_packet_size <= 0 || u64(plen_u32) > u64(max_packet_size) || plen_u32 < 6 {
		return 0, .Bad_Packet_Length
	}
	plen := int(plen_u32)
	block := cs_block_size(cs)
	if cs_aad_len(cs) == 4 {
		if plen % block != 0 {
			return 0, .Bad_Packet_Length
		}
	} else if (4 + plen) % block != 0 {
		return 0, .Bad_Packet_Length
	}
	total = 4 + plen + cs_auth_len(cs)
	if len(buf) < total {
		return total, .Need_More_Data
	}
	return total, .None
}

// packet_decrypt_in_place verifies and decrypts one complete wire packet in
// place, returning the payload offset and length inside packet.
@(require_results)
packet_decrypt_in_place :: proc(cs: ^Packet_Cipher, seq: u32, packet: []u8, max_packet_size: int) -> (payload_offset, payload_len: int, err: Error) {
	total := len(packet)
	auth := cs_auth_len(cs)
	if total < 4 + 6 + auth {
		return 0, 0, .Bad_Packet_Length
	}
	plen := total - 4 - auth
	if plen < 6 || plen > max_packet_size {
		return 0, 0, .Bad_Packet_Length
	}
	block := cs_block_size(cs)
	if cs_aad_len(cs) == 4 {
		if plen % block != 0 {
			return 0, 0, .Bad_Packet_Length
		}
	} else if (4 + plen) % block != 0 {
		return 0, 0, .Bad_Packet_Length
	}
	body: []u8
	switch cs.kind {
	case .None:
		if int(read_u32_be(packet[:4])) != plen {
			return 0, 0, .Bad_Packet_Length
		}
		body = packet[4:4 + plen]
	case .AES128_CTR, .AES256_CTR:
		if int(read_u32_be(packet[:4])) != plen {
			return 0, 0, .Bad_Packet_Length
		}
		tag := packet[4 + plen:4 + plen + cs.auth_len]
		mac_expected: [64]u8 = {}
		mctx: hmac.Context = {}
		hmac.init(&mctx, cs.mac_alg, cs.mac_key[:cs.mac_key_len])
		seq_b: [4]u8 = {}
		write_u32_be(seq_b[:], seq)
		hmac.update(&mctx, seq_b[:])
		hmac.update(&mctx, packet[0:4 + plen])
		hmac.final(&mctx, mac_expected[:cs.auth_len])
		if crypto.compare_constant_time(mac_expected[:cs.auth_len], tag) != 1 {
			return 0, 0, .Bad_MAC
		}
		aes.xor_bytes_ctr(&cs.aes_ctr, packet[4:4 + plen], packet[4:4 + plen])
		body = packet[4:4 + plen]
	case .AES128_GCM, .AES256_GCM:
		if int(read_u32_be(packet[:4])) != plen {
			return 0, 0, .Bad_Packet_Length
		}
		ct := packet[4:4 + plen]
		tag := packet[4 + plen:4 + plen + aes.GCM_TAG_SIZE]
		if !aes.open_gcm(&cs.aes_gcm, ct, cs.gcm_iv[:], packet[:4], ct, tag) {
			return 0, 0, .Bad_MAC
		}
		gcm_iv_increment(&cs.gcm_iv)
		body = ct
	case .ChaCha20_Poly1305:
		nonce := chacha_nonce(seq)
		// Confirm the encrypted length field matches the packet size.
		hdr: [4]u8 = {}
		hctx: chacha20.Context = {}
		chacha20.init(&hctx, cs.chacha_k2[:], nonce[:])
		chacha20.xor_bytes(&hctx, hdr[:], packet[:4])
		chacha20.reset(&hctx)
		if int(read_u32_be(hdr[:])) != plen {
			return 0, 0, .Bad_Packet_Length
		}
		ctx: chacha20.Context = {}
		defer chacha20.reset(&ctx)
		chacha20.init(&ctx, cs.chacha_k1[:], nonce[:])
		chacha20.seek(&ctx, 0)
		poly_key: [32]u8 = {}
		defer crypto.zero_explicit(&poly_key, size_of(poly_key))
		chacha20.keystream_bytes(&ctx, poly_key[:])
		tag := packet[4 + plen:4 + plen + poly1305.TAG_SIZE]
		if !poly1305.verify(tag, packet[0:4 + plen], poly_key[:]) {
			return 0, 0, .Bad_MAC
		}
		chacha20.seek(&ctx, 1)
		chacha20.xor_bytes(&ctx, packet[4:4 + plen], packet[4:4 + plen])
		body = packet[4:4 + plen]
	case:
		return 0, 0, .Invalid_State
	}
	padlen := int(body[0])
	if padlen < 4 || padlen > plen - 1 {
		return 0, 0, .Protocol_Error
	}
	return 5, plen - 1 - padlen, .None
}

// packet_encrypt frames, pads, and encrypts one payload into out.
@(require_results)
packet_encrypt :: proc(cs: ^Packet_Cipher, seq: u32, payload: []u8, out: []u8, max_packet_size: int) -> (written: int, err: Error) {
	if len(payload) == 0 {
		return 0, .Invalid_Argument
	}
	aad := cs_aad_len(cs)
	block := cs_block_size(cs)
	if block <= 0 {
		return 0, .Invalid_State
	}
	base := 5 + len(payload) - aad
	pad := block - (base % block)
	if pad < 4 {
		pad += block
	}
	plen := 1 + len(payload) + pad
	if plen < 6 || plen > max_packet_size || u64(plen) > 0xffffffff {
		return 0, .Bad_Packet_Length
	}
	auth := cs_auth_len(cs)
	total := 4 + plen + auth
	if len(out) < total {
		return 0, .Output_Too_Small
	}
	write_u32_be(out[:4], u32(plen))
	out[4] = u8(pad)
	copy(out[5:5 + len(payload)], payload)
	if pad > 0 {
		crypto.rand_bytes(out[5 + len(payload):5 + len(payload) + pad])
	}
	switch cs.kind {
	case .None:
		return total, .None
	case .AES128_CTR, .AES256_CTR:
		enc := out[4:4 + plen]
		aes.xor_bytes_ctr(&cs.aes_ctr, enc, enc)
		tag := out[4 + plen:4 + plen + cs.auth_len]
		mctx: hmac.Context = {}
		hmac.init(&mctx, cs.mac_alg, cs.mac_key[:cs.mac_key_len])
		seq_b: [4]u8 = {}
		write_u32_be(seq_b[:], seq)
		hmac.update(&mctx, seq_b[:])
		hmac.update(&mctx, out[0:4 + plen])
		hmac.final(&mctx, tag)
		return total, .None
	case .AES128_GCM, .AES256_GCM:
		ct := out[4:4 + plen]
		tag := out[4 + plen:4 + plen + aes.GCM_TAG_SIZE]
		aes.seal_gcm(&cs.aes_gcm, ct, tag, cs.gcm_iv[:], out[:4], ct)
		gcm_iv_increment(&cs.gcm_iv)
		return total, .None
	case .ChaCha20_Poly1305:
		nonce := chacha_nonce(seq)
		enc := out[4:4 + plen]
		mctx: chacha20.Context = {}
		defer chacha20.reset(&mctx)
		chacha20.init(&mctx, cs.chacha_k1[:], nonce[:])
		chacha20.seek(&mctx, 0)
		poly_key: [32]u8 = {}
		defer crypto.zero_explicit(&poly_key, size_of(poly_key))
		chacha20.keystream_bytes(&mctx, poly_key[:])
		chacha20.seek(&mctx, 1)
		chacha20.xor_bytes(&mctx, enc, enc)
		hctx: chacha20.Context = {}
		chacha20.init(&hctx, cs.chacha_k2[:], nonce[:])
		chacha20.xor_bytes(&hctx, out[:4], out[:4])
		chacha20.reset(&hctx)
		tag := out[4 + plen:4 + plen + poly1305.TAG_SIZE]
		poly1305.sum(tag, out[0:4 + plen], poly_key[:])
		return total, .None
	}
	return 0, .Invalid_State
}
