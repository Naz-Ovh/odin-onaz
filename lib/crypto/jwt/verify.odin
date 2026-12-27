// JWT verification: zero-allocation verify_into hot path, owned verify(), and unmarshal.
package jwt

import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:crypto/rsa"
import "core:crypto/sha2"
import "core:mem"
import "core:strings"
import "core:time"
import njson "onaz:encoding/njson"

@(private="file")
String_Arena :: struct {
	buf: []u8,
	pos: int,
}

@(private="file", require_results)
arena_copy :: proc(a: ^String_Arena, s: string) -> (string, Error) {
	if len(s) == 0 { return "", .None }
	if a == nil || len(s) > len(a.buf) - a.pos { return "", .Buffer_Too_Small }
	start := a.pos
	copy(a.buf[start:start + len(s)], s)
	a.pos = start + len(s)
	return transmute(string)a.buf[start:start + len(s)], .None
}

@(private="file", require_results)
split_token :: proc(token: string) -> (header_b64, payload_b64, sig_b64: string, err: Error) {
	p1, p2 := -1, -1
	for i in 0 ..< len(token) {
		if token[i] != '.' { continue }
		if p1 < 0 {
			p1 = i
		} else if p2 < 0 {
			p2 = i
		} else {
			return "", "", "", .Malformed_Token
		}
	}
	if p1 <= 0 || p2 <= p1 + 1 || p2 >= len(token) - 1 {
		return "", "", "", .Malformed_Token
	}
	return token[:p1], token[p1 + 1:p2], token[p2 + 1:], .None
}

@(private="file", require_results)
parse_header_json :: proc(
	src: []u8,
	scratch: ^[dynamic]u8,
	esc: ^String_Arena,
) -> (Header, Error) {
	c := njson.cursor_init(src)
	if e := njson.cursor_enter_object(&c); e.code != .None { return {}, .Invalid_Header }
	h: Header
	found_alg := false
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, scratch)
		if ferr.code != .None { return {}, .Invalid_Header }
		if !has_more { break }
		switch key {
		case "alg":
			s, escaped, serr := njson.cursor_read_string(&c, scratch)
			if serr.code != .None { return {}, .Invalid_Header }
			if escaped {
				aerr: Error
				s, aerr = arena_copy(esc, s)
				if aerr != .None { return {}, .Invalid_Header }
			}
			alg, ok := parse_algorithm(s)
			if !ok { return {}, .Unsupported_Algorithm }
			h.alg = alg
			found_alg = true
		case "typ":
			s, escaped, serr := njson.cursor_read_string(&c, scratch)
			if serr.code != .None { return {}, .Invalid_Header }
			if escaped {
				var_err: Error
				s, var_err = arena_copy(esc, s)
				if var_err != .None { return {}, var_err }
			}
			h.typ = s
		case "kid":
			s, escaped, serr := njson.cursor_read_string(&c, scratch)
			if serr.code != .None { return {}, .Invalid_Header }
			if escaped {
				var_err: Error
				s, var_err = arena_copy(esc, s)
				if var_err != .None { return {}, var_err }
			}
			h.kid = s
		case:
			if e := njson.cursor_skip(&c); e.code != .None { return {}, .Invalid_Header }
		}
	}
	if e := njson.cursor_finish_trailing(&c); e.code != .None { return {}, .Invalid_Header }
	if !found_alg { return {}, .Invalid_Header }
	return h, .None
}

@(private="file", require_results)
read_claim_string :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
	tail: ^String_Arena,
) -> (string, Error) {
	s, escaped, serr := njson.cursor_read_string(c, scratch)
	if serr.code != .None {
		if serr.code == .No_Mem { return "", .Buffer_Too_Small }
		return "", .Invalid_Payload
	}
	if escaped {
		return arena_copy(tail, s)
	}
	return s, .None
}

