package ono

import "core:strconv"
import "core:time"
import jwt "onaz:crypto/jwt"
import "onaz:net/http/multipart"
import "onaz:net/sse"
import "onaz:ratelimit"

// Jwt_Config configures jwt_auth_middleware. Zero header_name uses
// "Authorization" and zero scheme uses "Bearer".
Jwt_Config :: struct {
	algorithm:      jwt.Algorithm,
	key:            jwt.Key,
	verify_options: jwt.Verify_Options,
	header_name:    string,
	scheme:         string,
}

// Rate_Limit_Config configures ratelimit_middleware. key_fn derives the
// limiter key and now_ns_fn supplies monotonic nanoseconds.
Rate_Limit_Config :: struct($S: typeid) {
	limiter:   ^ratelimit.Keyed_Limiter,
	key_fn:    proc(c: ^Ctx(S)) -> string,
	now_ns_fn: proc() -> i64,
}

@(private)
JWT_MIN_BUFFER :: 1024

// RATE_NUMBER_BYTES is the room for one number of a rate-limit header.
@(private)
RATE_NUMBER_BYTES :: 24

@(private)
trim_ows :: proc(s: string) -> string {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '\t') {
		start += 1
	}
	for end > start && (s[end - 1] == ' ' || s[end - 1] == '\t') {
		end -= 1
	}
	return s[start:end]
}

@(private)
parse_bearer_token :: proc(value, scheme: string) -> (string, bool) {
	v := trim_ows(value)
	use_scheme := scheme if len(scheme) > 0 else "Bearer"
	if len(v) <= len(use_scheme) {
		return "", false
	}
	if !eq_ci_ascii(v[:len(use_scheme)], use_scheme) {
		return "", false
	}
	if v[len(use_scheme)] != ' ' && v[len(use_scheme)] != '\t' {
		return "", false
	}
	token := trim_ows(v[len(use_scheme) + 1:])
	if len(token) == 0 {
		return "", false
	}
	return token, true
}

@(private)
jwt_reject :: proc(c: ^Ctx($S), scheme: string) -> Res {
	use_scheme := scheme if len(scheme) > 0 else "Bearer"
	_ = header(c, "WWW-Authenticate", use_scheme)
	return Http_Error{status = 401, message = "Unauthorized"}
}

// jwt_auth_middleware verifies the configured Authorization bearer token with
// zero-allocation jwt.verify_into and stores claims/payload on Ctx.
jwt_auth_middleware :: proc(c: ^Ctx($S), cfg: Jwt_Config) -> Res {
	if c == nil {
		return nil
	}
	header_name := cfg.header_name if len(cfg.header_name) > 0 else "Authorization"
	token, ok := parse_bearer_token(req_header(c, header_name), cfg.scheme)
	if !ok {
		return jwt_reject(c, cfg.scheme)
	}
	opts := cfg.verify_options
	if opts == (jwt.Verify_Options{}) {
		opts = jwt.DEFAULT_VERIFY_OPTIONS
	}
	// The claims and the payload point into this buffer, so it lives in the request arena.
	buf, aerr := make([]u8, max(JWT_MIN_BUFFER, len(token) * 2 + 512), c.arena)
	if aerr != nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	hdr, claims, payload_json, verr := jwt.verify_into(
		token,
		cfg.algorithm,
		cfg.key,
		buf,
		opts,
	)
	if verr != .None {
		return jwt_reject(c, cfg.scheme)
	}
	c.jwt_header = hdr
	c.jwt_claims = claims
	c.jwt_payload = payload_json
	c.jwt_verified = true
	return next(c)
}

@(private)
default_now_ns :: proc() -> i64 {
	return time.time_to_unix_nano(time.now())
}

@(private)
format_int_buf :: proc(buf: []u8, value: i64) -> string {
	return strconv.write_int(buf, value, 10)
}

@(private)
keyed_allow :: proc(limiter: ^ratelimit.Keyed_Limiter, key: string, now_ns: i64) -> ratelimit.Decision {
	return ratelimit.keyed_allow(limiter, key, now_ns)
}

