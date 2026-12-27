package ono

import "core:crypto"
import "core:encoding/base64"
import "core:mem"
import "core:strings"

// Header_Setting is one security header in Secure_Headers_Config. nil sends the default value,
// false leaves the header out, true sends the default, and a string sends that text.
// For a header without a default value, true is a setup error.
Header_Setting :: union {
	bool,
	string,
}

// Permission is one feature of Permissions-Policy. allow is empty for none, or holds "self",
// "*" or an origin such as "https://app.example".
Permission :: struct {
	name:  string,
	allow: []string,
}

// Reporting_Endpoint is one named URL of Reporting-Endpoints.
Reporting_Endpoint :: struct {
	name: string,
	url:  string,
}

// Secure_Headers_Config configures the security headers middleware. The zero value sends the
// modern defaults: COOP, CORP, Origin-Agent-Cluster, Referrer-Policy, HSTS, XCTO, XDNS, XDO,
// XFO, XPCDP and XXP. CSP, Permissions-Policy and Reporting-Endpoints are sent when not empty.
// A header that the handler sets itself wins over the default.
Secure_Headers_Config :: struct {
	content_security_policy:             Csp,             // not sent when empty
	content_security_policy_report_only: Csp,             // not sent when empty
	permissions_policy:                  []Permission,    // not sent when empty
	cross_origin_embedder_policy:        Header_Setting,  // default: not sent
	cross_origin_opener_policy:          Header_Setting,  // same-origin
	cross_origin_resource_policy:        Header_Setting,  // same-origin
	origin_agent_cluster:                Header_Setting,  // ?1
	referrer_policy:                     Header_Setting,  // no-referrer
	reporting_endpoints:                 []Reporting_Endpoint,
	strict_transport_security:           Header_Setting,  // max-age=15552000; includeSubDomains
	x_content_type_options:              Header_Setting,  // nosniff
	x_dns_prefetch_control:              Header_Setting,  // off
	x_download_options:                  Header_Setting,  // noopen
	x_frame_options:                     Header_Setting,  // SAMEORIGIN
	x_permitted_cross_domain_policies:   Header_Setting,  // none
	x_xss_protection:                    Header_Setting,  // 0
	skip:                                Skip,
}

// MAX_SECURE_HEADERS is the number of fixed headers one config can send.
@(private)
MAX_SECURE_HEADERS :: 16

// NONCE_BYTES is the size of one request nonce; NONCE_B64_BYTES is its base64 length.
@(private)
NONCE_BYTES :: 16
@(private)
NONCE_B64_BYTES :: 24

// NONCE_PREFIX starts a nonce source in a CSP, and NONCE_PHRASE_BYTES is the length of one.
@(private)
NONCE_PREFIX :: "'nonce-"
@(private)
NONCE_PHRASE_BYTES :: len(NONCE_PREFIX) + NONCE_B64_BYTES + 1

// NONCE_POOL_BYTES is the random buffer that each loop keeps; one loop refills it as a whole.
@(private)
NONCE_POOL_BYTES :: 16 * 16

// Secure_Data is the prepared state of the security headers middleware: every fixed header and
// every CSP template are built once, at startup.
@(private)
Secure_Data :: struct {
	skip:         Skip,
	active:       bool,
	needs_nonce:  bool,
	headers:      [MAX_SECURE_HEADERS]Static_Header,
	header_count: int,
	csp:          Csp_Template,
	has_csp:      bool,
	csp_report:   Csp_Template,
	has_report:   bool,
}

// Secure_Setting_Row is one row of the fixed header table of secure_headers_prepare.
@(private)
Secure_Setting_Row :: struct {
	name:    string,
	setting: Header_Setting,
	def:     string, // empty when this header has no default value
}

// Secure_Req holds the base64 nonce of one request and its CSP phrase. One arena block holds both.
@(private)
Secure_Req :: struct {
	b64:    [NONCE_B64_BYTES]u8,
	phrase: [NONCE_PHRASE_BYTES]u8,
}

// Secure_Nonce is the request value that csp_nonce reads.
@(private)
Secure_Nonce :: struct {
	value:  string,
	phrase: string,
}

@(thread_local, private)
secure_nonce_pool: [NONCE_POOL_BYTES]u8
@(thread_local, private)
secure_nonce_pos: int

// secure_nonce_bytes fills out with fresh random bytes from the buffer of this loop.
@(private)
secure_nonce_bytes :: proc(out: ^[NONCE_BYTES]u8) {
	if secure_nonce_pos == 0 || secure_nonce_pos + NONCE_BYTES > len(secure_nonce_pool) {
		crypto.rand_bytes(secure_nonce_pool[:])
		secure_nonce_pos = 0
	}
	copy(out[:], secure_nonce_pool[secure_nonce_pos:secure_nonce_pos + NONCE_BYTES])
	secure_nonce_pos += NONCE_BYTES
}