@(private="file", require_results)
parse_aud :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
	tail: ^String_Arena,
	audience: string,
	claims: ^Claims,
	aud_matched: ^bool,
) -> Error {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return .Invalid_Payload }
	if kind == .Array {
		if e := njson.cursor_enter_array(c); e.code != .None { return .Invalid_Payload }
		first := true
		have_first := false
		for {
			more, e := njson.cursor_next_elem(c, &first)
			if e.code != .None { return .Invalid_Payload }
			if !more { break }
			s, escaped, serr := njson.cursor_read_string(c, scratch)
			if serr.code != .None { return .Invalid_Payload }
			if audience != "" && s == audience {
				aud_matched^ = true
			}
			if !have_first {
				if escaped {
					copied, cerr := arena_copy(tail, s)
					if cerr != .None { return cerr }
					claims.aud = copied
				} else {
					claims.aud = s
				}
				have_first = true
			}
		}
		return .None
	}
	s, err := read_claim_string(c, scratch, tail)
	if err != .None { return err }
	claims.aud = s
	if audience != "" && s == audience {
		aud_matched^ = true
	}
	return .None
}

@(private="file", require_results)
parse_claims_json :: proc(
	src: []u8,
	audience: string,
	scratch: ^[dynamic]u8,
	tail: ^String_Arena,
) -> (Claims, bool, Error) {
	c := njson.cursor_init(src)
	if e := njson.cursor_enter_object(&c); e.code != .None { return {}, false, .Invalid_Payload }
	claims: Claims
	aud_matched := false
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, scratch)
		if ferr.code != .None { return {}, false, .Invalid_Payload }
		if !has_more { break }
		switch key {
		case "iss":
			s, err := read_claim_string(&c, scratch, tail)
			if err != .None { return {}, false, err }
			claims.iss = s
		case "sub":
			s, err := read_claim_string(&c, scratch, tail)
			if err != .None { return {}, false, err }
			claims.sub = s
		case "aud":
			if err := parse_aud(&c, scratch, tail, audience, &claims, &aud_matched); err != .None {
				return {}, false, err
			}
		case "jti":
			s, err := read_claim_string(&c, scratch, tail)
			if err != .None { return {}, false, err }
			claims.jti = s
		case "exp":
			v, err := njson.cursor_read_i64(&c)
			if err.code != .None { return {}, false, .Invalid_Payload }
			claims.exp = v
			claims.has_exp = true
		case "nbf":
			v, err := njson.cursor_read_i64(&c)
			if err.code != .None { return {}, false, .Invalid_Payload }
			claims.nbf = v
			claims.has_nbf = true
		case "iat":
			v, err := njson.cursor_read_i64(&c)
			if err.code != .None { return {}, false, .Invalid_Payload }
			claims.iat = v
			claims.has_iat = true
		case:
			if e := njson.cursor_skip(&c); e.code != .None { return {}, false, .Invalid_Payload }
		}
	}
	if e := njson.cursor_finish_trailing(&c); e.code != .None { return {}, false, .Invalid_Payload }
	return claims, aud_matched, .None
}

@(private="file", require_results)
validate_claims :: proc(claims: Claims, aud_matched: bool, opts: Verify_Options) -> Error {
	now := opts.now_unix
	if now == 0 {
		now = time.time_to_unix(time.now())
	}
	if opts.issuer != "" && claims.iss != opts.issuer { return .Invalid_Issuer }
	if opts.subject != "" && claims.sub != opts.subject { return .Invalid_Subject }
	if opts.audience != "" && !aud_matched { return .Invalid_Audience }
	if opts.require_exp && !claims.has_exp { return .Invalid_Payload }
	if opts.validate_exp && claims.has_exp {
		if i128(now) - i128(opts.leeway_sec) >= i128(claims.exp) { return .Expired }
	}
	if opts.validate_nbf && claims.has_nbf {
		if i128(now) + i128(opts.leeway_sec) < i128(claims.nbf) { return .Not_Yet_Valid }
	}
	return .None
}

