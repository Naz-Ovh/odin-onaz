// JWT signing entry points: zero-alloc signing into a caller buffer or owned token strings.
package jwt

import "base:intrinsics"
import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:crypto/rsa"
import "core:crypto/sha2"
import "core:mem"

@(private="file", rodata)
HEX_DIGITS := "0123456789abcdef"

@(private="file", rodata)
SHA256_K := [64]u32{
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

@(private="file", rodata)
SHA256_IV := [8]u32{
	0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
	0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
}

SHA256_KEY_IPAD :: 0x36
SHA256_KEY_OPAD :: 0x5c

@(private="file", require_results)
sha256_rotr :: #force_inline proc "contextless" (x: u32, n: u32) -> u32 {
	return (x >> n) | (x << (32 - n))
}

// sha256_compress hashes a 64-byte block into h; uintptr loads stay inside block.
@(private="file")
sha256_compress :: proc "contextless" (h: ^[8]u32, block: []u8) {
	k := SHA256_K
	w: [16]u32 = ---
	base := uintptr(raw_data(block))
	#unroll for i in 0 ..< 16 {
		v := intrinsics.unaligned_load((^u32le)(base + uintptr(i * 4)))
		w[i] = intrinsics.byte_swap(u32(v))
	}
	a, b, c, d, e, f, g, hh := h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]
	#unroll for i in 0 ..< 64 {
		j := i & 15
		if i >= 16 {
			s0 := sha256_rotr(w[(j + 1) & 15], 7) ~ sha256_rotr(w[(j + 1) & 15], 18) ~ (w[(j + 1) & 15] >> 3)
			s1 := sha256_rotr(w[(j + 14) & 15], 17) ~ sha256_rotr(w[(j + 14) & 15], 19) ~ (w[(j + 14) & 15] >> 10)
			w[j] = w[j] + s0 + w[(j + 9) & 15] + s1
		}
		s1 := sha256_rotr(e, 6) ~ sha256_rotr(e, 11) ~ sha256_rotr(e, 25)
		ch := (e & f) ~ ((~e) & g)
		t1 := hh + s1 + ch + k[i] + w[j]
		s0 := sha256_rotr(a, 2) ~ sha256_rotr(a, 13) ~ sha256_rotr(a, 22)
		maj := (a & b) ~ (a & c) ~ (b & c)
		t2 := s0 + maj
		hh = g
		g = f
		f = e
		e = d + t1
		d = c
		c = b
		b = a
		a = t1 + t2
	}
	h[0] += a; h[1] += b; h[2] += c; h[3] += d
	h[4] += e; h[5] += f; h[6] += g; h[7] += hh
}

// sha256_hash hashes src and writes the 32-byte digest to out.
@(private="file")
sha256_hash :: proc (src: []u8, out: []u8) {
	assert(len(out) >= 32)
	h := SHA256_IV
	n := len(src)
	i := 0
	for ; i + 64 <= n; i += 64 {
		sha256_compress(&h, src[i:i + 64])
	}
	tail: [128]u8 = {}
	rem := n - i
	if rem > 0 { copy(tail[:rem], src[i:]) }
	tail[rem] = 0x80
	pad_len := 128 if rem >= 56 else 64
	bits := u64(n) * 8
	for j in 0 ..< 8 {
		tail[pad_len - 1 - j] = u8(bits >> uint(j * 8))
	}
	sha256_compress(&h, tail[:64])
	if pad_len == 128 { sha256_compress(&h, tail[64:128]) }
	for j in 0 ..< 8 {
		out[j * 4] = u8(h[j] >> 24)
		out[j * 4 + 1] = u8(h[j] >> 16)
		out[j * 4 + 2] = u8(h[j] >> 8)
		out[j * 4 + 3] = u8(h[j])
	}
}

@(private="file")
sha256_hmac_pad_state :: proc(h: ^[8]u32, key: []u8, xor_byte: u8) {
	blk: [64]u8 = {}
	if len(key) > 64 {
		kd: [32]u8 = ---
		sha256_hash(key, kd[:])
		copy(blk[:32], kd[:])
	} else {
		copy(blk[:], key)
	}
	for i in 0 ..< 64 { blk[i] ~= xor_byte }
	h^ = SHA256_IV
	sha256_compress(h, blk[:])
}

