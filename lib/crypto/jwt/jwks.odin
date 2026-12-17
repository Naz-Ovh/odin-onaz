// RFC 7517 JWKS parsing, lookup, and JWK-to-Key conversion.
package jwt

import "base:runtime"
import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/rsa"
import "core:strings"
import njson "onaz:encoding/njson"

@(private="file")
Jwk_Raw :: struct {
	kid: string,
	kty: string,
	alg: string,
	crv: string,
	k:   string,
	x:   string,
	y:   string,
	n:   string,
	e:   string,
}

@(private="file")
free_jwk_raw :: proc(r: ^Jwk_Raw, allocator: runtime.Allocator) {
	if len(r.kid) > 0 { delete(r.kid, allocator) }
	if len(r.kty) > 0 { delete(r.kty, allocator) }
	if len(r.alg) > 0 { delete(r.alg, allocator) }
	if len(r.crv) > 0 { delete(r.crv, allocator) }
	if len(r.k) > 0 { delete(r.k, allocator) }
	if len(r.x) > 0 { delete(r.x, allocator) }
	if len(r.y) > 0 { delete(r.y, allocator) }
	if len(r.n) > 0 { delete(r.n, allocator) }
	if len(r.e) > 0 { delete(r.e, allocator) }
	r^ = {}
}

@(private="file", require_results)
jwk_read_string :: proc(c: ^njson.Cursor, allocator: runtime.Allocator) -> (string, Error) {
	s, err := njson.cursor_read_string_alloc(c, allocator, true)
	if err.code != .None {
		if err.code == .No_Mem { return "", .Out_Of_Memory }
		return "", .Invalid_Payload
	}
	return s, .None
}

@(private="file", require_results)
jwk_clone :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 { return "", .None }
	out, err := strings.clone(s, allocator)
	if err != nil { return "", .Out_Of_Memory }
	return out, .None
}

@(private="file")
destroy_jwk :: proc(j: ^Jwk, allocator: runtime.Allocator) {
	if len(j.kid) > 0 { delete(j.kid, allocator) }
	if len(j.alg) > 0 { delete(j.alg, allocator) }
	if len(j.kty) > 0 { delete(j.kty, allocator) }
	if j._oct != nil { delete(j._oct, allocator) }
	if j._ed != nil { free(j._ed, allocator) }
	if j._ec != nil { free(j._ec, allocator) }
	if j._rsa != nil { free(j._rsa, allocator) }
	j^ = {}
}

@(private="file", require_results)
jwk_decode_alloc :: proc(s: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	need := b64url_decoded_len(len(s))
	if need < 0 { return nil, .Invalid_Base64 }
	out, aerr := make([]u8, need, allocator)
	if aerr != nil { return nil, .Out_Of_Memory }
	n, derr := b64url_decode(out, s)
	if derr != .None {
		delete(out, allocator)
		if derr == .Buffer_Too_Small { return nil, .Invalid_Base64 }
		return nil, derr
	}
	return out[:n], .None
}

@(private="file", require_results)
jwk_build_oct :: proc(r: ^Jwk_Raw, jwk: ^Jwk, allocator: runtime.Allocator) -> Error {
	if r.k == "" { return .Invalid_Key }
	key, err := jwk_decode_alloc(r.k, allocator)
	if err != .None { return err }
	if len(key) == 0 {
		delete(key, allocator)
		return .Invalid_Key
	}
	jwk._kind = .Oct
	jwk._oct = key
	return .None
}

@(private="file", require_results)
jwk_build_okp :: proc(r: ^Jwk_Raw, jwk: ^Jwk, allocator: runtime.Allocator) -> Error {
	if r.crv != "Ed25519" { return .Invalid_Key }
	raw, err := jwk_decode_alloc(r.x, allocator)
	if err != .None { return err }
	defer delete(raw, allocator)
	if len(raw) != ed25519.PUBLIC_KEY_SIZE { return .Invalid_Key }
	pub, aerr := new(ed25519.Public_Key, allocator)
	if aerr != nil { return .Out_Of_Memory }
	if !ed25519.public_key_set_bytes(pub, raw) {
		free(pub, allocator)
		return .Invalid_Key
	}
	jwk._kind = .Okp
	jwk._ed = pub
	return .None
}

@(private="file", require_results)
jwk_decode_coord :: proc(s: string, dst: []u8) -> Error {
	tmp: [64]u8 = ---
	need := b64url_decoded_len(len(s))
	if need <= 0 || need > len(tmp) || need > len(dst) { return .Invalid_Key }
	n, err := b64url_decode(tmp[:need], s)
	if err != .None { return .Invalid_Key }
	for i in 0 ..< len(dst) { dst[i] = 0 }
	copy(dst[len(dst) - n:], tmp[:n])
	return .None
}