@(private="file", require_results)
verify_signature :: proc(alg: Algorithm, key: Key, msg, sig: []u8) -> Error {
	if is_hmac(alg) {
		hk, ok := key.(Hmac_Key)
		if !ok { return .Invalid_Key }
		h := algorithm_hash(alg)
		if len(sig) != hash.DIGEST_SIZES[h] { return .Invalid_Signature }
		if alg == .HS256 && !sha2.is_hardware_accelerated_256() {
			if !hmac_sha256_verify(&hk, msg, sig) { return .Invalid_Signature }
		} else if !hmac.verify(h, sig, msg, hk.secret) {
			return .Invalid_Signature
		}
		return .None
	}
	#partial switch alg {
	case .EdDSA:
		pub: ed25519.Public_Key
		if pk, is_pub := key.(Ed25519_Public); is_pub {
			if pk.key == nil { return .Invalid_Key }
			pub = pk.key^
		} else if sk, is_priv := key.(Ed25519_Private); is_priv {
			if sk.key == nil { return .Invalid_Key }
			ed25519.public_key_set_priv(&pub, sk.key)
		} else {
			return .Invalid_Key
		}
		if len(sig) != ed25519.SIGNATURE_SIZE { return .Invalid_Signature }
		if !ed25519.verify(&pub, msg, sig) { return .Invalid_Signature }
		return .None
	case .ES256, .ES384:
		pub: ecdsa.Public_Key
		if pk, is_pub := key.(Ecdsa_Public); is_pub {
			if pk.key == nil { return .Invalid_Key }
			pub = pk.key^
		} else if sk, is_priv := key.(Ecdsa_Private); is_priv {
			if sk.key == nil { return .Invalid_Key }
			ecdsa.public_key_set_priv(&pub, sk.key)
		} else {
			return .Invalid_Key
		}
		want := ecdsa.Curve.SECP256R1 if alg == .ES256 else ecdsa.Curve.SECP384R1
		if ecdsa.curve(&pub) != want { return .Invalid_Key }
		if !ecdsa.verify_raw(&pub, algorithm_hash(alg), msg, sig) {
			return .Invalid_Signature
		}
		return .None
	case .RS256, .RS384, .RS512, .PS256, .PS384, .PS512:
		pub: rsa.Public_Key
		if pk, is_pub := key.(Rsa_Public); is_pub {
			if pk.key == nil { return .Invalid_Key }
			pub = pk.key^
		} else if sk, is_priv := key.(Rsa_Private); is_priv {
			if sk.key == nil { return .Invalid_Key }
			rsa.public_key_set_priv(&pub, sk.key)
		} else {
			return .Invalid_Key
		}
		h := algorithm_hash(alg)
		valid: bool
		if is_rsa_pkcs1(alg) {
			valid = rsa.verify_pkcs1(&pub, h, msg, sig)
		} else {
			valid = rsa.verify_pss(&pub, h, hash.DIGEST_SIZES[h], msg, sig)
		}
		if !valid { return .Invalid_Signature }
		return .None
	}
	return .Unsupported_Algorithm
}

