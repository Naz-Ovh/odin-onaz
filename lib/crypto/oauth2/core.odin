// Sans-I/O OAuth 2.0 protocol core: encoding, URLs, callbacks, bodies and parsing.
package oauth2

import "base:runtime"
import "core:crypto"
import "core:strings"

@(private)
hex_digit :: proc "contextless" (c: u8) -> (u8, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

// write_percent_encoded writes s using strict RFC 3986 percent encoding.
write_percent_encoded :: proc(b: ^strings.Builder, s: string) {
	hex := "0123456789ABCDEF"
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '-', '.', '_', '~':
			strings.write_byte(b, c)
		case:
			strings.write_byte(b, '%')
			strings.write_byte(b, hex[c >> 4])
			strings.write_byte(b, hex[c & 0x0f])
		}
	}
}

@(private)
write_form_pair :: proc(b: ^strings.Builder, first: ^bool, name, value: string) {
	if !first^ {
		strings.write_byte(b, '&')
	}
	first^ = false
	write_percent_encoded(b, name)
	strings.write_byte(b, '=')
	write_percent_encoded(b, value)
}

@(private)
write_url_pair :: proc(b: ^strings.Builder, first: ^bool, delim: u8, name, value: string) {
	if first^ {
		if delim != 0 {
			strings.write_byte(b, delim)
		}
		first^ = false
	} else {
		strings.write_byte(b, '&')
	}
	write_percent_encoded(b, name)
	strings.write_byte(b, '=')
	write_percent_encoded(b, value)
}

@(private)
join_scopes :: proc(scopes: []string, allocator: runtime.Allocator) -> string {
	if len(scopes) == 0 {
		return ""
	}
	b := strings.builder_make(allocator)
	for s, i in scopes {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, s)
	}
	return strings.to_string(b)
}

@(private)
clone_owned :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	out, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	return out, .None
}

@(private)
replace_owned :: proc(dst: ^string, value: string, allocator: runtime.Allocator) {
	if len(dst^) > 0 {
		runtime.delete(dst^, allocator)
	}
	dst^ = value
}

@(private)
free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		runtime.delete(s, allocator)
	}
}

// percent_decode_owned decodes %XX escapes into a newly owned string.
@(private)
percent_decode_owned :: proc(s: string, plus_as_space: bool, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	needs_decode := false
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '%' || (plus_as_space && c == '+') {
			needs_decode = true
			break
		}
	}
	if !needs_decode {
		return clone_owned(s, allocator)
	}
	b := strings.builder_make(allocator)
	ok := false
	defer if !ok {
		strings.builder_destroy(&b)
	}
	for i := 0; i < len(s); {
		c := s[i]
		if c == '%' {
			if i + 2 >= len(s) {
				return "", .Invalid_Response
			}
			hi, hi_ok := hex_digit(s[i + 1])
			lo, lo_ok := hex_digit(s[i + 2])
			if !hi_ok || !lo_ok {
				return "", .Invalid_Response
			}
			strings.write_byte(&b, hi * 16 + lo)
			i += 3
			continue
		}
		if plus_as_space && c == '+' {
			strings.write_byte(&b, ' ')
			i += 1
			continue
		}
		strings.write_byte(&b, c)
		i += 1
	}
	ok = true
	return strings.to_string(b), .None
}

