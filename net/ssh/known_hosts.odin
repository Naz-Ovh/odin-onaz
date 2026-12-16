// known_hosts line matching (plain patterns, wildcards, negations and
// |1| HMAC-SHA1 hashed hostnames) with zero allocation.
package ssh

import "core:crypto"
import "core:crypto/hmac"
import "core:encoding/base64"

// parse_known_hosts_line matches host against one known_hosts line (plain
// patterns, wildcards, negations and |1| HMAC-SHA1 hashed hostnames). On a
// match, key_blob borrows the base64 key field from line.
@(require_results)
parse_known_hosts_line :: proc(line: string, host: string) -> (matched: bool, key_blob: []u8, err: Error) {
	s := line
	pos := 0
	skip_line_space(s, &pos)
	if pos >= len(s) || s[pos] == '#' {
		return false, nil, .None
	}
	// Skip @cert-authority / @revoked markers.
	if s[pos] == '@' {
		if !skip_field(s, &pos) {
			return false, nil, .Invalid_Key
		}
		skip_line_space(s, &pos)
	}
	host_start := pos
	if !skip_field(s, &pos) {
		return false, nil, .Invalid_Key
	}
	host_field := s[host_start:pos]
	skip_line_space(s, &pos)
	type_start := pos
	if !skip_field(s, &pos) {
		return false, nil, .Invalid_Key
	}
	key_type := s[type_start:pos]
	skip_line_space(s, &pos)
	blob_start := pos
	if !skip_field(s, &pos) {
		return false, nil, .Invalid_Key
	}
	blob_field := s[blob_start:pos]
	m, merr := known_hosts_host_match(host_field, host)
	if merr != .None {
		return false, nil, merr
	}
	if !m {
		return false, nil, .None
	}
	if !is_known_key_alg(key_type) {
		return false, nil, .Unsupported_Algorithm
	}
	if len(blob_field) == 0 {
		return false, nil, .Invalid_Key
	}
	return true, transmute([]u8)blob_field, .None
}

@(private)
skip_line_space :: proc(s: string, pos: ^int) {
	for pos^ < len(s) && (s[pos^] == ' ' || s[pos^] == '\t') {
		pos^ += 1
	}
}

@(private)
skip_field :: proc(s: string, pos: ^int) -> bool {
	start := pos^
	for pos^ < len(s) && s[pos^] != ' ' && s[pos^] != '\t' && s[pos^] != '\n' && s[pos^] != '\r' {
		pos^ += 1
	}
	return pos^ > start
}

@(private)
known_hosts_host_match :: proc(field, host: string) -> (bool, Error) {
	neg_match, pos_match := false, false
	start := 0
	for i in 0 ..= len(field) {
		if i != len(field) && field[i] != ',' {
			continue
		}
		if i == start {
			return false, .Invalid_Key
		}
		pat := field[start:i]
		start = i + 1
		neg := false
		if len(pat) > 0 && pat[0] == '!' {
			neg = true
			pat = pat[1:]
		}
		if len(pat) == 0 {
			return false, .Invalid_Key
		}
		this_match := false
		if len(pat) >= 4 && pat[:3] == "|1|" {
			hm, herr := hashed_host_match(pat, host)
			if herr != .None {
				return false, herr
			}
			this_match = hm
		} else {
			this_match = glob_match_nocase(pat, host)
		}
		if neg && this_match {
			neg_match = true
		} else if !neg && this_match {
			pos_match = true
		}
	}
	if neg_match {
		return false, .None
	}
	return pos_match, .None
}

@(private)
hashed_host_match :: proc(pat, host: string) -> (bool, Error) {
	// |1|<salt b64>|<hmac b64>
	if len(pat) <= 3 {
		return false, .Invalid_Key
	}
	rest := pat[3:]
	sep := -1
	for i in 0 ..< len(rest) {
		if rest[i] == '|' {
			sep = i
			break
		}
	}
	if sep <= 0 || sep == len(rest) - 1 {
		return false, .Invalid_Key
	}
	salt_b64 := rest[:sep]
	hash_b64 := rest[sep + 1:]
	salt_buf: [64]u8 = {}
	mac_buf: [20]u8 = {}
	salt_len, serr := base64.decoded_len(salt_b64)
	if serr != .None || salt_len <= 0 || salt_len > len(salt_buf) {
		return false, .Invalid_Key
	}
	salt, sdec := base64.decode_into_buf(salt_buf[:], salt_b64, base64.DEC_TABLE, {.Strict})
	if sdec != nil || len(salt) != salt_len {
		return false, .Invalid_Key
	}
	hash_len, herr := base64.decoded_len(hash_b64)
	if herr != .None || hash_len != 20 {
		return false, .Invalid_Key
	}
	expected: [20]u8 = {}
	decoded, hdec := base64.decode_into_buf(expected[:], hash_b64, base64.DEC_TABLE, {.Strict})
	if hdec != nil || len(decoded) != 20 {
		return false, .Invalid_Key
	}
	hmac.sum(.Insecure_SHA1, mac_buf[:20], transmute([]u8)host, salt)
	return crypto.compare_constant_time(mac_buf[:20], expected[:]) == 1, .None
}

@(private)
ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private)
glob_match_nocase :: proc(pat, text: string) -> bool {
	pi, ti := 0, 0
	star_pi, star_ti := -1, 0
	for ti < len(text) {
		if pi < len(pat) {
			pc := ascii_lower(pat[pi])
			tc := ascii_lower(text[ti])
			if pc == '?' || pc == tc {
				pi += 1
				ti += 1
				continue
			}
			if pc == '*' {
				star_pi = pi
				star_ti = ti
				pi += 1
				continue
			}
		}
		if star_pi >= 0 {
			pi = star_pi + 1
			star_ti += 1
			ti = star_ti
			continue
		}
		return false
	}
	for pi < len(pat) && pat[pi] == '*' {
		pi += 1
	}
	return pi == len(pat)
}