@(private="file", require_results)
jwk_build_ec :: proc(r: ^Jwk_Raw, jwk: ^Jwk, allocator: runtime.Allocator) -> Error {
	curve: ecdsa.Curve
	coord_len: int
	switch r.crv {
	case "P-256":
		curve = .SECP256R1
		coord_len = 32
	case "P-384":
		curve = .SECP384R1
		coord_len = 48
	case:
		return .Invalid_Key
	}
	sec: [1 + 2 * 48]u8 = ---
	sec[0] = 0x04
	x := sec[1:1 + coord_len]
	y := sec[1 + coord_len:1 + 2 * coord_len]
	if err := jwk_decode_coord(r.x, x); err != .None { return err }
	if err := jwk_decode_coord(r.y, y); err != .None { return err }
	pub, aerr := new(ecdsa.Public_Key, allocator)
	if aerr != nil { return .Out_Of_Memory }
	if !ecdsa.public_key_set_bytes(pub, curve, sec[:1 + 2 * coord_len]) {
		free(pub, allocator)
		return .Invalid_Key
	}
	jwk._kind = .Ec
	jwk._curve = curve
	jwk._ec = pub
	return .None
}

@(private="file", require_results)
jwk_build_rsa :: proc(r: ^Jwk_Raw, jwk: ^Jwk, allocator: runtime.Allocator) -> Error {
	nbytes, nerr := jwk_decode_alloc(r.n, allocator)
	if nerr != .None { return nerr }
	defer delete(nbytes, allocator)
	ebytes, eerr := jwk_decode_alloc(r.e, allocator)
	if eerr != .None { return eerr }
	defer delete(ebytes, allocator)
	pub, aerr := new(rsa.Public_Key, allocator)
	if aerr != nil { return .Out_Of_Memory }
	if !rsa.public_key_set_bytes(pub, nbytes, ebytes) {
		free(pub, allocator)
		return .Invalid_Key
	}
	jwk._kind = .Rsa
	jwk._rsa = pub
	return .None
}

@(private="file", require_results)
parse_jwk_object :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
	allocator: runtime.Allocator,
) -> (Jwk, Error) {
	if e := njson.cursor_enter_object(c); e.code != .None { return {}, .Invalid_Payload }
	r: Jwk_Raw
	defer free_jwk_raw(&r, allocator)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, scratch)
		if ferr.code != .None { return {}, .Invalid_Payload }
		if !has_more { break }
		switch key {
		case "kid", "kty", "alg", "crv", "k", "x", "y", "n", "e":
			s, err := jwk_read_string(c, allocator)
			if err != .None { return {}, err }
			target: ^string
			switch key {
			case "kid": target = &r.kid
			case "kty": target = &r.kty
			case "alg": target = &r.alg
			case "crv": target = &r.crv
			case "k": target = &r.k
			case "x": target = &r.x
			case "y": target = &r.y
			case "n": target = &r.n
			case "e": target = &r.e
			case:
			}
			if len(target^) > 0 { delete(target^, allocator) }
			target^ = s
		case:
			if e := njson.cursor_skip(c); e.code != .None { return {}, .Invalid_Payload }
		}
	}
	jwk: Jwk
	cerr: Error
	jwk.kid, cerr = jwk_clone(r.kid, allocator)
	if cerr != .None { return {}, cerr }
	jwk.alg, cerr = jwk_clone(r.alg, allocator)
	if cerr != .None { destroy_jwk(&jwk, allocator); return {}, cerr }
	jwk.kty, cerr = jwk_clone(r.kty, allocator)
	if cerr != .None { destroy_jwk(&jwk, allocator); return {}, cerr }
	berr: Error
	switch r.kty {
	case "oct":
		berr = jwk_build_oct(&r, &jwk, allocator)
	case "OKP":
		berr = jwk_build_okp(&r, &jwk, allocator)
	case "EC":
		berr = jwk_build_ec(&r, &jwk, allocator)
	case "RSA":
		berr = jwk_build_rsa(&r, &jwk, allocator)
	case:
		berr = .Invalid_Key
	}
	if berr != .None {
		destroy_jwk(&jwk, allocator)
		return {}, berr
	}
	return jwk, .None
}