// build_auth_url builds the authorization endpoint URL with optional PKCE and extras.
@(require_results)
build_auth_url :: proc(cfg: Config, state: string, pkce: ^Pkce = nil, extra_params: []Param = nil, allocator := context.allocator) -> (string, Error) {
	if len(cfg.auth_url) == 0 || len(cfg.client_id) == 0 || len(cfg.redirect_url) == 0 {
		return "", .Invalid_Argument
	}
	for p in extra_params {
		if len(p.name) == 0 {
			return "", .Invalid_Argument
		}
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, cfg.auth_url)
	has_query := strings.index_byte(cfg.auth_url, '?') >= 0
	delim: u8 = '?'
	if has_query {
		delim = '&'
	}
	if has_query || len(cfg.auth_url) > 0 {
		last := cfg.auth_url[len(cfg.auth_url) - 1]
		if last == '?' || last == '&' {
			delim = 0
		}
	}
	first := true
	write_url_pair(&b, &first, delim, "response_type", "code")
	write_url_pair(&b, &first, 0, "client_id", cfg.client_id)
	write_url_pair(&b, &first, 0, "redirect_uri", cfg.redirect_url)
	if len(state) > 0 {
		write_url_pair(&b, &first, 0, "state", state)
	}
	scope := join_scopes(cfg.scopes, allocator)
	if len(scope) > 0 {
		defer runtime.delete(scope, allocator)
		write_url_pair(&b, &first, 0, "scope", scope)
	}
	if pkce != nil {
		write_url_pair(&b, &first, 0, "code_challenge", string(pkce.challenge[:]))
		write_url_pair(&b, &first, 0, "code_challenge_method", "S256")
	}
	for p in extra_params {
		write_url_pair(&b, &first, 0, p.name, p.value)
	}
	return strings.to_string(b), .None
}

@(private)
callback_query :: proc(s: string) -> string {
	rest := s
	if idx := strings.index_byte(rest, '?'); idx >= 0 {
		rest = rest[idx + 1:]
	} else if strings.index(rest, "://") >= 0 {
		return ""
	}
	if idx := strings.index_byte(rest, '#'); idx >= 0 {
		rest = rest[:idx]
	}
	return rest
}

@(private)
constant_time_equal :: proc(a, b: string) -> bool {
	return crypto.compare_constant_time(transmute([]u8)a, transmute([]u8)b) == 1
}

// parse_callback parses a redirect URL or query, checking state in constant time.
@(require_results)
parse_callback :: proc(query_or_url: string, expected_state: string, allocator := context.allocator) -> (Callback_Result, Error) {
	res := Callback_Result{allocator = allocator}
	keep := false
	defer if !keep {
		callback_destroy(&res)
	}
	query := callback_query(query_or_url)
	start := 0
	for {
		end := len(query)
		rel := strings.index_byte(query[start:], '&')
		if rel >= 0 {
			end = start + rel
		}
		pair := query[start:end]
		if len(pair) > 0 {
			key_raw, value_raw: string
			if eq := strings.index_byte(pair, '='); eq >= 0 {
				key_raw = pair[:eq]
				value_raw = pair[eq + 1:]
			} else {
				key_raw = pair
			}
			key, kerr := percent_decode_owned(key_raw, false, allocator)
			if kerr != .None {
				return {}, kerr
			}
			known := key == "code" || key == "state" || key == "error" || key == "error_description" || key == "error_uri"
			if !known {
				free_string(key, allocator)
			} else {
				value, verr := percent_decode_owned(value_raw, false, allocator)
				if verr != .None {
					free_string(key, allocator)
					return {}, verr
				}
				switch key {
				case "code":
					replace_owned(&res.code, value, allocator)
				case "state":
					replace_owned(&res.state, value, allocator)
				case "error":
					replace_owned(&res.error_code, value, allocator)
				case "error_description":
					replace_owned(&res.error_description, value, allocator)
				case "error_uri":
					replace_owned(&res.error_uri, value, allocator)
				}
				free_string(key, allocator)
			}
		}
		if rel < 0 {
			break
		}
		start = end + 1
	}
	if !constant_time_equal(res.state, expected_state) {
		return {}, .State_Mismatch
	}
	if len(res.error_code) > 0 {
		keep = true
		return res, .OAuth_Error
	}
	if len(res.code) == 0 {
		return {}, .Invalid_Response
	}
	keep = true
	return res, .None
}

@(private)
write_client_auth :: proc(b: ^strings.Builder, first: ^bool, cfg: Config) {
	switch cfg.auth_style {
	case .Client_Secret_Basic:
		// Credentials go in the Authorization header in client.odin.
	case .Client_Secret_Post:
		write_form_pair(b, first, "client_id", cfg.client_id)
		if len(cfg.client_secret) > 0 {
			write_form_pair(b, first, "client_secret", cfg.client_secret)
		}
	case .None:
		write_form_pair(b, first, "client_id", cfg.client_id)
	}
}