// ratelimit_middleware applies cfg.limiter to the request key and returns 429
// with Retry-After and X-RateLimit-Remaining headers when denied.
ratelimit_middleware :: proc(c: ^Ctx($S), cfg: Rate_Limit_Config(S)) -> Res {
	if c == nil {
		return nil
	}
	if cfg.limiter == nil {
		return Http_Error{status = 500, message = "rate limiter unavailable"}
	}
	key := ""
	if cfg.key_fn != nil {
		key = cfg.key_fn(c)
	}
	now_ns := i64(0)
	if cfg.now_ns_fn != nil {
		now_ns = cfg.now_ns_fn()
	} else {
		now_ns = default_now_ns()
	}
	dec := keyed_allow(cfg.limiter, key, now_ns)
	// The header values stay in this block until the answer is sent.
	block, aerr := make([]u8, 2 * RATE_NUMBER_BYTES, c.arena)
	if aerr != nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	remaining := format_int_buf(block[:RATE_NUMBER_BYTES], i64(dec.remaining))
	_ = header(c, "X-RateLimit-Remaining", remaining)
	if !dec.allowed {
		retry_sec: i64 = 1
		if dec.retry_after_ns > 0 {
			retry_sec = (dec.retry_after_ns + 999_999_999) / 1_000_000_000
			if retry_sec < 1 {
				retry_sec = 1
			}
		}
		retry := format_int_buf(block[RATE_NUMBER_BYTES:], retry_sec)
		_ = header(c, "Retry-After", retry)
		return Http_Error{status = 429, message = "Too Many Requests"}
	}
	return next(c)
}

// multipart_form parses the request body as multipart/form-data using the
// Content-Type boundary and the request arena. Destroy the form when finished.
multipart_form :: proc(
	c: ^Ctx($S),
	limits := multipart.Limits{},
) -> (multipart.Form, multipart.Error) {
	if c == nil {
		return {}, .Invalid_Boundary
	}
	boundary, ok := multipart.parse_content_type_boundary(req_header(c, "Content-Type"))
	if !ok {
		return {}, .Invalid_Boundary
	}
	return multipart.parse_all(c.body, boundary, limits, c.arena)
}

@(private)
sse_ensure_buf :: proc(c: ^Ctx($S)) -> bool {
	if c._sse_buf.allocator.procedure == nil {
		buf, aerr := make([dynamic]u8, 0, 256, c.arena)
		if aerr != nil {
			return false
		}
		c._sse_buf = buf
	}
	clear(&c._sse_buf)
	return true
}

@(private)
sse_write_buf :: proc(c: ^Ctx($S)) -> bool {
	if c == nil || len(c._sse_buf) == 0 {
		return false
	}
	_, werr := write(c, c._sse_buf[:])
	return werr == .None
}

// sse_begin starts a text/event-stream response with no-cache caching headers.
sse_begin :: proc(c: ^Ctx($S)) -> bool {
	if c == nil || c.stream_active {
		return false
	}
	_ = header(c, "Content-Type", "text/event-stream; charset=utf-8")
	_ = header(c, "Cache-Control", "no-cache")
	return stream_begin(c, 200, "")
}

// sse_send encodes ev with onaz:net/sse and writes it to the open stream.
sse_send :: proc(c: ^Ctx($S), ev: sse.Event) -> bool {
	if c == nil || !c.stream_active {
		return false
	}
	if !sse_ensure_buf(c) {
		return false
	}
	if sse.write_event(&c._sse_buf, ev) != .None {
		return false
	}
	return sse_write_buf(c)
}

// sse_comment writes a keep-alive comment line to the open stream.
sse_comment :: proc(c: ^Ctx($S), text: string) -> bool {
	if c == nil || !c.stream_active {
		return false
	}
	if !sse_ensure_buf(c) {
		return false
	}
	if sse.write_comment(&c._sse_buf, text) != .None {
		return false
	}
	return sse_write_buf(c)
}
