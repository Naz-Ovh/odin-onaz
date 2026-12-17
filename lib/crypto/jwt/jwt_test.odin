#+build !freestanding
#+build !js
// Tests for onaz:crypto/jwt: algorithms, RFC vectors, attacks, claims, JWKS, memory.
package jwt

import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/hmac"
import "core:crypto/rsa"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

@(private="file")
b :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private="file")
hmac_key :: proc(secret: []u8) -> Key {
	return Key(Hmac_Key{secret = secret})
}

@(private="file")
base_opts :: proc(now: i64) -> Verify_Options {
	opts := DEFAULT_VERIFY_OPTIONS
	opts.now_unix = now
	return opts
}

@(test)
test_hs_algorithms_roundtrip :: proc(t: ^testing.T) {
	secret := b("hs-secret-key-for-jwt-test-suite-0123456789")
	other := b("wrong-secret-key-for-jwt-test-suite-0123456789")
	claims := Claims{
		iss = "issuer",
		sub = "subject",
		aud = "aud",
		jti = "id-1",
		exp = 2000,
		nbf = 1000,
		iat = 900,
		has_exp = true,
		has_nbf = true,
		has_iat = true,
	}
	opts := base_opts(1500)
	opts.issuer = "issuer"
	opts.audience = "aud"
	opts.subject = "subject"
	for alg in ([]Algorithm{Algorithm.HS256, Algorithm.HS384, Algorithm.HS512}) {
		tok, err := sign_claims(alg, hmac_key(secret), claims, "kid-hs")
		testing.expect_value(t, err, Error.None)
		defer delete(tok)
		vt, verr := verify(tok, alg, hmac_key(secret), opts)
		testing.expect_value(t, verr, Error.None)
		testing.expect_value(t, vt.header.alg, alg)
		testing.expect_value(t, vt.header.typ, "JWT")
		testing.expect_value(t, vt.header.kid, "kid-hs")
		testing.expect_value(t, vt.claims.iss, "issuer")
		testing.expect_value(t, vt.claims.sub, "subject")
		testing.expect_value(t, vt.claims.aud, "aud")
		testing.expect_value(t, vt.claims.jti, "id-1")
		testing.expect_value(t, vt.claims.exp, i64(2000))
		testing.expect_value(t, vt.claims.nbf, i64(1000))
		testing.expect_value(t, vt.claims.has_exp, true)
		verified_token_destroy(&vt)
		payload_buf: [512]u8 = ---
		_, _, _, ierr := verify_into(tok, .HS512 if alg != .HS512 else .HS256, hmac_key(secret), payload_buf[:], opts)
		testing.expect_value(t, ierr, Error.Algorithm_Mismatch)
		_, _, _, kerr := verify_into(tok, alg, hmac_key(other), payload_buf[:], opts)
		testing.expect_value(t, kerr, Error.Invalid_Signature)
		short: [4]u8 = ---
		_, serr := sign_into(short[:], alg, hmac_key(secret), b(`{"a":1}`))
		testing.expect_value(t, serr, Error.Buffer_Too_Small)
	}
}

@(test)
test_hs256_fast_hmac_matches_stdlib :: proc(t: ^testing.T) {
	short := b("short-key-for-hmac-fast-path")
	long_raw: [80]u8 = ---
	for i in 0 ..< len(long_raw) { long_raw[i] = u8(i * 3 + 1) }
	msg := b("eyJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJqd2oiLCJleHAiOjIwMDB9")
	for secret in ([2][]u8{short, long_raw[:]}) {
		want: [32]u8
		hmac.sum(.SHA256, want[:], msg, secret)
		k := Hmac_Key{secret = secret}
		got: [32]u8
		hmac_sha256_sum(&k, msg, got[:])
		testing.expect_value(t, string(got[:]), string(want[:]))
		got2: [32]u8 = ---
		pk := hmac_key_prepare(secret)
		hmac_sha256_sum(&pk, msg, got2[:])
		testing.expect_value(t, string(got2[:]), string(want[:]))
		tok, err := sign_payload(.HS256, Key(pk), b(`{"iss":"jwk","exp":2000}`), "")
		testing.expect_value(t, err, Error.None)
		payload_buf: [256]u8 = ---
		_, _, _, verr := verify_into(tok, .HS256, Key(pk), payload_buf[:], base_opts(1500))
		testing.expect_value(t, verr, Error.None)
		delete(tok)
	}
}

