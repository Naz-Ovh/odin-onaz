package middleware

import "core:sync"
import jwt "onaz:crypto/jwt"

// Jwt_Keys is a replaceable JWKS key set for Jwt, chosen by the token kid. The caller fills it
// with the jwt package and swaps its contents under its lock; Jwt only reads it.
// Memory: owned by the caller for the life of the app. See: Jwt, jwt.Jwks
Jwt_Keys :: struct {
	_lock: sync.RW_Mutex, // Internal: guards _set while Jwt reads it.
	_set:  jwt.Jwks, // Internal: the key set. Fill it with the jwt package before use.
}

// Jwt configures JWT verification and puts the claims on the context (Ctx.jwt_claims).
// Fails: 401 with a WWW-Authenticate challenge for a missing, malformed, unverifiable or
// rejected token; 500 when the arena has no memory. A key that does not match the algorithm,
// or mixed token sources, is an app_error at start.
Jwt :: struct {
	algorithm:      jwt.Algorithm, // Verification algorithm. Must match key (or the keys set, per kid).
	key:            jwt.Key, // The one verification key. Ignored when keys is set.
	verify_options: jwt.Verify_Options, // Issuer, audience and subject checks. Zero value = the jwt defaults.
	header_name:    string, // Legacy token header. Use from instead. Empty with from empty means Authorization.
	scheme:         string, // Legacy scheme prefix. Use from instead.
	keys:           ^Jwt_Keys, // Replaceable JWKS set selected by kid. Nil uses key and algorithm.
	from:           Token_From, // Token source. Zero value reads Authorization: Bearer.
	optional:       bool, // Passes a request with no token on. A bad token still answers 401.
	check:          proc(r: ^Request, claims: jwt.Claims) -> bool, // Also requires this on the verified claims. Nil accepts any verified token.
	skip:           Skip, // Skips verification when true. Nil never skips.
}

@(private)
Jwt_Data :: struct {
	algorithm:      jwt.Algorithm,
	key:            jwt.Key,
	verify_options: jwt.Verify_Options,
	keys:           ^Jwt_Keys,
	from:           Token_From,
	optional:       bool,
	check:          proc(r: ^Request, claims: jwt.Claims) -> bool,
	skip:           Skip,
	challenge:      Static_Header,
}

// JWT_MIN_BUFFER is the smallest arena buffer a token verification starts with, in bytes.
JWT_MIN_BUFFER :: 1024

// jwt_prepare validates the configured source once and copies the settings it keeps.
@(require_results)
jwt_prepare :: proc(cfg: Jwt, env: ^Prepare_Env) -> Prepared {
	if cfg.keys == nil && !jwt_key_valid(cfg.key, cfg.algorithm) {
		return Prepared{problem = "JWT key does not match the configured algorithm"}
	}
	d, p := prepared_new(env, Jwt_Data)
	if d == nil {
		return p
	}
	if cfg.from != (Token_From{}) && (cfg.header_name != "" || cfg.scheme != "") {
		return Prepared{problem = "use from or the legacy header settings"}
	}
	f := cfg.from
	if f == (Token_From{}) {
		f.header, f.scheme = cfg.header_name, cfg.scheme
	}
	checked, problem := token_from_check(f)
	if len(problem) > 0 {
		return Prepared{problem = problem}
	}
	from, from_ok := token_from_clone(checked, env.allocator)
	if !from_ok {
		return Prepared{problem = "out of memory"}
	}
	opts := cfg.verify_options
	if opts == (jwt.Verify_Options{}) {
		opts = jwt.DEFAULT_VERIFY_OPTIONS
	}
	issuer, iok := clone_text(opts.issuer, env.allocator)
	audience, aok := clone_text(opts.audience, env.allocator)
	subject, sok := clone_text(opts.subject, env.allocator)
	if !iok || !aok || !sok {
		return Prepared{problem = "out of memory"}
	}
	opts.issuer, opts.audience, opts.subject = issuer, audience, subject
	key := cfg.key
	if cfg.keys == nil {
		#partial switch k in cfg.key {
		case jwt.Hmac_Key:
			secret, merr := make([]u8, len(k.secret), env.allocator)
			if merr != nil {
				return Prepared{problem = "out of memory"}
			}
			copy(secret, k.secret)
			key = jwt.Key(jwt.hmac_key_prepare(secret))
		}
	}
	challenge_text := from.scheme if from.scheme != "" else "Bearer"
	prepared, ok := static_header("WWW-Authenticate", challenge_text, env.allocator)
	if !ok {
		return Prepared{problem = "invalid JWT challenge or out of memory"}
	}
	d.algorithm, d.key, d.verify_options = cfg.algorithm, key, opts
	d.keys, d.from, d.optional = cfg.keys, from, cfg.optional
	d.check, d.skip, d.challenge = cfg.check, cfg.skip, prepared
	return Prepared{data = d}
}

