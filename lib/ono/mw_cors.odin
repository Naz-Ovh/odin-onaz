package ono

import "core:strconv"
import "core:strings"

CORS_ALLOW_METHODS :: "GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS"
CORS_ALLOW_HEADERS :: "Content-Type, Authorization"
CORS_DEFAULT_MAX_AGE :: "86400"

// Cors_Config configures the CORS middleware. The zero value allows every origin with `*`, and a
// preflight gets the default methods, headers and a Max-Age of 24 hours.
// allow_origins lists the allowed origins, such as "https://app.example", or with one wildcard label,
// "https://*.example.com". allow_origin_fn decides instead of a list: use only one of the two.
// A preflight (OPTIONS with Access-Control-Request-Method) is answered with 204 and only then carries
// the method and header lists. A plain OPTIONS request reaches the route.
// With allow_credentials the header never says `*`: the origin of the request is repeated instead.
// A negative max_age leaves Access-Control-Max-Age out. app_options takes every setting from
// App_Options.cors instead; the constant `cors` is that.
Cors_Config :: struct {
	skip:              Skip,
	allow_origins:     []string,
	allow_origin_fn:   proc(r: ^Request, origin: string) -> bool,
	allow_methods:     string,
	allow_headers:     string,
	expose_headers:    string,
	allow_credentials: bool,
	max_age:           int,
	app_options:       bool,
}

// cors is the CORS middleware with the settings of App_Options.cors, as it was before Cors_Config.
cors :: Cors_Config{app_options = true}

// Cors_Mode is how a request origin is turned into the Allow-Origin header.
@(private)
Cors_Mode :: enum u8 {
	Star, // Every origin, answered with `*`.
	Reflect, // Every origin, answered with the origin of the request (credentials).
	List, // The origins of the list.
	Decide, // The procedure decides.
}

// Cors_Origin is one entry of the allowed origins. A wildcard entry is a prefix, a label and a suffix.
@(private)
Cors_Origin :: struct {
	exact:  string,
	prefix: string, // "https://" for "https://*.example.com".
	suffix: string, // ".example.com".
}

// Cors_Data is the prepared state of the CORS middleware: the fixed headers are built once.
@(private)
Cors_Data :: struct {
	skip:        Skip,
	mode:        Cors_Mode,
	origins:     []Cors_Origin,
	decide:      proc(r: ^Request, origin: string) -> bool,
	star:        Static_Header,
	credentials: Static_Header,
	expose:      Static_Header,
	methods:     Static_Header,
	headers:     Static_Header,
	max_age:     Static_Header,
	has_expose:  bool,
	has_age:     bool,
}