// secure_request_nonce returns the nonce of this request in base64 and as a CSP phrase. It reuses
// the nonce of an earlier secure_headers middleware on the same request.
@(private)
secure_request_nonce :: proc(r: ^Request) -> (nonce, phrase: string, ok: bool) {
	if old, found := value(r, Secure_Nonce); found && len(old.value) > 0 {
		return old.value, old.phrase, true
	}
	req, err := new(Secure_Req, r.arena)
	if err != nil {
		return "", "", false
	}
	raw: [NONCE_BYTES]u8
	secure_nonce_bytes(&raw)
	enc, berr := base64.encode_into_buf(req.b64[:], raw[:])
	if berr != nil || len(enc) != NONCE_B64_BYTES {
		return "", "", false
	}
	copy(req.phrase[:], NONCE_PREFIX)
	copy(req.phrase[len(NONCE_PREFIX):], req.b64[:])
	req.phrase[NONCE_PHRASE_BYTES - 1] = '\''
	nonce = string(req.b64[:])
	phrase = string(req.phrase[:])
	if !set_value(r, Secure_Nonce{value = nonce, phrase = phrase}) {
		return "", "", false
	}
	return nonce, phrase, true
}

// csp_nonce returns the base64 nonce that the security headers middleware made for this request,
// for templates such as <script nonce="...">. It is empty when no CSP uses CSP_NONCE.
csp_nonce :: proc(r: ^Request) -> string {
	if r == nil {
		return ""
	}
	v, found := value(r, Secure_Nonce)
	return v.value if found else ""
}

// secure_header_add adds one checked fixed header to the prepared data.
@(private)
secure_header_add :: proc(d: ^Secure_Data, name, value: string, allocator: mem.Allocator) -> string {
	sh, ok := static_header(name, value, allocator)
	if !ok {
		return "a header value has a line break or is not valid"
	}
	if d.header_count >= len(d.headers) {
		return "too many security headers"
	}
	d.headers[d.header_count] = sh
	d.header_count += 1
	return ""
}

// secure_setting_add turns one Header_Setting into a fixed header.
@(private)
secure_setting_add :: proc(
	d: ^Secure_Data,
	name: string,
	setting: Header_Setting,
	def: string,
	allocator: mem.Allocator,
) -> string {
	value := ""
	send := false
	switch v in setting {
	case nil:
		if len(def) > 0 {
			value, send = def, true
		}
	case bool:
		if v {
			if len(def) == 0 {
				return "this header has no default value; set a string or false"
			}
			value, send = def, true
		}
	case string:
		value, send = v, true
	}
	if !send {
		return ""
	}
	return secure_header_add(d, name, value, allocator)
}

// secure_csp_add prepares one CSP header: a fixed header without a nonce, or a template with one.
@(private)
secure_csp_add :: proc(
	d: ^Secure_Data,
	csp: Csp,
	name: string,
	env: ^Prepare_Env,
	report_only: bool,
) -> string {
	value, problem := csp_text_build(csp, env.allocator)
	if len(problem) > 0 {
		return problem
	}
	if strings.index_byte(value, CSP_NONCE_MARK[0]) < 0 {
		return secure_header_add(d, name, value, env.allocator)
	}
	tpl, tproblem := csp_template_make(value, name, env.allocator)
	if len(tproblem) > 0 {
		return tproblem
	}
	if report_only {
		d.csp_report, d.has_report = tpl, true
	} else {
		d.csp, d.has_csp = tpl, true
	}
	d.needs_nonce = true
	return ""
}

// permission_name_ok checks a Permissions-Policy feature name.
@(private)
permission_name_ok :: proc(name: string) -> bool {
	if len(name) == 0 || name[0] < 'a' || name[0] > 'z' {
		return false
	}
	for ch in transmute([]u8)name {
		ok := (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '-'
		if !ok {
			return false
		}
	}
	return true
}

// permission_origin_ok checks an origin allowlist entry: scheme://host[:port], with no path.
@(private)
permission_origin_ok :: proc(text: string) -> bool {
	scheme_end := strings.index(text, "://")
	if scheme_end <= 0 || scheme_end + 3 >= len(text) {
		return false
	}
	bytes := transmute([]u8)text
	for ch in bytes[:scheme_end] {
		if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
			return false
		}
	}
	for ch in bytes {
		if ch <= ' ' || ch >= 0x7f {
			return false
		}
		if ch == '"' || ch == ',' || ch == ';' || ch == '(' || ch == ')' || ch == '\\' || ch == '\'' {
			return false
		}
	}
	rest := text[scheme_end + 3:]
	return !strings.contains_rune(rest, '/') && !strings.contains_rune(rest, '?') &&
		!strings.contains_rune(rest, '#')
}