// jwt_key_valid checks the key type and algorithm before a chain starts.
@(private)
jwt_key_valid :: proc(key: jwt.Key, alg: jwt.Algorithm) -> bool {
	switch v in key {
	case nil:
		return false
	case jwt.Hmac_Key:
		return (alg == .HS256 || alg == .HS384 || alg == .HS512) && len(v.secret) > 0
	case jwt.Ed25519_Private:
		return alg == .EdDSA && v.key != nil
	case jwt.Ed25519_Public:
		return alg == .EdDSA && v.key != nil
	case jwt.Ecdsa_Private:
		return (alg == .ES256 || alg == .ES384) && v.key != nil
	case jwt.Ecdsa_Public:
		return (alg == .ES256 || alg == .ES384) && v.key != nil
	case jwt.Rsa_Private:
		return (alg == .RS256 || alg == .RS384 || alg == .RS512 || alg == .PS256 || alg == .PS384 || alg == .PS512) && v.key != nil
	case jwt.Rsa_Public:
		return (alg == .RS256 || alg == .RS384 || alg == .RS512 || alg == .PS256 || alg == .PS384 || alg == .PS512) && v.key != nil
	}
	return false
}

// jwt_reject sends a fixed challenge without exposing token data.
jwt_reject :: proc(c: ^Request, scheme: string) -> Res {
	use_scheme := scheme if len(scheme) > 0 else "Bearer"
	_ = header(c, "WWW-Authenticate", use_scheme)
	return Http_Error{status = 401, message = "Unauthorized"}
}

// jwt_reject_prepared sends the challenge prepared at startup.
@(private)
jwt_reject_prepared :: proc(c: ^Request, d: ^Jwt_Data) -> Res {
	_ = header_static(c, d.challenge)
	return Http_Error{status = 401, message = "Unauthorized"}
}

// jwt_run selects a key by untrusted kid, then verifies with the key's configured algorithm.
jwt_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Jwt_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	token, state := token_read(c, d.from)
	if state != .Ok {
		switch state {
		case .None:
			if d.optional {
				return next(c)
			}
			return jwt_reject_prepared(c, d)
		case .Malformed:
			return jwt_reject_prepared(c, d)
		case .Out_Of_Memory:
			return Http_Error{status = 500, message = "out of memory"}
		case .Ok:
		}
	}
	buf, aerr := make([]u8, max(JWT_MIN_BUFFER, len(token) * 2 + 512), c.arena)
	if aerr != nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	hdr: jwt.Header
	claims: jwt.Claims
	payload: []u8
	verr: jwt.Error
	if d.keys != nil {
		key_buf: [1024]u8 = ---
		untrusted, err := jwt.unverified_header_into(token, key_buf[:])
		if err != .None || untrusted.kid == "" {
			return jwt_reject_prepared(c, d)
		}
		sync.rw_mutex_shared_lock(&d.keys._lock)
		jwk, found := jwt.jwks_find_kid(&d.keys._set, untrusted.kid)
		if found {
			key, algorithm, key_err := jwt.jwk_to_verify_key(jwk)
			verr = key_err
			if key_err == .None {
				hdr, claims, payload, verr = jwt.verify_into(token, algorithm, key, buf, d.verify_options)
			}
		} else {
			verr = .Key_Not_Found
		}
		sync.rw_mutex_shared_unlock(&d.keys._lock)
	} else {
		hdr, claims, payload, verr = jwt.verify_into(token, d.algorithm, d.key, buf, d.verify_options)
	}
	if verr != .None || (d.check != nil && !d.check(c, claims)) {
		return jwt_reject_prepared(c, d)
	}
	c.jwt_header, c.jwt_claims, c.jwt_payload, c.jwt_verified = hdr, claims, payload, true
	return next(c)
}