// jwks_parse parses an RFC 7517 JWKS document and owns all embedded keys.
@(require_results)
jwks_parse :: proc(json_bytes: []u8, allocator := context.allocator) -> (Jwks, Error) {
	c := njson.cursor_init(json_bytes)
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	if e := njson.cursor_enter_object(&c); e.code != .None { return {}, .Invalid_Payload }
	keys: [dynamic]Jwk
	keys.allocator = allocator
	ok := false
	defer if !ok {
		for &k in keys { destroy_jwk(&k, allocator) }
		delete(keys)
	}
	found_keys := false
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None { return {}, .Invalid_Payload }
		if !has_more { break }
		if key == "keys" {
			found_keys = true
			if e := njson.cursor_enter_array(&c); e.code != .None { return {}, .Invalid_Payload }
			afirst := true
			for {
				more, aerr := njson.cursor_next_elem(&c, &afirst)
				if aerr.code != .None { return {}, .Invalid_Payload }
				if !more { break }
				jwk, jerr := parse_jwk_object(&c, &scratch, allocator)
				if jerr != .None { return {}, jerr }
				_, ap := append(&keys, jwk)
				if ap != nil {
					destroy_jwk(&jwk, allocator)
					return {}, .Out_Of_Memory
				}
			}
		} else {
			if e := njson.cursor_skip(&c); e.code != .None { return {}, .Invalid_Payload }
		}
	}
	if e := njson.cursor_finish_trailing(&c); e.code != .None { return {}, .Invalid_Payload }
	if !found_keys { return {}, .Invalid_Payload }
	out_keys, oerr := make([]Jwk, len(keys), allocator)
	if oerr != nil { return {}, .Out_Of_Memory }
	copy(out_keys, keys[:])
	ok = true
	delete(keys)
	return Jwks{keys = out_keys, _allocator = allocator}, .None
}

// jwks_destroy frees all strings and key material owned by a Jwks.
jwks_destroy :: proc(jwks: ^Jwks) {
	if jwks == nil { return }
	alloc := jwks._allocator
	if alloc.procedure == nil { alloc = context.allocator }
	for &jwk in jwks.keys {
		destroy_jwk(&jwk, alloc)
	}
	delete(jwks.keys, alloc)
	jwks^ = {}
}

// jwks_find_kid returns the first JWK with the matching kid.
@(require_results)
jwks_find_kid :: proc(jwks: ^Jwks, kid: string) -> (jwk: Jwk, found: bool) {
	if jwks == nil { return {}, false }
	for k in jwks.keys {
		if k.kid == kid { return k, true }
	}
	return {}, false
}

// jwk_to_verify_key converts a parsed JWK into a verify Key and algorithm.
@(require_results)
jwk_to_verify_key :: proc(jwk: Jwk) -> (key: Key, alg: Algorithm, err: Error) {
	#partial switch jwk._kind {
	case .Oct:
		if len(jwk._oct) == 0 { return {}, .HS256, .Invalid_Key }
		alg = .HS256
		if jwk.alg != "" {
			a, ok := parse_algorithm(jwk.alg)
			if !ok || !is_hmac(a) { return {}, .HS256, .Invalid_Key }
			alg = a
		}
		return Key(Hmac_Key{secret = jwk._oct}), alg, .None
	case .Okp:
		if jwk._ed == nil { return {}, .EdDSA, .Invalid_Key }
		if jwk.alg != "" {
			a, ok := parse_algorithm(jwk.alg)
			if !ok || a != .EdDSA { return {}, .EdDSA, .Invalid_Key }
		}
		return Key(Ed25519_Public{key = jwk._ed}), .EdDSA, .None
	case .Ec:
		if jwk._ec == nil { return {}, .ES256, .Invalid_Key }
		base: Algorithm = .ES256 if jwk._curve == ecdsa.Curve.SECP256R1 else .ES384
		alg = base
		if jwk.alg != "" {
			a, ok := parse_algorithm(jwk.alg)
			if !ok || a != base { return {}, base, .Invalid_Key }
			alg = a
		}
		return Key(Ecdsa_Public{key = jwk._ec}), alg, .None
	case .Rsa:
		if jwk._rsa == nil { return {}, .RS256, .Invalid_Key }
		alg = .RS256
		if jwk.alg != "" {
			a, ok := parse_algorithm(jwk.alg)
			if !ok || !(is_rsa_pkcs1(a) || is_rsa_pss(a)) { return {}, .RS256, .Invalid_Key }
			alg = a
		}
		return Key(Rsa_Public{key = jwk._rsa}), alg, .None
	}
	return {}, .HS256, .Invalid_Key
}
