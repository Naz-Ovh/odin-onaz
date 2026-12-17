// Core types, algorithm tables, and key/claim contracts for onaz:crypto/jwt.
package jwt

import "base:runtime"
import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:crypto/rsa"

// Algorithm identifies a supported JWS signature algorithm.
Algorithm :: enum u8 {
	HS256,
	HS384,
	HS512,
	EdDSA,
	ES256,
	ES384,
	RS256,
	RS384,
	RS512,
	PS256,
	PS384,
	PS512,
}

// Error classifies parsing, cryptographic, and validation failures.
Error :: enum u8 {
	None = 0,
	Malformed_Token,
	Invalid_Base64,
	Invalid_Header,
	Invalid_Payload,
	Unsupported_Algorithm,
	Algorithm_Mismatch,
	Invalid_Key,
	Invalid_Signature,
	Expired,
	Not_Yet_Valid,
	Invalid_Issuer,
	Invalid_Audience,
	Invalid_Subject,
	Key_Not_Found,
	Buffer_Too_Small,
	Out_Of_Memory,
}

// Header holds the decoded JOSE header fields.
Header :: struct {
	alg: Algorithm,
	typ: string,
	kid: string,
}

// Claims holds registered JWT claim values; has_* tracks numeric presence.
Claims :: struct {
	iss:     string,
	sub:     string,
	aud:     string,
	jti:     string,
	exp:     i64,
	nbf:     i64,
	iat:     i64,
	has_exp: bool,
	has_nbf: bool,
	has_iat: bool,
}

// Verify_Options controls registered-claim validation. A zero now_unix uses
// the current wall clock; non-zero is an injected Unix timestamp.
Verify_Options :: struct {
	now_unix:     i64,
	leeway_sec:   i64,
	require_exp:  bool,
	validate_exp: bool,
	validate_nbf: bool,
	issuer:       string,
	audience:     string,
	subject:      string,
}

// DEFAULT_VERIFY_OPTIONS validates exp and nbf whenever they are present.
DEFAULT_VERIFY_OPTIONS :: Verify_Options{
	validate_exp = true,
	validate_nbf = true,
}

// Hmac_Key wraps a shared secret slice for HS256/384/512. Preparing it with
// hmac_key_prepare caches the SHA-256 ipad/opad states for fast HS256 checks.
Hmac_Key :: struct {
	secret:        []u8,
	_sha256_ready: bool,
	_ipad_state:   [8]u32,
	_opad_state:   [8]u32,
}

// hmac_key_prepare builds an HS256-ready key with cached SHA-256 pad states.
@(require_results)
hmac_key_prepare :: proc(secret: []u8) -> Hmac_Key {
	k := Hmac_Key{secret = secret}
	sha256_hmac_prepare(&k)
	return k
}

// Ed25519_Private points at a caller-owned stdlib Ed25519 private key.
Ed25519_Private :: struct {
	key: ^ed25519.Private_Key,
}

// Ed25519_Public points at a caller-owned stdlib Ed25519 public key.
Ed25519_Public :: struct {
	key: ^ed25519.Public_Key,
}

// Ecdsa_Private points at a caller-owned stdlib ECDSA private key.
Ecdsa_Private :: struct {
	key: ^ecdsa.Private_Key,
}

// Ecdsa_Public points at a caller-owned stdlib ECDSA public key.
Ecdsa_Public :: struct {
	key: ^ecdsa.Public_Key,
}

// Rsa_Private points at a caller-owned stdlib RSA private key.
Rsa_Private :: struct {
	key: ^rsa.Private_Key,
}

// Rsa_Public points at a caller-owned stdlib RSA public key.
Rsa_Public :: struct {
	key: ^rsa.Public_Key,
}

// Key selects the key material matching the token algorithm.
Key :: union {
	Hmac_Key,
	Ed25519_Private,
	Ed25519_Public,
	Ecdsa_Private,
	Ecdsa_Public,
	Rsa_Private,
	Rsa_Public,
}

// Verified_Token owns a verified token's cloned strings and payload copy.
Verified_Token :: struct {
	header:       Header,
	claims:       Claims,
	payload_json: []u8,
	_allocator:   runtime.Allocator,
}

// Jwk_Kind identifies the JWK key type.
Jwk_Kind :: enum u8 {
	Unknown,
	Oct,
	Okp,
	Ec,
	Rsa,
}

// Jwk is a parsed key entry owned by its parent Jwks.
Jwk :: struct {
	kid:      string,
	alg:      string,
	kty:      string,
	_kind:    Jwk_Kind,
	_curve:   ecdsa.Curve,
	_oct:     []u8,
	_ed:      ^ed25519.Public_Key,
	_ec:      ^ecdsa.Public_Key,
	_rsa:     ^rsa.Public_Key,
}

// Jwks owns a parsed JWKS key set.
Jwks :: struct {
	keys:       []Jwk,
	_allocator: runtime.Allocator,
}

@(private="file", rodata)
ALG_NAMES := [Algorithm]string{
	.HS256 = "HS256",
	.HS384 = "HS384",
	.HS512 = "HS512",
	.EdDSA = "EdDSA",
	.ES256 = "ES256",
	.ES384 = "ES384",
	.RS256 = "RS256",
	.RS384 = "RS384",
	.RS512 = "RS512",
	.PS256 = "PS256",
	.PS384 = "PS384",
	.PS512 = "PS512",
}

// algorithm_name returns the JOSE "alg" string for a supported algorithm.
algorithm_name :: proc(alg: Algorithm) -> string {
	return ALG_NAMES[alg]
}

// parse_algorithm parses a JOSE "alg" string; "none" and unknowns fail.
parse_algorithm :: proc(name: string) -> (Algorithm, bool) {
	switch name {
	case "HS256": return .HS256, true
	case "HS384": return .HS384, true
	case "HS512": return .HS512, true
	case "EdDSA": return .EdDSA, true
	case "ES256": return .ES256, true
	case "ES384": return .ES384, true
	case "RS256": return .RS256, true
	case "RS384": return .RS384, true
	case "RS512": return .RS512, true
	case "PS256": return .PS256, true
	case "PS384": return .PS384, true
	case "PS512": return .PS512, true
	case:
	}
	return .HS256, false
}

// algorithm_hash maps an algorithm to its JWS hash algorithm.
algorithm_hash :: proc(alg: Algorithm) -> hash.Algorithm {
	#partial switch alg {
	case .HS256, .ES256, .RS256, .PS256:
		return .SHA256
	case .HS384, .ES384, .RS384, .PS384:
		return .SHA384
	case .HS512, .RS512, .PS512:
		return .SHA512
	case .EdDSA:
		return .Invalid
	}
	return .Invalid
}

// is_hmac reports whether alg is an HMAC-SHA2 algorithm.
is_hmac :: proc(alg: Algorithm) -> bool {
	return alg == .HS256 || alg == .HS384 || alg == .HS512
}

// is_ecdsa reports whether alg is an ECDSA algorithm.
is_ecdsa :: proc(alg: Algorithm) -> bool {
	return alg == .ES256 || alg == .ES384
}

// is_rsa_pkcs1 reports whether alg is an RSASSA-PKCS1-v1_5 algorithm.
is_rsa_pkcs1 :: proc(alg: Algorithm) -> bool {
	return alg == .RS256 || alg == .RS384 || alg == .RS512
}

// is_rsa_pss reports whether alg is an RSASSA-PSS algorithm.
is_rsa_pss :: proc(alg: Algorithm) -> bool {
	return alg == .PS256 || alg == .PS384 || alg == .PS512
}