@(test)
test_rfc7515_hs256_vector :: proc(t: ^testing.T) {
	key_bytes: [64]u8 = ---
	key_b64 := "AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow"
	kn, kerr := b64url_decode(key_bytes[:], key_b64)
	testing.expect_value(t, kerr, Error.None)
	token := "eyJ0eXAiOiJKV1QiLA0KICJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ.dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
	opts := base_opts(1300819000)
	vt, err := verify(token, .HS256, hmac_key(key_bytes[:kn]), opts)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, vt.header.alg, .HS256)
	testing.expect_value(t, vt.header.typ, "JWT")
	testing.expect_value(t, vt.claims.iss, "joe")
	testing.expect_value(t, vt.claims.exp, i64(1300819380))
	testing.expect_value(t, vt.claims.has_exp, true)
	verified_token_destroy(&vt)
}

@(private="file")
make_ed_keys :: proc(seed_byte: u8) -> (ed25519.Private_Key, ed25519.Public_Key) {
	seed: [32]u8
	for i in 0 ..< 32 { seed[i] = seed_byte + u8(i) }
	priv: ed25519.Private_Key
	pub: ed25519.Public_Key
	assert(ed25519.private_key_set_bytes(&priv, seed[:]))
	ed25519.public_key_set_priv(&pub, &priv)
	return priv, pub
}

@(test)
test_eddsa_roundtrip_and_tamper :: proc(t: ^testing.T) {
	priv, pub := make_ed_keys(1)
	_, wrong_pub := make_ed_keys(200)
	claims := Claims{iss = "ed-iss", sub = "ed-sub", exp = 2000, has_exp = true}
	opts := base_opts(1500)
	opts.issuer = "ed-iss"
	tok, err := sign_claims(.EdDSA, Key(Ed25519_Private{key = &priv}), claims, "ed-kid")
	testing.expect_value(t, err, Error.None)
	defer delete(tok)
	keys: [2]Key
	keys[0] = Key(Ed25519_Public{key = &pub})
	keys[1] = Key(Ed25519_Private{key = &priv})
	for key in keys {
		payload_buf: [512]u8 = ---
		hdr, cl, _, verr := verify_into(tok, .EdDSA, key, payload_buf[:], opts)
		testing.expect_value(t, verr, Error.None)
		testing.expect_value(t, hdr.kid, "ed-kid")
		testing.expect_value(t, cl.sub, "ed-sub")
	}
	payload_buf: [512]u8 = ---
	_, _, _, werr := verify_into(tok, .EdDSA, Key(Ed25519_Public{key = &wrong_pub}), payload_buf[:], opts)
	testing.expect_value(t, werr, Error.Invalid_Signature)
	tampered := transmute([]u8)tok
	tampered[len(tampered) - 1] = 'A' if tampered[len(tampered) - 1] != 'A' else 'B'
	_, _, _, terr := verify_into(tok, .EdDSA, Key(Ed25519_Public{key = &pub}), payload_buf[:], opts)
	testing.expect_value(t, terr, Error.Invalid_Signature)
}