@(private)
sha256_hmac_prepare :: proc(k: ^Hmac_Key) {
	if k._sha256_ready { return }
	sha256_hmac_pad_state(&k._ipad_state, k.secret, SHA256_KEY_IPAD)
	sha256_hmac_pad_state(&k._opad_state, k.secret, SHA256_KEY_OPAD)
	k._sha256_ready = true
}

@(private="file")
sha256_hmac_finish :: proc(ipad, opad: [8]u32, msg: []u8, tag: []u8) {
	h := ipad
	n := len(msg)
	i := 0
	for ; i + 64 <= n; i += 64 {
		h_slice := msg[i:i + 64]
		sha256_compress(&h, h_slice)
	}
	tail: [128]u8 = {}
	rem := n - i
	if rem > 0 { copy(tail[:rem], msg[i:]) }
	tail[rem] = 0x80
	pad_len := 128 if rem >= 56 else 64
	bits := u64(n + 64) * 8
	for j in 0 ..< 8 { tail[pad_len - 1 - j] = u8(bits >> uint(j * 8)) }
	sha256_compress(&h, tail[:64])
	if pad_len == 128 { sha256_compress(&h, tail[64:128]) }
	outer_blk: [64]u8 = {}
	for j in 0 ..< 8 {
		outer_blk[j * 4] = u8(h[j] >> 24)
		outer_blk[j * 4 + 1] = u8(h[j] >> 16)
		outer_blk[j * 4 + 2] = u8(h[j] >> 8)
		outer_blk[j * 4 + 3] = u8(h[j])
	}
	outer_blk[32] = 0x80
	outer_blk[62] = 0x03
	outer_blk[63] = 0x00
	oh := opad
	sha256_compress(&oh, outer_blk[:])
	for j in 0 ..< 8 {
		tag[j * 4] = u8(oh[j] >> 24)
		tag[j * 4 + 1] = u8(oh[j] >> 16)
		tag[j * 4 + 2] = u8(oh[j] >> 8)
		tag[j * 4 + 3] = u8(oh[j])
	}
}

@(private)
hmac_sha256_sum :: proc(key: ^Hmac_Key, msg: []u8, tag: []u8) {
	k := key^
	if !k._sha256_ready { sha256_hmac_prepare(&k) }
	sha256_hmac_finish(k._ipad_state, k._opad_state, msg, tag)
}

// constant_time_eq_32 compares two 32-byte digests without data-dependent branches.
// Caller guarantees both slices are 32 bytes; unaligned loads stay in bounds.
@(private="file")
constant_time_eq_32 :: proc "contextless" (a, b: []u8) -> bool {
	x: u64 = 0
	pa := uintptr(raw_data(a))
	pb := uintptr(raw_data(b))
	#unroll for i in 0 ..< 4 {
		va := intrinsics.unaligned_load((^u64)(pa + uintptr(i * 8)))
		vb := intrinsics.unaligned_load((^u64)(pb + uintptr(i * 8)))
		x |= va ~ vb
	}
	intrinsics.volatile_store(&x, x)
	return x == 0
}

@(private)
hmac_sha256_verify :: proc(key: ^Hmac_Key, msg, tag: []u8) -> bool {
	if len(tag) != 32 { return false }
	expected: [32]u8 = ---
	hmac_sha256_sum(key, msg, expected[:])
	return constant_time_eq_32(expected[:], tag)
}

@(require_results)
json_escaped_len :: proc(s: string) -> int {
	n := 0
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"', '\\', '\b', '\f', '\n', '\r', '\t':
			n += 2
		case 0x00 ..= 0x1F:
			n += 6
		case:
			n += 1
		}
	}
	return n
}

