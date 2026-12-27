package middleware


import "core:net"
import "core:strings"

// Csrf configures origin checks.
Csrf :: struct {
	trusted_origins: []string,
	check:           proc(r: ^Request, origin: string) -> bool,
	message:         string,
	skip:            Skip,
}

// Csrf controls checks on browser requests with unsafe methods.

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

// csrf_origin splits a valid HTTP origin into its scheme and authority.
@(private)
csrf_origin :: proc(origin: string) -> (scheme, authority: string, ok: bool) {
	index := strings.index(origin, "://")
	if index < 0 {
		return "", "", false
	}
	scheme, authority = origin[:index], origin[index + 3:]
	if !strings.equal_fold(scheme, "http") && !strings.equal_fold(scheme, "https") {
		return "", "", false
	}
	if !csrf_authority_valid(authority) {
		return "", "", false
	}
	return scheme, authority, true
}

// csrf_authority_valid rejects characters that cannot appear in a Host authority.
@(private)
csrf_authority_valid :: proc(authority: string) -> bool {
	if len(authority) == 0 {
		return false
	}
	host, port := authority, ""
	if authority[0] == '[' {
		end := strings.index_byte(authority, ']')
		if end < 0 {
			return false
		}
		_, ok := net.parse_ip6_address(authority[1:end])
		if !ok {
			return false
		}
		host = authority[:end + 1]
		if end + 1 < len(authority) {
			if authority[end + 1] != ':' {
				return false
			}
			port = authority[end + 2:]
			if len(port) == 0 {
				return false
			}
		}
	} else {
		colon := strings.index_byte(authority, ':')
		if colon >= 0 {
			host, port = authority[:colon], authority[colon + 1:]
			if len(port) == 0 {
				return false
			}
		}
		if len(host) == 0 {
			return false
		}
		for ch in transmute([]u8)host {
			switch ch {
			case 'a'..='z', 'A'..='Z', '0'..='9', '-', '.':
			case:
				return false
			}
		}
	}
	value := 0
	for ch in transmute([]u8)port {
		if ch < '0' || ch > '9' || value > 6553 {
			return false
		}
		value = value * 10 + int(ch - '0')
	}
	if value > 65535 {
		return false
	}
	return true
}

// csrf_authority_equal compares authorities with their scheme's default port.
@(private)
csrf_authority_equal :: proc(a, b, scheme: string) -> bool {
	a, b := a, b
	port := ":80" if strings.equal_fold(scheme, "http") else ":443"
	if strings.has_suffix(a, port) {
		a = a[:len(a) - len(port)]
	}
	if strings.has_suffix(b, port) {
		b = b[:len(b) - len(port)]
	}
	return strings.equal_fold(a, b)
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
		scheme, authority, ok := csrf_origin(origin)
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
	scheme, host, ok := csrf_origin(origin)
	if !ok {
		return false
	}
	for trusted in d.trusted_origins {
		if strings.equal_fold(scheme, trusted.scheme) && csrf_authority_equal(host, trusted.authority, scheme) {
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
			scheme, host, ok := csrf_origin(origin)
			request_host := req_header(c, "Host")
			allowed = ok && csrf_authority_valid(request_host) && csrf_authority_equal(host, request_host, scheme)
			allowed = allowed || csrf_trusted(d, c, origin)
		}
	}
	if !allowed {
		return Http_Error{status = 403, message = d.message}
	}
	return next(c)
}