@(private="file", require_results)
verify_core :: proc(
	token: string,
	expected_alg: Algorithm,
	key: Key,
	payload_buf: []u8,
	opts: Verify_Options,
	header_storage: []u8,
	sig_storage: []u8,
) -> (header: Header, claims: Claims, payload_json: []u8, err: Error) {
	hs, ps, ss, serr := split_token(token)
	if serr != .None { return {}, {}, nil, serr }
	hd_len, herr := b64url_decode(header_storage, hs)
	if herr != .None { return {}, {}, nil, herr }
	sd_len, sderr := b64url_decode(sig_storage, ss)
	if sderr == .Buffer_Too_Small { return {}, {}, nil, .Invalid_Signature }
	if sderr != .None { return {}, {}, nil, sderr }
	stack_mem: [1024]u8 = ---
	stack: mem.Stack
	mem.stack_init(&stack, stack_mem[:])
	scratch := [dynamic]u8{}
	scratch.allocator = mem.stack_allocator(&stack)
	defer delete(scratch)
	esc_mem: [1024]u8 = ---
	esc := String_Arena{buf = esc_mem[:]}
	hdr, pherr := parse_header_json(header_storage[:hd_len], &scratch, &esc)
	if pherr != .None { return {}, {}, nil, pherr }
	if hdr.alg != expected_alg { return {}, {}, nil, .Algorithm_Mismatch }
	msg := transmute([]u8)token[:len(token) - len(ss) - 1]
	if verr := verify_signature(expected_alg, key, msg, sig_storage[:sd_len]); verr != .None {
		return {}, {}, nil, verr
	}
	pd_len, pderr := b64url_decode(payload_buf, ps)
	if pderr != .None { return {}, {}, nil, pderr }
	payload_json = payload_buf[:pd_len]
	tail := String_Arena{buf = payload_buf, pos = pd_len}
	hdr.typ, err = arena_copy(&tail, hdr.typ)
	if err != .None { return {}, {}, nil, err }
	hdr.kid, err = arena_copy(&tail, hdr.kid)
	if err != .None { return {}, {}, nil, err }
	parsed_claims, aud_matched, cerr := parse_claims_json(payload_json, opts.audience, &scratch, &tail)
	if cerr != .None { return {}, {}, nil, cerr }
	if verr := validate_claims(parsed_claims, aud_matched, opts); verr != .None {
		return {}, {}, nil, verr
	}
	return hdr, parsed_claims, payload_json, .None
}

// verify_into verifies a token with zero heap allocations into caller buffers.
@(require_results)
verify_into :: proc(
	token: string,
	expected_alg: Algorithm,
	key: Key,
	payload_buf: []u8,
	opts := DEFAULT_VERIFY_OPTIONS,
) -> (header: Header, claims: Claims, payload_json: []u8, err: Error) {
	header_buf: [512]u8 = ---
	sig_buf: [512]u8 = ---
	return verify_core(token, expected_alg, key, payload_buf, opts, header_buf[:], sig_buf[:])
}

@(private="file", require_results)
clone_string :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	if len(s) == 0 { return "", .None }
	out, err := strings.clone(s, allocator)
	if err != nil { return "", .Out_Of_Memory }
	return out, .None
}

@(private="file")
destroy_strings :: proc(vt: ^Verified_Token) {
	alloc := vt._allocator
	if alloc.procedure == nil { alloc = context.allocator }
	if len(vt.header.typ) > 0 { delete(vt.header.typ, alloc) }
	if len(vt.header.kid) > 0 { delete(vt.header.kid, alloc) }
	if len(vt.claims.iss) > 0 { delete(vt.claims.iss, alloc) }
	if len(vt.claims.sub) > 0 { delete(vt.claims.sub, alloc) }
	if len(vt.claims.aud) > 0 { delete(vt.claims.aud, alloc) }
	if len(vt.claims.jti) > 0 { delete(vt.claims.jti, alloc) }
	if vt.payload_json != nil { delete(vt.payload_json, alloc) }
	vt^ = {}
}