@(require_results)
json_escape_write :: proc(dst: []u8, s: string) -> (n: int, ok: bool) {
	pos := 0
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"', '\\', '\b', '\f', '\n', '\r', '\t':
			if pos + 2 > len(dst) { return pos, false }
			dst[pos] = '\\'
			esc := byte('t')
			switch c {
			case '"': esc = '"'
			case '\\': esc = '\\'
			case '\b': esc = 'b'
			case '\f': esc = 'f'
			case '\n': esc = 'n'
			case '\r': esc = 'r'
			}
			dst[pos + 1] = esc
			pos += 2
		case 0x00 ..= 0x1F:
			if pos + 6 > len(dst) { return pos, false }
			dst[pos] = '\\'
			dst[pos + 1] = 'u'
			dst[pos + 2] = '0'
			dst[pos + 3] = '0'
			dst[pos + 4] = HEX_DIGITS[(c >> 4) & 0x0F]
			dst[pos + 5] = HEX_DIGITS[c & 0x0F]
			pos += 6
		case:
			if pos + 1 > len(dst) { return pos, false }
			dst[pos] = c
			pos += 1
		}
	}
	return pos, true
}

@(private="file", require_results)
put_bytes :: proc(dst: []u8, pos: int, s: string) -> (int, bool) {
	if pos + len(s) > len(dst) { return pos, false }
	copy(dst[pos:], s)
	return pos + len(s), true
}

@(private="file", require_results)
header_json_into :: proc(dst: []u8, alg: Algorithm, kid: string) -> (n: int, err: Error) {
	name := algorithm_name(alg)
	need := len(`{"alg":"`) + len(name) + len(`","typ":"JWT"`)
	if kid != "" {
		need += len(`,"kid":"`) + json_escaped_len(kid) + 1
	}
	need += 1
	if len(dst) < need { return 0, .Buffer_Too_Small }
	pos := 0
	ok: bool
	pos, ok = put_bytes(dst, pos, `{"alg":"`)
	if !ok { return 0, .Buffer_Too_Small }
	pos, ok = put_bytes(dst, pos, name)
	if !ok { return 0, .Buffer_Too_Small }
	pos, ok = put_bytes(dst, pos, `","typ":"JWT"`)
	if !ok { return 0, .Buffer_Too_Small }
	if kid != "" {
		pos, ok = put_bytes(dst, pos, `,"kid":"`)
		if !ok { return 0, .Buffer_Too_Small }
		esc_n, eok := json_escape_write(dst[pos:], kid)
		if !eok { return 0, .Buffer_Too_Small }
		pos += esc_n
		dst[pos] = '"'
		pos += 1
	}
	dst[pos] = '}'
	pos += 1
	return pos, .None
}

@(private="file", require_results)
dyn_append :: proc(buf: ^[dynamic]u8, s: string) -> bool {
	if len(s) == 0 { return true }
	_, aerr := non_zero_append(buf, ..transmute([]u8)s)
	return aerr == nil
}

@(private="file", require_results)
dyn_append_json_string :: proc(buf: ^[dynamic]u8, s: string) -> bool {
	if !dyn_append(buf, `"`) { return false }
	start := len(buf)
	esc_n := json_escaped_len(s)
	if aerr := non_zero_resize(buf, start + esc_n); aerr != nil { return false }
	_, ok := json_escape_write(buf[start:start + esc_n], s)
	if !ok { return false }
	return dyn_append(buf, `"`)
}

@(private="file", require_results)
dyn_append_i64 :: proc(buf: ^[dynamic]u8, value: i64) -> bool {
	buf_arr: [32]u8
	v := value
	neg := v < 0
	u := u64(-v) if neg else u64(v)
	i := len(buf_arr)
	for {
		i -= 1
		buf_arr[i] = u8('0' + u % 10)
		u /= 10
		if u == 0 { break }
	}
	if neg {
		i -= 1
		buf_arr[i] = '-'
	}
	return dyn_append(buf, string(buf_arr[i:]))
}