// permission_problem checks one Permissions-Policy entry.
@(private)
permission_problem :: proc(p: Permission) -> string {
	if len(p.name) == 0 {
		return "a permission has no name"
	}
	if !permission_name_ok(p.name) {
		return "a permission name has a character that is not allowed"
	}
	for allow in p.allow {
		if allow == "self" || allow == "*" {
			continue
		}
		if !permission_origin_ok(allow) {
			return "an unknown permission form: use self, * or an origin such as https://app.example"
		}
	}
	return ""
}

// permissions_policy_text checks the entries and builds the Permissions-Policy value.
@(private)
permissions_policy_text :: proc(list: []Permission, allocator: mem.Allocator) -> (string, string) {
	total := 0
	for p, i in list {
		if problem := permission_problem(p); len(problem) > 0 {
			return "", problem
		}
		if i > 0 {
			total += 2
		}
		total += len(p.name) + 1
		if len(p.allow) == 1 && p.allow[0] == "*" {
			total += 1
			continue
		}
		total += 2
		for allow, j in p.allow {
			if j > 0 {
				total += 1
			}
			if allow == "self" || allow == "*" {
				total += len(allow)
			} else {
				total += len(allow) + 2
			}
		}
	}
	buf, err := make([]u8, total, allocator)
	if err != nil {
		return "", "out of memory"
	}
	off := 0
	for p, i in list {
		if i > 0 {
			copy(buf[off:], ", ")
			off += 2
		}
		off += copy(buf[off:], p.name)
		buf[off] = '='
		off += 1
		if len(p.allow) == 1 && p.allow[0] == "*" {
			buf[off] = '*'
			off += 1
			continue
		}
		buf[off] = '('
		off += 1
		for allow, j in p.allow {
			if j > 0 {
				buf[off] = ' '
				off += 1
			}
			if allow == "self" || allow == "*" {
				off += copy(buf[off:], allow)
			} else {
				buf[off] = '"'
				off += 1
				off += copy(buf[off:], allow)
				buf[off] = '"'
				off += 1
			}
		}
		buf[off] = ')'
		off += 1
	}
	return string(buf[:off]), ""
}

// reporting_endpoint_problem checks one Reporting-Endpoints entry.
@(private)
reporting_endpoint_problem :: proc(ep: Reporting_Endpoint) -> string {
	if len(ep.name) == 0 {
		return "a reporting endpoint has no name"
	}
	for ch in transmute([]u8)ep.name {
		if !header_token_char(ch) {
			return "a reporting endpoint name is not a token"
		}
	}
	if len(ep.url) == 0 || strings.index(ep.url, "://") <= 0 {
		return "a reporting endpoint URL needs a scheme, such as https://app.example/reports"
	}
	for ch in transmute([]u8)ep.url {
		if ch <= ' ' || ch >= 0x7f {
			return "a reporting endpoint URL has a space or control character"
		}
		if ch == '"' || ch == ',' || ch == ';' {
			return "a reporting endpoint URL has a quote, comma or semicolon"
		}
	}
	return ""
}

// reporting_endpoints_text checks the entries and builds the Reporting-Endpoints value.
@(private)
reporting_endpoints_text :: proc(list: []Reporting_Endpoint, allocator: mem.Allocator) -> (string, string) {
	total := 0
	for ep, i in list {
		if problem := reporting_endpoint_problem(ep); len(problem) > 0 {
			return "", problem
		}
		if i > 0 {
			total += 2
		}
		total += len(ep.name) + 3 + len(ep.url)
	}
	buf, err := make([]u8, total, allocator)
	if err != nil {
		return "", "out of memory"
	}
	off := 0
	for ep, i in list {
		if i > 0 {
			copy(buf[off:], ", ")
			off += 2
		}
		off += copy(buf[off:], ep.name)
		copy(buf[off:], "=\"")
		off += 2
		off += copy(buf[off:], ep.url)
		buf[off] = '"'
		off += 1
	}
	return string(buf[:off]), ""
}

