package middleware


import "base:intrinsics"
import "core:mem"

// Token_From selects the one source a Bearer or Jwt token comes from. Its zero value reads
// the Authorization header with scheme Bearer. Choose one source; mixing forms is an app_error.
Token_From :: struct {
	header: string, // Header name. Empty with cookie and query also empty means "Authorization".
	scheme: string, // Required "<scheme> " prefix in that header. Empty means any token text. Needs header.
	cookie: string, // Cookie name to read instead of a header.
	query:  string, // Query key to read (decoded) instead of a header.
}

// Token_State is the outcome of reading a token from a request.
Token_State :: enum u8 {
	None,
	Ok,
	Malformed,
	Out_Of_Memory,
}

// token_from_check fills the default source and validates every field once, at startup.
@(require_results)
token_from_check :: proc(from: Token_From) -> (Token_From, string) {
	f := from
	if (len(f.header) > 0 && (len(f.cookie) > 0 || len(f.query) > 0)) || (len(f.cookie) > 0 && len(f.query) > 0) {
		return {}, "choose one token source"
	}
	if len(f.cookie) == 0 && len(f.query) == 0 && len(f.header) == 0 {
		f.header = "Authorization"
		if len(f.scheme) == 0 {
			f.scheme = "Bearer"
		}
	}
	if len(f.scheme) > 0 && len(f.header) == 0 {
		return {}, "a scheme requires a header"
	}
	sources := [?]string{f.header, f.scheme, f.cookie, f.query}
	for s in sources {
		for ch in transmute([]u8)s {
			if !header_token_char(ch) {
				return {}, "invalid token source"
			}
		}
	}
	return f, ""
}

// token_from_clone copies the strings of a token source for the life of the app.
@(require_results)
token_from_clone :: proc(f: Token_From, allocator: mem.Allocator) -> (Token_From, bool) {
	out := f
	header, hok := clone_text(f.header, allocator)
	scheme, sok := clone_text(f.scheme, allocator)
	cookie_name, cok := clone_text(f.cookie, allocator)
	query_name, qok := clone_text(f.query, allocator)
	if !hok || !sok || !cok || !qok {
		return {}, false
	}
	out.header, out.scheme, out.cookie, out.query = header, scheme, cookie_name, query_name
	return out, true
}

// auth_query_decode decodes a query token and distinguishes malformed input from allocation failure.
@(private, require_results)
auth_query_decode :: proc(r: ^Request, raw: string) -> (string, bool, bool) {
	if len(raw) > 8192 * 3 { return "", false, false }
	needs_decode := false
	for ch in transmute([]u8)raw {
		if ch == '%' || ch == '+' { needs_decode = true; break }
	}
	if !needs_decode { return raw, true, false }
	buf, err := make([]u8, len(raw), r.arena)
	if err != nil { return "", false, true }
	i, n := 0, 0
	for i < len(raw) {
		if raw[i] == '%' {
			if len(raw) - i < 3 { return "", false, false }
			hi, hi_ok := hex_nibble(raw[i + 1])
			lo, lo_ok := hex_nibble(raw[i + 2])
			if !hi_ok || !lo_ok { return "", false, false }
			buf[n] = hi << 4 | lo
			i += 3
		} else {
			buf[n] = ' ' if raw[i] == '+' else raw[i]
			i += 1
		}
		n += 1
	}
	return string(buf[:n]), true, false
}

// token_bytes_printable checks that every byte is 0x21..0x7e, eight bytes at a time.
// Bounds hold because the word loop runs only while i+8 <= len and the tail while i < len.
@(private, require_results)
token_bytes_printable :: #force_inline proc(token: string) -> bool {
	bytes := transmute([]u8)token
	i := 0
	for ; i + 8 <= len(bytes); i += 8 {
		word := intrinsics.unaligned_load((^u64)(&bytes[i]))
		if (word & 0x8080808080808080) != 0 {
			return false
		}
		if ((word - 0x2121212121212121) & (~word) & 0x8080808080808080) != 0 {
			return false
		}
		flipped := word ~ 0x7f7f7f7f7f7f7f7f
		if ((flipped - 0x0101010101010101) & (~flipped) & 0x8080808080808080) != 0 {
			return false
		}
	}
	for ; i < len(bytes); i += 1 {
		ch := bytes[i]
		if ch <= 0x20 || ch >= 0x7f {
			return false
		}
	}
	return true
}

// token_read reads and checks one token from the source of from.
@(require_results)
token_read :: #force_inline proc(r: ^Request, from: Token_From) -> (token: string, state: Token_State) {
	present := false
	malformed := false
	if len(from.header) > 0 {
		for h in r.req_headers {
			if eq_ci_ascii(h.name, from.header) {
				malformed = malformed || present
				present = true
				token = trim_ows(h.value)
			}
		}
		if present && len(from.scheme) > 0 {
			ok: bool
			token, ok = parse_bearer_token(token, from.scheme)
			malformed = malformed || !ok
		}
	} else if len(from.cookie) > 0 {
		token = cookie(r, from.cookie)
		present = len(token) > 0
	} else {
		token, present = query_raw(r, from.query)
		if present {
			valid, oom: bool
			token, valid, oom = auth_query_decode(r, token)
			if oom {
				return "", .Out_Of_Memory
			}
			malformed = malformed || !valid
		}
	}
	if !present {
		return "", .None
	}
	if malformed || len(token) == 0 || len(token) > 8192 || !token_bytes_printable(token) {
		return "", .Malformed
	}
	return token, .Ok
}