@(private="file", require_results)
claims_json :: proc(claims: Claims, allocator := context.allocator) -> (out: []u8, err: Error) {
	buf: [dynamic]u8
	buf.allocator = allocator
	ok := true
	if !dyn_append(&buf, "{") { ok = false }
	first := true
	add_key :: proc(buf: ^[dynamic]u8, first: ^bool, key: string) -> bool {
		if !first^ && !dyn_append(buf, ",") { return false }
		first^ = false
		return dyn_append(buf, `"`) && dyn_append(buf, key) && dyn_append(buf, `":`)
	}
	if ok && claims.iss != "" {
		ok = add_key(&buf, &first, "iss") && dyn_append_json_string(&buf, claims.iss)
	}
	if ok && claims.sub != "" {
		ok = add_key(&buf, &first, "sub") && dyn_append_json_string(&buf, claims.sub)
	}
	if ok && claims.aud != "" {
		ok = add_key(&buf, &first, "aud") && dyn_append_json_string(&buf, claims.aud)
	}
	if ok && claims.has_exp {
		ok = add_key(&buf, &first, "exp") && dyn_append_i64(&buf, claims.exp)
	}
	if ok && claims.has_nbf {
		ok = add_key(&buf, &first, "nbf") && dyn_append_i64(&buf, claims.nbf)
	}
	if ok && claims.has_iat {
		ok = add_key(&buf, &first, "iat") && dyn_append_i64(&buf, claims.iat)
	}
	if ok && claims.jti != "" {
		ok = add_key(&buf, &first, "jti") && dyn_append_json_string(&buf, claims.jti)
	}
	if ok && !dyn_append(&buf, "}") { ok = false }
	if !ok {
		delete(buf)
		return nil, .Out_Of_Memory
	}
	return buf[:], .None
}

@(private="file", require_results)
signature_size :: proc(alg: Algorithm, key: Key) -> (int, Error) {
	if is_hmac(alg) {
		if _, ok := key.(Hmac_Key); !ok { return 0, .Invalid_Key }
		return hash.DIGEST_SIZES[algorithm_hash(alg)], .None
	}
	#partial switch alg {
	case .EdDSA:
		ep, ok := key.(Ed25519_Private)
		if !ok || ep.key == nil { return 0, .Invalid_Key }
		return ed25519.SIGNATURE_SIZE, .None
	case .ES256:
		ek, ok := key.(Ecdsa_Private)
		if !ok || ek.key == nil || ecdsa.curve(ek.key) != .SECP256R1 {
			return 0, .Invalid_Key
		}
		return ecdsa.RAW_SIGNATURE_SIZES[ecdsa.Curve.SECP256R1], .None
	case .ES384:
		ek, ok := key.(Ecdsa_Private)
		if !ok || ek.key == nil || ecdsa.curve(ek.key) != .SECP384R1 {
			return 0, .Invalid_Key
		}
		return ecdsa.RAW_SIGNATURE_SIZES[ecdsa.Curve.SECP384R1], .None
	case .RS256, .RS384, .RS512, .PS256, .PS384, .PS512:
		rk, ok := key.(Rsa_Private)
		if !ok || rk.key == nil { return 0, .Invalid_Key }
		sz := rsa.private_key_size(rk.key)
		if sz <= 0 || sz > rsa.MODULUS_MAX_SIZE >> 3 { return 0, .Invalid_Key }
		return sz, .None
	}
	return 0, .Unsupported_Algorithm
}

@(private="file", require_results)
sign_raw_bytes :: proc(alg: Algorithm, key: Key, msg, sig: []u8) -> Error {
	if is_hmac(alg) {
		hk, ok := key.(Hmac_Key)
		if !ok { return .Invalid_Key }
		if alg == .HS256 && !sha2.is_hardware_accelerated_256() {
			hmac_sha256_sum(&hk, msg, sig)
		} else {
			hmac.sum(algorithm_hash(alg), sig, msg, hk.secret)
		}
		return .None
	}
	#partial switch alg {
	case .EdDSA:
		ep := key.(Ed25519_Private)
		ed25519.sign(ep.key, msg, sig)
		return .None
	case .ES256, .ES384:
		ek := key.(Ecdsa_Private)
		if !ecdsa.sign_raw(ek.key, algorithm_hash(alg), msg, sig, true) {
			return .Invalid_Key
		}
		return .None
	case .RS256, .RS384, .RS512:
		rk := key.(Rsa_Private)
		if !rsa.sign_pkcs1(rk.key, algorithm_hash(alg), msg, sig) {
			return .Invalid_Key
		}
		return .None
	case .PS256, .PS384, .PS512:
		rk := key.(Rsa_Private)
		h := algorithm_hash(alg)
		if !rsa.sign_pss(rk.key, h, hash.DIGEST_SIZES[h], msg, sig) {
			return .Invalid_Key
		}
		return .None
	}
	return .Unsupported_Algorithm
}