// secure_headers_prepare checks the settings and builds every fixed header and CSP piece.
@(private)
secure_headers_prepare :: proc(cfg: Secure_Headers_Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Secure_Data)
	if d == nil {
		return p
	}
	d.skip = cfg.skip
	if !csp_is_empty(cfg.content_security_policy) {
		if p := secure_csp_add(d, cfg.content_security_policy, "Content-Security-Policy", env, false); len(p) > 0 {
			return Prepared{problem = p}
		}
	}
	if !csp_is_empty(cfg.content_security_policy_report_only) {
		problem := secure_csp_add(d, cfg.content_security_policy_report_only, "Content-Security-Policy-Report-Only", env, true)
		if len(problem) > 0 {
			return Prepared{problem = problem}
		}
	}
	if len(cfg.permissions_policy) > 0 {
		value, problem := permissions_policy_text(cfg.permissions_policy, env.allocator)
		if len(problem) > 0 {
			return Prepared{problem = problem}
		}
		if add_problem := secure_header_add(d, "Permissions-Policy", value, env.allocator); len(add_problem) > 0 {
			return Prepared{problem = add_problem}
		}
	}
	settings := [?]Secure_Setting_Row{
		{"Cross-Origin-Embedder-Policy", cfg.cross_origin_embedder_policy, ""},
		{"Cross-Origin-Opener-Policy", cfg.cross_origin_opener_policy, "same-origin"},
		{"Cross-Origin-Resource-Policy", cfg.cross_origin_resource_policy, "same-origin"},
		{"Origin-Agent-Cluster", cfg.origin_agent_cluster, "?1"},
		{"Referrer-Policy", cfg.referrer_policy, "no-referrer"},
		{"Strict-Transport-Security", cfg.strict_transport_security, "max-age=15552000; includeSubDomains"},
		{"X-Content-Type-Options", cfg.x_content_type_options, "nosniff"},
		{"X-DNS-Prefetch-Control", cfg.x_dns_prefetch_control, "off"},
		{"X-Download-Options", cfg.x_download_options, "noopen"},
		{"X-Frame-Options", cfg.x_frame_options, "SAMEORIGIN"},
		{"X-Permitted-Cross-Domain-Policies", cfg.x_permitted_cross_domain_policies, "none"},
		{"X-XSS-Protection", cfg.x_xss_protection, "0"},
	}
	for item in settings {
		if problem := secure_setting_add(d, item.name, item.setting, item.def, env.allocator); len(problem) > 0 {
			return Prepared{problem = problem}
		}
	}
	if len(cfg.reporting_endpoints) > 0 {
		value, problem := reporting_endpoints_text(cfg.reporting_endpoints, env.allocator)
		if len(problem) > 0 {
			return Prepared{problem = problem}
		}
		if add_problem := secure_header_add(d, "Reporting-Endpoints", value, env.allocator); len(add_problem) > 0 {
			return Prepared{problem = add_problem}
		}
	}
	d.active = d.header_count > 0 || d.has_csp || d.has_report
	return Prepared{data = d}
}

// secure_add_csp fills the nonce into one prepared CSP template and sets the header. It returns
// false when the request arena has no memory.
@(private)
secure_add_csp :: proc(r: ^Request, t: Csp_Template, phrase: string) -> bool {
	total := t.literal_bytes + t.nonce_count * len(phrase)
	buf, err := make([]u8, total, r.arena)
	if err != nil {
		return false
	}
	off := 0
	for piece, i in t.pieces {
		if len(piece) > 0 {
			off += copy(buf[off:], piece)
		}
		if i < t.nonce_count {
			off += copy(buf[off:], phrase)
		}
	}
	return header(r, t.name, string(buf[:off]))
}

// secure_headers_failed is the answer of a request whose nonce or CSP text could not be made.
@(private)
secure_headers_failed :: proc() -> Res {
	return Http_Error{status = 500, message = "security headers failed"}
}

// secure_headers_run sets the prepared headers before next. A later header call with the same name
// replaces one, so a handler that sets its own security header wins over the default.
@(private)
secure_headers_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Secure_Data)(data)
	if !d.active || (d.skip != nil && d.skip(c)) {
		return next(c)
	}
	phrase := ""
	nonce_ok := true
	if d.needs_nonce {
		_, phrase, nonce_ok = secure_request_nonce(c)
	}
	if !nonce_ok {
		return secure_headers_failed()
	}
	if !header_static_list(c, d.headers[:d.header_count]) {
		return secure_headers_failed()
	}
	if d.has_csp && !secure_add_csp(c, d.csp, phrase) {
		return secure_headers_failed()
	}
	if d.has_report && !secure_add_csp(c, d.csp_report, phrase) {
		return secure_headers_failed()
	}
	return next(c)
}