@(test)
test_ecdsa_roundtrip :: proc(t: ^testing.T) {
	for alg in ([]Algorithm{Algorithm.ES256, Algorithm.ES384}) {
		curve := ecdsa.Curve.SECP256R1 if alg == .ES256 else ecdsa.Curve.SECP384R1
		priv: ecdsa.Private_Key
		testing.expect(t, ecdsa.private_key_generate(&priv, curve))
		pub: ecdsa.Public_Key
		ecdsa.public_key_set_priv(&pub, &priv)
		claims := Claims{iss = "ec", exp = 2000, has_exp = true}
		tok, err := sign_claims(alg, Key(Ecdsa_Private{key = &priv}), claims, "ec-kid")
		testing.expect_value(t, err, Error.None)
		defer delete(tok)
		payload_buf: [512]u8 = ---
		hdr, cl, _, verr := verify_into(tok, alg, Key(Ecdsa_Public{key = &pub}), payload_buf[:], base_opts(1500))
		testing.expect_value(t, verr, Error.None)
		testing.expect_value(t, hdr.kid, "ec-kid")
		testing.expect_value(t, cl.iss, "ec")
		_, _, _, pverr := verify_into(tok, alg, Key(Ecdsa_Private{key = &priv}), payload_buf[:], base_opts(1500))
		testing.expect_value(t, pverr, Error.None)
		tampered := transmute([]u8)tok
		tampered[len(tampered) - 2] = 'A' if tampered[len(tampered) - 2] != 'A' else 'B'
		_, _, _, terr := verify_into(tok, alg, Key(Ecdsa_Public{key = &pub}), payload_buf[:], base_opts(1500))
		testing.expect_value(t, terr, Error.Invalid_Signature)
	}
	// Curve/algorithm mismatch is rejected.
	p256: ecdsa.Private_Key
	testing.expect(t, ecdsa.private_key_generate(&p256, .SECP256R1))
	_, mism := sign_payload(.ES384, Key(Ecdsa_Private{key = &p256}), b(`{}`), "")
	testing.expect_value(t, mism, Error.Invalid_Key)
}

@(test)
test_rsa_roundtrip :: proc(t: ^testing.T) {
	priv: rsa.Private_Key
	testing.expect(t, rsa.private_key_set_insecure_test(&priv))
	pub: rsa.Public_Key
	rsa.public_key_set_priv(&pub, &priv)
	opts := base_opts(1500)
	for alg in ([]Algorithm{Algorithm.RS256, Algorithm.RS384, Algorithm.RS512, Algorithm.PS256, Algorithm.PS384, Algorithm.PS512}) {
		claims := Claims{iss = "rsa", sub = "rsa-sub", exp = 2000, has_exp = true}
		tok, err := sign_claims(alg, Key(Rsa_Private{key = &priv}), claims, "rsa-kid")
		testing.expect_value(t, err, Error.None)
		defer delete(tok)
		payload_buf: [1024]u8 = ---
		hdr, cl, _, verr := verify_into(tok, alg, Key(Rsa_Public{key = &pub}), payload_buf[:], opts)
		testing.expect_value(t, verr, Error.None)
		testing.expect_value(t, hdr.kid, "rsa-kid")
		testing.expect_value(t, cl.iss, "rsa")
		tampered := transmute([]u8)tok
		tampered[len(tampered) - 2] = 'A' if tampered[len(tampered) - 2] != 'A' else 'B'
		_, _, _, terr := verify_into(tok, alg, Key(Rsa_Public{key = &pub}), payload_buf[:], opts)
		testing.expect_value(t, terr, Error.Invalid_Signature)
	}
}

@(test)
test_malformed_and_algorithm_attacks :: proc(t: ^testing.T) {
	secret := b("attack-secret-key-0123456789abcdef")
	opts := base_opts(1500)
	payload_buf: [512]u8 = ---
	bad_tokens := [6]string{"", "a.b", "a.b.c.d", ".a.b", "a..b", "a.b."}
	for tok in bad_tokens {
		_, _, _, err := verify_into(tok, .HS256, hmac_key(secret), payload_buf[:], opts)
		testing.expect_value(t, err, Error.Malformed_Token)
	}
	hdr_none: [64]u8 = ---
	hn, _ := b64url_encode(hdr_none[:], b(`{"alg":"none","typ":"JWT"}`))
	tok_buf: [256]u8 = ---
	none_tok := fmt.bprintf(tok_buf[:], "%s.e30.AA", string(hdr_none[:hn]))
	_, _, _, none_err := verify_into(none_tok, .HS256, hmac_key(secret), payload_buf[:], opts)
	testing.expect_value(t, none_err, Error.Unsupported_Algorithm)
	valid, err := sign_claims(.HS256, hmac_key(secret), Claims{exp = 2000, has_exp = true})
	testing.expect_value(t, err, Error.None)
	defer delete(valid)
	// Padding and invalid characters are rejected before verification.
	pad_tok := "eyJhbGciOiJIUzI1NiJ9=.e30.AA"
	_, _, _, perr := verify_into(pad_tok, .HS256, hmac_key(secret), payload_buf[:], opts)
	testing.expect_value(t, perr, Error.Invalid_Base64)
	bad_sig := "eyJhbGciOiJIUzI1NiJ9.e30.!!"
	_, _, _, berr := verify_into(bad_sig, .HS256, hmac_key(secret), payload_buf[:], opts)
	testing.expect_value(t, berr, Error.Invalid_Base64)
	// HS256 token offered to an RSA expected key is a key-family mismatch.
	rpriv: rsa.Private_Key
	testing.expect(t, rsa.private_key_set_insecure_test(&rpriv))
	rpub: rsa.Public_Key
	rsa.public_key_set_priv(&rpub, &rpriv)
	_, _, _, kerr := verify_into(valid, .HS256, Key(Rsa_Public{key = &rpub}), payload_buf[:], opts)
	testing.expect_value(t, kerr, Error.Invalid_Key)
	// Payload bit flip invalidates signature before claim decoding.
	mut := transmute([]u8)valid
	dot := strings.index_byte(valid, '.')
	mut[dot + 2] = 'A' if mut[dot + 2] != 'A' else 'B'
	_, _, _, merr := verify_into(valid, .HS256, hmac_key(secret), payload_buf[:], opts)
	testing.expect_value(t, merr, Error.Invalid_Signature)
}