// build_exchange_body builds the form-encoded authorization_code token request body.
@(require_results)
build_exchange_body :: proc(cfg: Config, code: string, pkce: ^Pkce = nil, allocator := context.allocator) -> (string, Error) {
	if len(cfg.client_id) == 0 || len(code) == 0 || len(cfg.redirect_url) == 0 {
		return "", .Invalid_Argument
	}
	if pkce != nil && (pkce.verifier_len <= 0 || pkce.verifier_len > len(pkce.verifier)) {
		return "", .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	first := true
	write_form_pair(&b, &first, "grant_type", "authorization_code")
	write_form_pair(&b, &first, "code", code)
	write_form_pair(&b, &first, "redirect_uri", cfg.redirect_url)
	if pkce != nil {
		write_form_pair(&b, &first, "code_verifier", string(pkce.verifier[:pkce.verifier_len]))
	}
	write_client_auth(&b, &first, cfg)
	return strings.to_string(b), .None
}

// build_refresh_body builds the form-encoded refresh_token request body.
@(require_results)
build_refresh_body :: proc(cfg: Config, refresh_tok: string, allocator := context.allocator) -> (string, Error) {
	if len(cfg.client_id) == 0 || len(refresh_tok) == 0 {
		return "", .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	first := true
	write_form_pair(&b, &first, "grant_type", "refresh_token")
	write_form_pair(&b, &first, "refresh_token", refresh_tok)
	write_client_auth(&b, &first, cfg)
	return strings.to_string(b), .None
}

// build_client_credentials_body builds the form-encoded client_credentials request body.
@(require_results)
build_client_credentials_body :: proc(cfg: Config, allocator := context.allocator) -> (string, Error) {
	if len(cfg.client_id) == 0 {
		return "", .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	first := true
	write_form_pair(&b, &first, "grant_type", "client_credentials")
	scope := join_scopes(cfg.scopes, allocator)
	if len(scope) > 0 {
		defer runtime.delete(scope, allocator)
		write_form_pair(&b, &first, "scope", scope)
	}
	write_client_auth(&b, &first, cfg)
	return strings.to_string(b), .None
}

// build_device_authorize_body builds the form-encoded device authorization request body.
@(require_results)
build_device_authorize_body :: proc(cfg: Config, allocator := context.allocator) -> (string, Error) {
	if len(cfg.client_id) == 0 {
		return "", .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	first := true
	write_form_pair(&b, &first, "client_id", cfg.client_id)
	if cfg.auth_style == .Client_Secret_Post && len(cfg.client_secret) > 0 {
		write_form_pair(&b, &first, "client_secret", cfg.client_secret)
	}
	scope := join_scopes(cfg.scopes, allocator)
	if len(scope) > 0 {
		defer runtime.delete(scope, allocator)
		write_form_pair(&b, &first, "scope", scope)
	}
	return strings.to_string(b), .None
}

// build_device_token_body builds the form-encoded RFC 8628 device token poll body.
@(require_results)
build_device_token_body :: proc(cfg: Config, device_code: string, allocator := context.allocator) -> (string, Error) {
	if len(cfg.client_id) == 0 || len(device_code) == 0 {
		return "", .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	first := true
	write_form_pair(&b, &first, "grant_type", "urn:ietf:params:oauth:grant-type:device_code")
	write_form_pair(&b, &first, "device_code", device_code)
	write_client_auth(&b, &first, cfg)
	return strings.to_string(b), .None
}

// build_revoke_body builds the form-encoded RFC 7009 token revocation request body.
@(require_results)
build_revoke_body :: proc(cfg: Config, token: string, token_type_hint: string = "", allocator := context.allocator) -> (string, Error) {
	if len(cfg.client_id) == 0 || len(token) == 0 {
		return "", .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	first := true
	write_form_pair(&b, &first, "token", token)
	if len(token_type_hint) > 0 {
		write_form_pair(&b, &first, "token_type_hint", token_type_hint)
	}
	write_client_auth(&b, &first, cfg)
	return strings.to_string(b), .None
}

