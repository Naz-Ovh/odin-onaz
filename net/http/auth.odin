package http

import "base:runtime"
import "core:encoding/base64"
import "core:strings"

// Basic_Credentials is one explicit username/password pair for HTTP
// Basic authentication (RFC 7613). The strings are borrowed: the
// package base64-encodes them into an Authorization header at send
// time and never retains them. set distinguishes "no explicit
// credentials" from a deliberately empty user or password.
Basic_Credentials :: struct {
	username: string,
	password: string,
	set:      bool,
}

// free_basic_credentials releases credentials allocated by
// basic_credentials_from_url. Explicit caller credentials (borrowed
// strings) must not be passed here.
free_basic_credentials :: proc(creds: Basic_Credentials, allocator := context.allocator) {
	if len(creds.username) > 0 {
		runtime.delete(creds.username, allocator)
	}
	if len(creds.password) > 0 {
		runtime.delete(creds.password, allocator)
	}
}

hex_value :: proc "contextless" (c: byte) -> (value: u8, ok: bool) {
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

// percent_decode_userinfo decodes %XX escapes in a URL userinfo part.
// A '%' not followed by two hex digits and a literal '+' pass through
// unchanged: userinfo is not form encoding.
percent_decode_userinfo :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	for i := 0; i < len(s); {
		if s[i] == '%' && i + 2 < len(s) {
			hi, ok_hi := hex_value(s[i + 1])
			lo, ok_lo := hex_value(s[i + 2])
			if ok_hi && ok_lo {
				strings.write_byte(&b, hi * 16 + lo)
				i += 3
				continue
			}
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b), nil
}

// basic_credentials_from_url extracts Basic credentials from a URL's
// userinfo: percent-decoded username and password (empty password
// when the URL has no ':' in userinfo). set is false when the URL
// carries no userinfo. Strings are allocated with allocator; release
// with free_basic_credentials.
@(require_results)
basic_credentials_from_url :: proc(url: string, allocator := context.allocator) -> (Basic_Credentials, Error) {
	parsed, perr := parse_url(url)
	if perr != nil {
		return {}, perr
	}
	if len(parsed.userinfo) == 0 {
		return {}, nil
	}
	username, uerr := percent_decode_userinfo(parsed.username, allocator)
	if uerr != nil {
		return {}, uerr
	}
	password := ""
	if parsed.has_password {
		pw, pwerr := percent_decode_userinfo(parsed.password, allocator)
		if pwerr != nil {
			runtime.delete(username, allocator)
			return {}, pwerr
		}
		password = pw
	}
	return Basic_Credentials{username = username, password = password, set = true}, nil
}

// basic_auth_header_value builds the Authorization header value for
// creds: "Basic " followed by base64(username ":" password). The
// result is allocated with allocator.
@(require_results)
basic_auth_header_value :: proc(creds: Basic_Credentials, allocator := context.allocator) -> (string, Error) {
	prefix := "Basic "
	stack_raw: [512]byte
	raw_heap: []byte
	defer if raw_heap != nil {
		runtime.delete(raw_heap, allocator)
	}
	raw: []byte
	if len(creds.username) < len(stack_raw) && len(creds.password) <= len(stack_raw) - 1 - len(creds.username) {
		n := copy(stack_raw[:], transmute([]byte)creds.username)
		stack_raw[n] = ':'
		n += 1
		n += copy(stack_raw[n:], transmute([]byte)creds.password)
		raw = stack_raw[:n]
	} else {
		if len(creds.password) > max(int) - 1 - len(creds.username) {
			return "", runtime.Allocator_Error.Out_Of_Memory
		}
		total := len(creds.username) + 1 + len(creds.password)
		heap_raw, aerr := make([]byte, total, allocator)
		if aerr != nil {
			return "", aerr
		}
		raw_heap = heap_raw
		n := copy(heap_raw, transmute([]byte)creds.username)
		heap_raw[n] = ':'
		n += 1
		copy(heap_raw[n:], transmute([]byte)creds.password)
		raw = heap_raw
	}
	encoded_len := base64.encoded_len(raw, {})
	if encoded_len > max(int) - len(prefix) {
		return "", runtime.Allocator_Error.Out_Of_Memory
	}
	out, aerr := make([]byte, len(prefix) + encoded_len, allocator)
	if aerr != nil {
		return "", aerr
	}
	copy(out, transmute([]byte)prefix)
	if _, berr := base64.encode_into_buf(out[len(prefix):], raw, base64.ENC_TABLE, {}); berr != nil {
		runtime.delete(out, allocator)
		return "", Http_Error.Bad_State
	}
	return string(out), nil
}

// has_header reports whether headers already carry name
// (case-insensitive).
has_header :: proc(headers: []Header, name: string) -> bool {
	for header in headers {
		if eq_ignore_case(header.name, name) {
			return true
		}
	}
	return false
}

// augment_request_headers returns the headers for one send: headers
// plus, when the caller supplied none, an Authorization header from
// creds (or, when creds.set is false, the URL userinfo) and a Cookie
// header from jar matching url. When nothing is added the input
// slice is returned unchanged. added_auth/added_cookie own their
// strings: free them after send returns, then delete out when it is
// a different slice than the input.
augment_request_headers :: proc(headers: []Header, url: string, creds: Basic_Credentials, jar: ^Cookie_Jar, now_unix: i64, allocator: runtime.Allocator) -> (out: []Header, added_auth: string, added_cookie: string, err: Error) {
	auth_value := ""
	extra := 0
	if !has_header(headers, "Authorization") {
		auth_creds := creds
		url_creds: Basic_Credentials
		own_url_creds := false
		if !auth_creds.set {
			extracted, cerr := basic_credentials_from_url(url, allocator)
			if cerr != nil {
				return nil, "", "", cerr
			}
			if extracted.set {
				auth_creds = extracted
				url_creds = extracted
				own_url_creds = true
			}
		}
		if auth_creds.set {
			value, verr := basic_auth_header_value(auth_creds, allocator)
			if own_url_creds {
				free_basic_credentials(url_creds, allocator)
			}
			if verr != nil {
				return nil, "", "", verr
			}
			auth_value = value
			extra += 1
		}
	}
	cookie_value := ""
	if jar != nil && !has_header(headers, "Cookie") {
		value, cerr := cookie_jar_cookie_header(jar, url, now_unix, allocator)
		if cerr != nil {
			if len(auth_value) > 0 {
				runtime.delete(auth_value, allocator)
			}
			return nil, "", "", cerr
		}
		if len(value) > 0 {
			cookie_value = value
			extra += 1
		}
	}
	if extra == 0 {
		return headers, "", "", nil
	}
	merged, merr := make([]Header, len(headers) + extra, allocator)
	if merr != nil {
		if len(auth_value) > 0 {
			runtime.delete(auth_value, allocator)
		}
		if len(cookie_value) > 0 {
			runtime.delete(cookie_value, allocator)
		}
		return nil, "", "", merr
	}
	copy(merged, headers)
	at := len(headers)
	if len(auth_value) > 0 {
		merged[at] = Header{name = "Authorization", value = auth_value}
		at += 1
	}
	if len(cookie_value) > 0 {
		merged[at] = Header{name = "Cookie", value = cookie_value}
		at += 1
	}
	return merged, auth_value, cookie_value, nil
}