@(private="file", require_results)
sign_with_header :: proc(dst: []u8, alg: Algorithm, key: Key, header_json: []u8, payload_json: []u8) -> (n: int, err: Error) {
	sig_len, serr := signature_size(alg, key)
	if serr != .None { return 0, serr }
	hb_len := b64url_encoded_len(len(header_json))
	pb_len := b64url_encoded_len(len(payload_json))
	sb_len := b64url_encoded_len(sig_len)
	total := hb_len + 1 + pb_len + 1 + sb_len
	if len(dst) < total { return 0, .Buffer_Too_Small }
	pos, e1 := b64url_encode(dst, header_json)
	if e1 != .None { return 0, e1 }
	dst[pos] = '.'
	pos += 1
	pn, e2 := b64url_encode(dst[pos:], payload_json)
	if e2 != .None { return 0, e2 }
	pos += pn
	msg := dst[:pos]
	dst[pos] = '.'
	pos += 1
	sig_buf: [rsa.MODULUS_MAX_SIZE >> 3]u8 = ---
	sig := sig_buf[:sig_len]
	defer mem.zero_explicit(&sig_buf, size_of(sig_buf))
	if rerr := sign_raw_bytes(alg, key, msg, sig); rerr != .None {
		return 0, rerr
	}
	sn, e3 := b64url_encode(dst[pos:], sig)
	if e3 != .None { return 0, e3 }
	return pos + sn, .None
}

// sign_into writes a compact JWS directly into dst with zero heap allocations.
@(require_results)
sign_into :: proc(dst: []u8, alg: Algorithm, key: Key, payload_json: []u8, kid := "") -> (n: int, err: Error) {
	header_buf: [1024]u8 = ---
	header_json, herr := header_json_into(header_buf[:], alg, kid)
	if herr != .None { return 0, herr }
	return sign_with_header(dst, alg, key, header_buf[:header_json], payload_json)
}

// sign_payload signs an arbitrary JSON payload and returns an owned token string.
@(require_results)
sign_payload :: proc(
	alg: Algorithm,
	key: Key,
	payload_json: []u8,
	kid := "",
	allocator := context.allocator,
) -> (string, Error) {
	header_buf: [1024]u8 = ---
	header_json, herr := header_json_into(header_buf[:], alg, kid)
	if herr != .None { return "", herr }
	sig_len, serr := signature_size(alg, key)
	if serr != .None { return "", serr }
	total := b64url_encoded_len(header_json) + 1 +
		b64url_encoded_len(len(payload_json)) + 1 +
		b64url_encoded_len(sig_len)
	out, aerr := make([]u8, total, allocator)
	if aerr != nil { return "", .Out_Of_Memory }
	n, err := sign_with_header(out, alg, key, header_buf[:header_json], payload_json)
	if err != .None {
		delete(out, allocator)
		return "", err
	}
	return string(out[:n]), .None
}

// sign_claims serializes registered claims to JSON and signs them.
@(require_results)
sign_claims :: proc(
	alg: Algorithm,
	key: Key,
	claims: Claims,
	kid := "",
	allocator := context.allocator,
) -> (string, Error) {
	payload, perr := claims_json(claims, allocator)
	if perr != .None { return "", perr }
	defer delete(payload, allocator)
	return sign_payload(alg, key, payload, kid, allocator)
}