@(test)
test_b64url_strict :: proc(t: ^testing.T) {
	enc: [16]u8 = ---
	src := b("hello world!")
	n, err := b64url_encode(enc[:], src)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(enc[:n]), "aGVsbG8gd29ybGQh")
	dec: [16]u8 = ---
	dn, derr := b64url_decode(dec[:], string(enc[:n]))
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, string(dec[:dn]), "hello world!")
	_, e1 := b64url_decode(dec[:], "AA==")
	testing.expect_value(t, e1, Error.Invalid_Base64)
	_, e2 := b64url_decode(dec[:], "AB")
	testing.expect_value(t, e2, Error.Invalid_Base64)
	_, e3 := b64url_decode(dec[:], "A")
	testing.expect_value(t, e3, Error.Invalid_Base64)
	_, e4 := b64url_decode(dec[:], "A+AA")
	testing.expect_value(t, e4, Error.Invalid_Base64)
	small: [1]u8 = ---
	_, e5 := b64url_decode(small[:], "AAAA")
	testing.expect_value(t, e5, Error.Buffer_Too_Small)
	_, e6 := b64url_encode(small[:], src)
	testing.expect_value(t, e6, Error.Buffer_Too_Small)
}

@(test)
test_claims_validation :: proc(t: ^testing.T) {
	secret := b("claims-secret-key-0123456789abcdef")
	key := hmac_key(secret)
	tok, err := sign_payload(.HS256, key, b(`{"iss":"i","sub":"s","aud":["x","y"],"exp":2000,"nbf":1000,"jti":"j"}`), "")
	testing.expect_value(t, err, Error.None)
	defer delete(tok)
	opts := base_opts(1500)
	opts.issuer = "i"
	opts.subject = "s"
	payload_buf: [512]u8 = ---
	_, cl, _, ok_err := verify_into(tok, .HS256, key, payload_buf[:], opts)
	testing.expect_value(t, ok_err, Error.None)
	testing.expect_value(t, cl.aud, "x")
	opts.audience = "y"
	_, _, _, aud_ok := verify_into(tok, .HS256, key, payload_buf[:], opts)
	testing.expect_value(t, aud_ok, Error.None)
	opts.audience = "z"
	_, _, _, aud_bad := verify_into(tok, .HS256, key, payload_buf[:], opts)
	testing.expect_value(t, aud_bad, Error.Invalid_Audience)
	opts.audience = ""
	opts.issuer = "other"
	_, _, _, iss_bad := verify_into(tok, .HS256, key, payload_buf[:], opts)
	testing.expect_value(t, iss_bad, Error.Invalid_Issuer)
	opts.issuer = "i"
	opts.subject = "nope"
	_, _, _, sub_bad := verify_into(tok, .HS256, key, payload_buf[:], opts)
	testing.expect_value(t, sub_bad, Error.Invalid_Subject)
	base := base_opts(999)
	_, _, _, nbf_bad := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, nbf_bad, Error.Not_Yet_Valid)
	base.now_unix = 1999
	_, _, _, exp_ok := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, exp_ok, Error.None)
	base.now_unix = 2000
	_, _, _, exp_bad := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, exp_bad, Error.Expired)
	base.now_unix = 2000
	base.leeway_sec = 10
	_, _, _, exp_leeway := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, exp_leeway, Error.None)
	base.now_unix = 2009
	_, _, _, exp_leeway_last := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, exp_leeway_last, Error.None)
	base.now_unix = 2010
	_, _, _, exp_expired := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, exp_expired, Error.Expired)
	base.now_unix = 989
	base.leeway_sec = 10
	_, _, _, nbf_leeway_bad := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, nbf_leeway_bad, Error.Not_Yet_Valid)
	base.now_unix = 990
	_, _, _, nbf_leeway_ok := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, nbf_leeway_ok, Error.None)
	base.validate_nbf = false
	base.now_unix = 1500
	base.leeway_sec = 0
	_, _, _, nbf_skip := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, nbf_skip, Error.None)
	base.validate_exp = false
	base.now_unix = 3000
	_, _, _, exp_skip := verify_into(tok, .HS256, key, payload_buf[:], base)
	testing.expect_value(t, exp_skip, Error.None)
	no_exp, nerr := sign_payload(.HS256, key, b(`{"iss":"i"}`), "")
	testing.expect_value(t, nerr, Error.None)
	defer delete(no_exp)
	req := base_opts(1500)
	req.require_exp = true
	_, _, _, req_err := verify_into(no_exp, .HS256, key, payload_buf[:], req)
	testing.expect_value(t, req_err, Error.Invalid_Payload)
	escaped, eserr := sign_payload(.HS256, key, b(`{"iss":"a\u0062c","sub":"x\"y","exp":2000}`), "")
	testing.expect_value(t, eserr, Error.None)
	defer delete(escaped)
	_, ecl, _, eok := verify_into(escaped, .HS256, key, payload_buf[:], base_opts(1500))
	testing.expect_value(t, eok, Error.None)
	testing.expect_value(t, ecl.iss, "abc")
	testing.expect_value(t, ecl.sub, `x"y`)
}