// verify verifies a token and returns an owned Verified_Token; destroy it with verified_token_destroy.
@(require_results)
verify :: proc(
	token: string,
	expected_alg: Algorithm,
	key: Key,
	opts := DEFAULT_VERIFY_OPTIONS,
	allocator := context.allocator,
) -> (vt: Verified_Token, err: Error) {
	hs, ps, _, serr := split_token(token)
	if serr != .None { return {}, serr }
	header_len := b64url_decoded_len(len(hs))
	if header_len < 0 { return {}, .Invalid_Base64 }
	payload_len := b64url_decoded_len(len(ps))
	if payload_len < 0 { return {}, .Invalid_Base64 }
	header_buf: [512]u8 = ---
	header_storage: []u8 = header_buf[:]
	if header_len > len(header_storage) {
		hb, aerr := make([]u8, header_len, allocator)
		if aerr != nil { return {}, .Out_Of_Memory }
		defer delete(hb, allocator)
		header_storage = hb
	}
	if payload_len > (max(int) - header_len - 64) / 2 { return {}, .Out_Of_Memory }
	work_len := payload_len * 2 + header_len + 64
	work, werr := make([]u8, work_len, allocator)
	if werr != nil { return {}, .Out_Of_Memory }
	defer delete(work, allocator)
	sig_buf: [512]u8 = ---
	hdr, claims, payload, verr := verify_core(token, expected_alg, key, work, opts, header_storage, sig_buf[:])
	if verr != .None { return {}, verr }
	vt._allocator = allocator
	vt.header.alg = hdr.alg
	vt.header.typ, err = clone_string(hdr.typ, allocator)
	if err != .None { return {}, err }
	vt.header.kid, err = clone_string(hdr.kid, allocator)
	if err != .None {
		delete(vt.header.typ, allocator)
		return {}, err
	}
	vt.claims.iss, err = clone_string(claims.iss, allocator)
	if err != .None { destroy_strings(&vt); return {}, err }
	vt.claims.sub, err = clone_string(claims.sub, allocator)
	if err != .None { destroy_strings(&vt); return {}, err }
	vt.claims.aud, err = clone_string(claims.aud, allocator)
	if err != .None { destroy_strings(&vt); return {}, err }
	vt.claims.jti, err = clone_string(claims.jti, allocator)
	if err != .None { destroy_strings(&vt); return {}, err }
	vt.claims.exp = claims.exp
	vt.claims.nbf = claims.nbf
	vt.claims.iat = claims.iat
	vt.claims.has_exp = claims.has_exp
	vt.claims.has_nbf = claims.has_nbf
	vt.claims.has_iat = claims.has_iat
	pout, perr := make([]u8, len(payload), allocator)
	if perr != nil { destroy_strings(&vt); return {}, .Out_Of_Memory }
	copy(pout, payload)
	vt.payload_json = pout
	return vt, .None
}

// verified_token_destroy releases all memory owned by a Verified_Token.
verified_token_destroy :: proc(vt: ^Verified_Token) {
	if vt == nil { return }
	destroy_strings(vt)
}

// verify_unmarshal verifies a token and decodes its payload into a custom struct.
@(require_results)
verify_unmarshal :: proc(
	token: string,
	expected_alg: Algorithm,
	key: Key,
	dst: ^$T,
	opts := DEFAULT_VERIFY_OPTIONS,
	allocator := context.allocator,
) -> (header: Header, err: Error) {
	vt, verr := verify(token, expected_alg, key, opts, allocator)
	if verr != .None { return {}, verr }
	defer verified_token_destroy(&vt)
	uerr := njson.unmarshal(vt.payload_json, dst, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None { return {}, .Invalid_Payload }
	h := Header{alg = vt.header.alg}
	h.typ, err = clone_string(vt.header.typ, allocator)
	if err != .None { return {}, err }
	h.kid, err = clone_string(vt.header.kid, allocator)
	if err != .None {
		delete(h.typ, allocator)
		return {}, err
	}
	return h, .None
}

// unverified_header_into reads an untrusted header for key selection; it does not verify the token.
@(require_results)
unverified_header_into :: proc(token: string, buf: []u8) -> (header: Header, err: Error) {
	hs, _, _, split_err := split_token(token)
	if split_err != .None { return {}, split_err }
	header_mem: [512]u8
	n, decode_err := b64url_decode(header_mem[:], hs)
	if decode_err != .None { return {}, decode_err }
	stack_mem: [1024]u8
	stack: mem.Stack
	mem.stack_init(&stack, stack_mem[:])
	scratch := [dynamic]u8{}
	scratch.allocator = mem.stack_allocator(&stack)
	defer delete(scratch)
	esc_mem: [1024]u8
	esc := String_Arena{buf = esc_mem[:]}
	h, parse_err := parse_header_json(header_mem[:n], &scratch, &esc)
	if parse_err != .None { return {}, parse_err }
	tail := String_Arena{buf = buf}
	h.kid, err = arena_copy(&tail, h.kid)
	if err != .None { return {}, err }
	h.typ, err = arena_copy(&tail, h.typ)
	if err != .None { return {}, err }
	return h, .None
}