// cors_prepare checks the settings and builds the fixed headers.
@(private)
cors_prepare :: proc(cfg: Cors_Config, env: ^Prepare_Env) -> Prepared {
	cfg := cfg
	if cfg.app_options {
		cfg = env.options.cors
		cfg.app_options = false
	}
	d, p := prepared_new(env, Cors_Data)
	if d == nil {
		return p
	}
	d.skip = cfg.skip
	if problem := cors_mode(d, cfg, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	return cors_headers(d, cfg, env)
}

// cors_mode picks how origins are decided and checks the list.
@(private)
cors_mode :: proc(d: ^Cors_Data, cfg: Cors_Config, env: ^Prepare_Env) -> string {
	if cfg.allow_origin_fn != nil && len(cfg.allow_origins) > 0 {
		return "use a list of origins or a procedure, not both"
	}
	any_origin := len(cfg.allow_origins) == 0 && cfg.allow_origin_fn == nil
	for origin in cfg.allow_origins {
		any_origin = any_origin || origin == "*"
	}
	switch {
	case cfg.allow_origin_fn != nil:
		d.mode, d.decide = .Decide, cfg.allow_origin_fn
	case any_origin:
		d.mode = .Reflect if cfg.allow_credentials else .Star
	case:
		d.mode = .List
		list, err := make([]Cors_Origin, len(cfg.allow_origins), env.allocator)
		if err != nil {
			return "out of memory"
		}
		for text, i in cfg.allow_origins {
			kept, cerr := strings.clone(text, env.allocator)
			if cerr != nil {
				return "out of memory"
			}
			entry, problem := cors_origin(kept)
			if len(problem) > 0 {
				return problem
			}
			list[i] = entry
		}
		d.origins = list
	}
	return ""
}

// cors_origin checks one allowed origin: `null`, `scheme://host[:port]`, or `scheme://*.host[:port]`.
@(private)
cors_origin :: proc(text: string) -> (entry: Cors_Origin, problem: string) {
	if text == "null" {
		return Cors_Origin{exact = text}, ""
	}
	scheme_end := strings.index(text, "://")
	if scheme_end <= 0 || scheme_end + 3 >= len(text) {
		return {}, "an origin looks like https://app.example"
	}
	for ch in transmute([]u8)text {
		if ch <= ' ' || ch >= 0x7f {
			return {}, "an origin has a space or a control character"
		}
	}
	rest := text[scheme_end + 3:]
	if strings.contains_rune(rest, '/') || strings.contains_rune(rest, '?') || strings.contains_rune(rest, '#') {
		return {}, "an origin has no path, query or slash at the end"
	}
	star := strings.index_byte(rest, '*')
	if star < 0 {
		return Cors_Origin{exact = text}, ""
	}
	if star != 0 || !strings.has_prefix(rest, "*.") || len(rest) <= 2 || strings.count(rest, "*") != 1 {
		return {}, "a wildcard origin looks like https://*.example.com"
	}
	return Cors_Origin{prefix = text[:scheme_end + 3], suffix = rest[1:]}, ""
}

// cors_headers builds the fixed headers of the data.
@(private)
cors_headers :: proc(d: ^Cors_Data, cfg: Cors_Config, env: ^Prepare_Env) -> Prepared {
	ok := true
	d.star, ok = static_header("Access-Control-Allow-Origin", "*", env.allocator)
	if !ok {
		return Prepared{problem = "out of memory"}
	}
	if cfg.allow_credentials {
		d.credentials, ok = static_header("Access-Control-Allow-Credentials", "true", env.allocator)
	}
	if ok && len(cfg.expose_headers) > 0 {
		d.expose, ok = static_header("Access-Control-Expose-Headers", cfg.expose_headers, env.allocator)
		d.has_expose = true
	}
	methods := cfg.allow_methods if len(cfg.allow_methods) > 0 else CORS_ALLOW_METHODS
	headers := cfg.allow_headers if len(cfg.allow_headers) > 0 else CORS_ALLOW_HEADERS
	if ok {
		d.methods, ok = static_header("Access-Control-Allow-Methods", methods, env.allocator)
	}
	if ok {
		d.headers, ok = static_header("Access-Control-Allow-Headers", headers, env.allocator)
	}
	if ok && cfg.max_age >= 0 {
		buf: [24]u8
		age := CORS_DEFAULT_MAX_AGE if cfg.max_age == 0 else strconv.write_int(buf[:], i64(cfg.max_age), 10)
		d.max_age, ok = static_header("Access-Control-Max-Age", age, env.allocator)
		d.has_age = true
	}
	if !ok {
		return Prepared{problem = "a header value has a line break or the memory ran out"}
	}
	return Prepared{data = d}
}

// cors_allowed tells if the origin of the request is allowed.
@(private)
cors_allowed :: proc(d: ^Cors_Data, r: ^Request, origin: string) -> bool {
	switch d.mode {
	case .Star:
		return true
	case .Reflect:
		return len(origin) > 0
	case .Decide:
		return len(origin) > 0 && d.decide(r, origin)
	case .List:
		for entry in d.origins {
			if cors_origin_match(entry, origin) {
				return true
			}
		}
	}
	return false
}

// cors_origin_match compares an origin with one entry. A wildcard needs a real label of letters, digits,
// dots and hyphens in front of its suffix.
@(private)
cors_origin_match :: proc(entry: Cors_Origin, origin: string) -> bool {
	if len(entry.exact) > 0 || len(entry.prefix) == 0 {
		return origin == entry.exact
	}
	if len(origin) <= len(entry.prefix) + len(entry.suffix) || !strings.has_prefix(origin, entry.prefix) ||
	   !strings.has_suffix(origin, entry.suffix) {
		return false
	}
	label := origin[len(entry.prefix):len(origin) - len(entry.suffix)]
	if label[0] == '.' || label[len(label) - 1] == '.' {
		return false
	}
	for ch in transmute([]u8)label {
		switch ch {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '.':
		case:
			return false
		}
	}
	return !strings.contains(label, "..")
}

// cors_run adds the CORS headers, and answers a preflight with 204. It sets headers before next, so
// they are there when the handler fails too.
@(private)
cors_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Cors_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if d.mode == .Star && !d.has_expose && c.method != "OPTIONS" {
		_ = header_static(c, d.star)
		return next(c)
	}
	origin := req_header(c, "Origin") if d.mode != .Star else ""
	allowed := cors_allowed(d, c, origin)
	if d.mode != .Star {
		add_vary(c, "Origin")
	}
	if allowed {
		if d.mode == .Star {
			_ = header_static(c, d.star)
		} else {
			_ = header(c, "Access-Control-Allow-Origin", origin)
		}
		if d.credentials.line != "" {
			_ = header_static(c, d.credentials)
		}
		if d.has_expose {
			_ = header_static(c, d.expose)
		}
	}
	if c.method == "OPTIONS" && len(req_header(c, "Access-Control-Request-Method")) > 0 {
		if allowed {
			_ = header_static(c, d.methods)
			_ = header_static(c, d.headers)
			if d.has_age {
				_ = header_static(c, d.max_age)
			}
		}
		return empty(204)
	}
	return next(c)
}

// cors_with applies explicit CORS settings. It prepares them for this one request, so it is slower than
// use with a Cors_Config, which prepares them once.
cors_with :: proc(c: ^Ctx($S), cfg: Cors_Config) -> Res {
	if c == nil {
		return nil
	}
	options: App_Options
	if c._root != nil {
		options = c._root.options
	}
	env := Prepare_Env{allocator = c.arena, options = &options}
	p := cors_prepare(cfg, &env)
	if len(p.problem) > 0 {
		return Http_Error{status = 500, message = "invalid CORS settings"}
	}
	return cors_run(c, p.data)
}
