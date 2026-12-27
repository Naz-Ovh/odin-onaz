package middleware


import "onaz:ono/request"
import "core:strings"

// Csrf refuses a browser request with an unsafe method from a foreign site. GET, HEAD and OPTIONS
// pass, as does a request with no Origin and no Sec-Fetch-Site. Origin "null" is refused.
// Fails: 403 with message. A trusted origin that is not http(s)://host[:port] is an app_error.
Csrf :: struct {
	trusted_origins: []string, // Extra allowed origins, each http://host[:port] or https://host[:port].
	check:           proc(r: ^Request, origin: string) -> bool, // Also allows an origin it approves. Nil uses the list only.
	message:         string, // Refusal text. Empty = "Forbidden".
	skip:            Skip, // Skips the check when true. Nil never skips.
}

// Csrf_Origin is one trusted origin, split once at registration.
@(private)
Csrf_Origin :: struct {
	scheme:    string,
	authority: string,
}

@(private)
Csrf_Data :: struct {
	trusted_origins: []Csrf_Origin,
	check:           proc(r: ^Request, origin: string) -> bool,
	message:         string,
	skip:            Skip,
}

// csrf_prepare validates, copies and splits the trusted origins once.
csrf_prepare :: proc(cfg: Csrf, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Csrf_Data)
	if d == nil {
		return p
	}
	texts, copied := clone_texts(cfg.trusted_origins, env.allocator)
	list, err := make([]Csrf_Origin, len(texts), env.allocator)
	message, merr := strings.clone(cfg.message if len(cfg.message) > 0 else "Forbidden", env.allocator)
	if !copied || err != nil || merr != nil {
		return Prepared{problem = "out of memory"}
	}
	for origin, i in texts {
		scheme, authority, ok := request.origin_parse(origin)
		if !ok {
			return Prepared{problem = "a trusted origin is not `http(s)://host[:port]`"}
		}
		list[i] = Csrf_Origin{scheme, authority}
	}
	d.trusted_origins, d.check, d.skip, d.message = list, cfg.check, cfg.skip, message
	return p
}

// csrf_trusted checks an origin against the configured list or procedure.
@(private)
csrf_trusted :: proc(d: ^Csrf_Data, r: ^Request, origin: string) -> bool {
	if len(origin) == 0 {
		return d.check != nil && d.check(r, origin)
	}
	scheme, host, ok := request.origin_parse(origin)
	if !ok {
		return false
	}
	for trusted in d.trusted_origins {
		if strings.equal_fold(scheme, trusted.scheme) && request.authority_equal(host, trusted.authority, scheme) {
			return true
		}
	}
	return d.check != nil && d.check(r, origin)
}

// csrf_run refuses unsafe browser requests from untrusted origins.
csrf_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Csrf_Data)(data)
	if (d.skip != nil && d.skip(c)) || c.method == "GET" || c.method == "HEAD" || c.method == "OPTIONS" {
		return next(c)
	}
	origin := req_header(c, "Origin")
	fetch := req_header(c, "Sec-Fetch-Site")
	allowed := false
	if origin != "null" {
		if fetch == "same-origin" || fetch == "none" {
			allowed = true
		} else if len(fetch) > 0 {
			allowed = csrf_trusted(d, c, origin)
		} else if len(origin) == 0 {
			allowed = true
		} else {
			scheme, host, ok := request.origin_parse(origin)
			request_host := req_header(c, "Host")
			allowed = ok && request.authority_valid(request_host) && request.authority_equal(host, request_host, scheme)
			allowed = allowed || csrf_trusted(d, c, origin)
		}
	}
	if !allowed {
		return Http_Error{status = 403, message = d.message}
	}
	return next(c)
}