@(test)
test_zero_alloc_hot_path :: proc(t: ^testing.T) {
	priv, pub := make_ed_keys(7)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	secret := b("zero-alloc-hot-path-secret-key-012345")
	tok_buf: [512]u8 = ---
	n, serr := sign_into(tok_buf[:], .HS256, hmac_key(secret), b(`{"iss":"i","exp":2000}`), "k")
	payload_buf: [512]u8 = ---
	opts := base_opts(1500)
	hdr, cl, _, verr := verify_into(string(tok_buf[:n]), .HS256, hmac_key(secret), payload_buf[:], opts)
	hn, en := sign_into(tok_buf[:], .EdDSA, Key(Ed25519_Private{key = &priv}), b(`{"iss":"ed","exp":2000}`))
	ed_payload: [512]u8 = ---
	ehdr, ecl, _, eerr := verify_into(string(tok_buf[:hn]), .EdDSA, Key(Ed25519_Public{key = &pub}), ed_payload[:], opts)
	esc_n, esc_serr := sign_into(tok_buf[:], .HS256, hmac_key(secret), b(`{"iss":"a\u0062c","exp":2000}`))
	esc_payload: [512]u8 = ---
	_, esc_cl, _, esc_verr := verify_into(string(tok_buf[:esc_n]), .HS256, hmac_key(secret), esc_payload[:], opts)

	context.allocator = old
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, verr, Error.None)
	testing.expect_value(t, hdr.kid, "k")
	testing.expect_value(t, cl.iss, "i")
	testing.expect_value(t, en, Error.None)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, ehdr.kid, "")
	testing.expect_value(t, ecl.iss, "ed")
	testing.expect_value(t, esc_serr, Error.None)
	testing.expect_value(t, esc_verr, Error.None)
	testing.expect_value(t, esc_cl.iss, "abc")
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
}

@(test)
test_owned_memory_no_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	secret := b("leak-check-secret-key-0123456789abcdef")
	tok, err := sign_claims(.HS256, hmac_key(secret), Claims{iss = "leak", sub = "s", aud = "a", jti = "j", exp = 2000, has_exp = true}, "kid", alloc)
	testing.expect_value(t, err, Error.None)
	vt, verr := verify(tok, .HS256, hmac_key(secret), base_opts(1500), alloc)
	testing.expect_value(t, verr, Error.None)
	verified_token_destroy(&vt)
	delete(tok, alloc)
	jwks_json := b(`{"keys":[{"kty":"oct","kid":"k1","alg":"HS256","k":"bGVhay1jaGVjay1zZWNyZXQta2V5LTAxMjM0NTY3ODlhYmNkZWY"}]}`)
	jwks, jerr := jwks_parse(jwks_json, alloc)
	testing.expect_value(t, jerr, Error.None)
	jwk, found := jwks_find_kid(&jwks, "k1")
	testing.expect_value(t, found, true)
	key, alg, jkerr := jwk_to_verify_key(jwk)
	testing.expect_value(t, jkerr, Error.None)
	testing.expect_value(t, alg, Algorithm.HS256)
	_ = key
	jwks_destroy(&jwks)
	testing.expect_value(t, len(track.bad_free_array), 0)

	// verify_unmarshal owns its decoded strings and header clones.
	Unmarshal_Claims :: struct {
		iss:   string `json:"iss"`,
		sub:   string `json:"sub"`,
		exp:   i64    `json:"exp"`,
		admin: bool   `json:"admin"`,
	}
	utok, uerr := sign_payload(.HS256, hmac_key(secret), b(`{"iss":"iu","sub":"su","exp":2000,"admin":true}`), "", alloc)
	testing.expect_value(t, uerr, Error.None)
	uc: Unmarshal_Claims
	uhdr, vmerr := verify_unmarshal(utok, .HS256, hmac_key(secret), &uc, base_opts(1500), alloc)
	testing.expect_value(t, vmerr, Error.None)
	testing.expect_value(t, uc.iss, "iu")
	testing.expect_value(t, uc.sub, "su")
	testing.expect_value(t, uc.admin, true)
	testing.expect_value(t, uhdr.typ, "JWT")
	delete(uc.iss, alloc)
	delete(uc.sub, alloc)
	delete(uhdr.typ, alloc)
	if len(uhdr.kid) > 0 { delete(uhdr.kid, alloc) }
	delete(utok, alloc)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_jwks_parse_and_verify :: proc(t: ^testing.T) {
	// Ed25519 RFC 8037 A.1 public key.
	ed_x := "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"
	ed_d := "nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A"
	ed_seed_buf: [32]u8 = ---
	ed_seed_n, ed_sderr := b64url_decode(ed_seed_buf[:], ed_d)
	testing.expect_value(t, ed_sderr, Error.None)
	ed_priv: ed25519.Private_Key
	ed_pub: ed25519.Public_Key
	testing.expect(t, ed25519.private_key_set_bytes(&ed_priv, ed_seed_buf[:ed_seed_n]))
	ed25519.public_key_set_priv(&ed_pub, &ed_priv)

	ec_priv: ecdsa.Private_Key
	testing.expect(t, ecdsa.private_key_generate(&ec_priv, .SECP256R1))
	ec_pub: ecdsa.Public_Key
	ecdsa.public_key_set_priv(&ec_pub, &ec_priv)
	ec_raw: [65]u8 = ---
	ecdsa.public_key_bytes(&ec_pub, ec_raw[:])
	ec_x: [64]u8 = ---
	ec_y: [64]u8 = ---
	ec_xn, _ := b64url_encode(ec_x[:], ec_raw[1:33])
	ec_yn, _ := b64url_encode(ec_y[:], ec_raw[33:65])

	rsa_priv: rsa.Private_Key
	testing.expect(t, rsa.private_key_set_insecure_test(&rsa_priv))
	rsa_pub: rsa.Public_Key
	rsa.public_key_set_priv(&rsa_pub, &rsa_priv)
	rsa_n: [512]u8 = ---
	rsa_nlen := rsa.public_key_n(&rsa_pub, rsa_n[:])
	rsa_nb64: [700]u8 = ---
	rsa_nn, _ := b64url_encode(rsa_nb64[:], rsa_n[:rsa_nlen])
	e_val := rsa.public_key_e(&rsa_pub)
	e_bytes: [4]u8 = ---
	e_bytes[0] = u8(e_val >> 16)
	e_bytes[1] = u8(e_val >> 8)
	e_bytes[2] = u8(e_val)
	rsa_eb64: [16]u8 = ---
	rsa_en, _ := b64url_encode(rsa_eb64[:], e_bytes[:3])
	oct_secret := b("jwks-oct-secret-key-0123456789abcdef")
	oct_b64: [128]u8 = ---
	oct_n, _ := b64url_encode(oct_b64[:], oct_secret)

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	fmt.sbprintf(&sb, `{{"keys":[`)
	fmt.sbprintf(&sb, `{{"kty":"oct","kid":"oct1","alg":"HS256","k":"%s"}},`, string(oct_b64[:oct_n]))
	fmt.sbprintf(&sb, `{{"kty":"OKP","kid":"ed1","alg":"EdDSA","crv":"Ed25519","x":"%s"}},`, ed_x)
	fmt.sbprintf(&sb, `{{"kty":"EC","kid":"ec1","alg":"ES256","crv":"P-256","x":"%s","y":"%s"}},`, string(ec_x[:ec_xn]), string(ec_y[:ec_yn]))
	fmt.sbprintf(&sb, `{{"kty":"RSA","kid":"rsa1","alg":"RS256","n":"%s","e":"%s"}}`, string(rsa_nb64[:rsa_nn]), string(rsa_eb64[:rsa_en]))
	fmt.sbprintf(&sb, `]}}`)
	json_bytes := strings.to_string(sb)

	jwks, jerr := jwks_parse(transmute([]u8)json_bytes)
	testing.expect_value(t, jerr, Error.None)
	defer jwks_destroy(&jwks)
	_, missing := jwks_find_kid(&jwks, "nope")
	testing.expect_value(t, missing, false)
	opts := base_opts(1500)
	payload_buf: [1024]u8 = ---

	otok, oerr := sign_claims(.HS256, hmac_key(oct_secret), Claims{exp = 2000, has_exp = true})
	testing.expect_value(t, oerr, Error.None)
	expect_jwk_verify(t, &jwks, "oct1", .HS256, otok, payload_buf[:], opts)
	delete(otok)
	etok, eerr := sign_claims(.EdDSA, Key(Ed25519_Private{key = &ed_priv}), Claims{iss = "ed", exp = 2000, has_exp = true})
	testing.expect_value(t, eerr, Error.None)
	expect_jwk_verify(t, &jwks, "ed1", .EdDSA, etok, payload_buf[:], opts)
	delete(etok)
	ectok, ecserr := sign_claims(.ES256, Key(Ecdsa_Private{key = &ec_priv}), Claims{exp = 2000, has_exp = true})
	testing.expect_value(t, ecserr, Error.None)
	expect_jwk_verify(t, &jwks, "ec1", .ES256, ectok, payload_buf[:], opts)
	delete(ectok)
	rtok, rserr := sign_claims(.RS256, Key(Rsa_Private{key = &rsa_priv}), Claims{exp = 2000, has_exp = true})
	testing.expect_value(t, rserr, Error.None)
	expect_jwk_verify(t, &jwks, "rsa1", .RS256, rtok, payload_buf[:], opts)
	delete(rtok)
}

@(private="file")
expect_jwk_verify :: proc(
	t: ^testing.T,
	jwks: ^Jwks,
	kid: string,
	alg: Algorithm,
	token: string,
	payload_buf: []u8,
	opts: Verify_Options,
) {
	jwk, found := jwks_find_kid(jwks, kid)
	testing.expect_value(t, found, true)
	key, kalg, kerr := jwk_to_verify_key(jwk)
	testing.expect_value(t, kerr, Error.None)
	testing.expect_value(t, kalg, alg)
	_, _, _, verr := verify_into(token, kalg, key, payload_buf, opts)
	testing.expect_value(t, verr, Error.None)
}
