// otpauth:// URI parsing, formatting and percent-encoding helpers.
package totp

import "base:runtime"
import "core:mem"

// Uri_Kind selects TOTP or HOTP provisioning.
Uri_Kind :: enum u8 {
	TOTP,
	HOTP,
}

// Otp_Auth_Uri is a parsed or format-ready otpauth URI. Parse allocates issuer,
// account and secret from the provided allocator; release them with uri_destroy.
Otp_Auth_Uri :: struct {
	kind:      Uri_Kind,
	issuer:    string,
	account:   string,
	secret:    []u8,
	algorithm: Algorithm,
	digits:    u8,
	period:    u64,
	counter:   u64,
}

// OTPAUTH_SCHEME is the fixed URI scheme prefix.
OTPAUTH_SCHEME :: "otpauth://"

@(rodata)
HEX_UPPER := [16]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'D', 'E', 'F'}

@(private, require_results)
is_unreserved :: proc(c: u8) -> bool {
	if c >= 'A' && c <= 'Z' {
		return true
	}
	if c >= 'a' && c <= 'z' {
		return true
	}
	if c >= '0' && c <= '9' {
		return true
	}
	return c == '-' || c == '.' || c == '_' || c == '~'
}

@(private, require_results)
hex_value :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

@(private, require_results)
ascii_equal_ignore_case :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += u8('a' - 'A')
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += u8('a' - 'A')
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@(private, require_results)
index_byte :: proc(s: string, needle: u8) -> int {
	for i in 0 ..< len(s) {
		if s[i] == needle {
			return i
		}
	}
	return -1
}

@(private, require_results)
percent_encoded_len :: proc(s: string) -> int {
	n := 0
	for i in 0 ..< len(s) {
		if is_unreserved(s[i]) {
			n += 1
		} else {
			n += 3
		}
	}
	return n
}

@(private, require_results)
percent_encode_into :: proc(dst: []u8, s: string) -> int {
	pos := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if is_unreserved(c) {
			dst[pos] = c
			pos += 1
		} else {
			dst[pos] = '%'
			dst[pos + 1] = HEX_UPPER[c >> 4]
			dst[pos + 2] = HEX_UPPER[c & 15]
			pos += 3
		}
	}
	return pos
}

@(private, require_results)
percent_decoded_len :: proc(s: string) -> (int, bool) {
	n := 0
	i := 0
	for i < len(s) {
		if s[i] == '%' {
			if i + 2 >= len(s) {
				return 0, false
			}
			_, hi_ok := hex_value(s[i + 1])
			_, lo_ok := hex_value(s[i + 2])
			if !hi_ok || !lo_ok {
				return 0, false
			}
			i += 3
		} else {
			i += 1
		}
		n += 1
	}
	return n, true
}

@(private)
percent_decode_into :: proc(dst: []u8, s: string, plus_as_space: bool) {
	out := 0
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '%' {
			hi, _ := hex_value(s[i + 1])
			lo, _ := hex_value(s[i + 2])
			dst[out] = (hi << 4) | lo
			out += 1
			i += 3
		} else if plus_as_space && c == '+' {
			dst[out] = ' '
			out += 1
			i += 1
		} else {
			dst[out] = c
			out += 1
			i += 1
		}
	}
}

@(private, require_results)
decode_percent_alloc :: proc(s: string, plus_as_space: bool, allocator: runtime.Allocator) -> (string, Error) {
	n, ok := percent_decoded_len(s)
	if !ok {
		return "", .Invalid_Uri
	}
	if n == 0 {
		return "", .None
	}
	buf, aerr := make([]u8, n, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	percent_decode_into(buf, s, plus_as_space)
	return string(buf), .None
}

@(private, require_results)
parse_decimal_u64 :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	value: u64 = 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if value > (max(u64) - d) / 10 {
			return 0, false
		}
		value = value * 10 + d
	}
	return value, true
}

@(private, require_results)
decimal_len_u64 :: proc(value: u64) -> int {
	n := 1
	v := value
	for v >= 10 {
		v /= 10
		n += 1
	}
	return n
}

@(private, require_results)
write_decimal_u64 :: proc(dst: []u8, value: u64) -> int {
	if value == 0 {
		dst[0] = '0'
		return 1
	}
	tmp: [20]u8
	n := 0
	v := value
	for v > 0 {
		tmp[n] = u8('0') + u8(v % 10)
		n += 1
		v /= 10
	}
	for i in 0 ..< n {
		dst[i] = tmp[n - 1 - i]
	}
	return n
}

@(private, require_results)
append_string :: proc(dst: []u8, pos: int, s: string) -> int {
	copy(dst[pos:], transmute([]u8)s)
	return pos + len(s)
}

@(private, require_results)
algorithm_name :: proc(algorithm: Algorithm) -> string {
	switch algorithm {
	case .SHA1:
		return "SHA1"
	case .SHA256:
		return "SHA256"
	case .SHA512:
		return "SHA512"
	}
	return ""
}

@(private, require_results)
algorithm_from_name :: proc(name: string) -> (Algorithm, bool) {
	if ascii_equal_ignore_case(name, "SHA1") {
		return .SHA1, true
	}
	if ascii_equal_ignore_case(name, "SHA256") {
		return .SHA256, true
	}
	if ascii_equal_ignore_case(name, "SHA512") {
		return .SHA512, true
	}
	return .SHA1, false
}

@(private)
Uri_Params :: struct {
	secret:        string,
	issuer:        string,
	algorithm:     string,
	digits:        string,
	period:        string,
	counter:       string,
	has_secret:    bool,
	has_issuer:    bool,
	has_algorithm: bool,
	has_digits:    bool,
	has_period:    bool,
	has_counter:   bool,
}

@(private, require_results)
parse_query_params :: proc(query: string) -> (params: Uri_Params, err: Error) {
	if len(query) == 0 {
		return params, .None
	}
	start := 0
	for start <= len(query) {
		end := start
		for end < len(query) && query[end] != '&' {
			end += 1
		}
		seg := query[start:end]
		if len(seg) > 0 {
			eq := index_byte(seg, '=')
			if eq < 0 {
				return params, .Invalid_Uri
			}
			key := seg[:eq]
			val := seg[eq + 1:]
			if ascii_equal_ignore_case(key, "secret") {
				if params.has_secret {
					return params, .Invalid_Uri
				}
				params.secret = val
				params.has_secret = true
			} else if ascii_equal_ignore_case(key, "issuer") {
				if params.has_issuer {
					return params, .Invalid_Uri
				}
				params.issuer = val
				params.has_issuer = true
			} else if ascii_equal_ignore_case(key, "algorithm") {
				if params.has_algorithm {
					return params, .Invalid_Uri
				}
				params.algorithm = val
				params.has_algorithm = true
			} else if ascii_equal_ignore_case(key, "digits") {
				if params.has_digits {
					return params, .Invalid_Uri
				}
				params.digits = val
				params.has_digits = true
			} else if ascii_equal_ignore_case(key, "period") {
				if params.has_period {
					return params, .Invalid_Uri
				}
				params.period = val
				params.has_period = true
			} else if ascii_equal_ignore_case(key, "counter") {
				if params.has_counter {
					return params, .Invalid_Uri
				}
				params.counter = val
				params.has_counter = true
			}
		}
		if end == len(query) {
			break
		}
		start = end + 1
	}
	return params, .None
}

@(private, require_results)
decode_secret_alloc :: proc(raw: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	decoded_b32, derr := decode_percent_alloc(raw, true, allocator)
	if derr != .None {
		return nil, derr
	}
	defer if len(decoded_b32) > 0 {
		delete(decoded_b32, allocator)
	}

	symbols, _, serr := base32_scan(decoded_b32)
	if serr != .None {
		return nil, serr
	}
	need := base32_decoded_len_for_symbols(symbols)
	if need == 0 {
		return nil, .Invalid_Secret
	}
	buf, aerr := make([]u8, need, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	n, nerr := decode_base32_secret(decoded_b32, buf)
	if nerr != .None || n != need {
		delete(buf, allocator)
		if nerr != .None {
			return nil, nerr
		}
		return nil, .Invalid_Secret
	}
	return buf, .None
}

@(private)
Uri_Config :: struct {
	algorithm: Algorithm,
	digits:    u8,
	period:    u64,
	counter:   u64,
}

@(private, require_results)
parse_uri_config :: proc(params: Uri_Params, kind: Uri_Kind) -> (cfg: Uri_Config, err: Error) {
	cfg.algorithm = .SHA1
	if params.has_algorithm {
		alg, ok := algorithm_from_name(params.algorithm)
		if !ok {
			return {}, .Invalid_Uri
		}
		cfg.algorithm = alg
	}
	cfg.digits = 6
	if params.has_digits {
		dv, ok := parse_decimal_u64(params.digits)
		if !ok || dv < MIN_DIGITS || dv > MAX_DIGITS {
			return {}, .Invalid_Digits
		}
		cfg.digits = u8(dv)
	}
	cfg.period = 30
	if params.has_period {
		pv, ok := parse_decimal_u64(params.period)
		if !ok || pv == 0 {
			return {}, .Invalid_Period
		}
		cfg.period = pv
	}
	if kind == .HOTP {
		if !params.has_counter {
			return {}, .Invalid_Uri
		}
		cv, ok := parse_decimal_u64(params.counter)
		if !ok {
			return {}, .Invalid_Uri
		}
		cfg.counter = cv
	}
	return cfg, .None
}

// decode_label_issuer decodes the optional issuer prefix from a label.
@(private, require_results)
decode_label_issuer :: proc(label: string) -> (issuer, account: string, err: Error) {
	colon := index_byte(label, ':')
	if colon < 0 {
		return "", label, .None
	}
	if colon == 0 {
		return "", label[1:], .None
	}
	return label[:colon], label[colon + 1:], .None
}

@(private, require_results)
build_uri_owned :: proc(
	label: string,
	params: Uri_Params,
	kind: Uri_Kind,
	cfg: Uri_Config,
	allocator: runtime.Allocator,
) -> (Otp_Auth_Uri, Error) {
	label_issuer, label_account, lerr := decode_label_issuer(label)
	if lerr != .None {
		return {}, lerr
	}
	out: Otp_Auth_Uri
	commit := false
	defer if !commit {
		uri_destroy(&out, allocator)
	}
	if len(label_issuer) > 0 {
		li, decerr := decode_percent_alloc(label_issuer, false, allocator)
		if decerr != .None {
			return {}, decerr
		}
		out.issuer = li
	}
	if params.has_issuer {
		qi, decerr := decode_percent_alloc(params.issuer, true, allocator)
		if decerr != .None {
			return {}, decerr
		}
		if len(label_issuer) > 0 {
			if out.issuer != qi {
				if len(qi) > 0 {
					delete(qi, allocator)
				}
				return {}, .Invalid_Uri
			}
			if len(qi) > 0 {
				delete(qi, allocator)
			}
		} else {
			out.issuer = qi
		}
	}
	acc, acerr := decode_percent_alloc(label_account, false, allocator)
	if acerr != .None {
		return {}, acerr
	}
	out.account = acc
	sec, secerr := decode_secret_alloc(params.secret, allocator)
	if secerr != .None {
		return {}, secerr
	}
	out.kind = kind
	out.secret = sec
	out.algorithm = cfg.algorithm
	out.digits = cfg.digits
	out.period = cfg.period
	out.counter = cfg.counter
	commit = true
	return out, .None
}

// parse_uri parses an otpauth:// URI. The returned fields are allocated from
// allocator and must be released with uri_destroy.
@(require_results)
parse_uri :: proc(uri: string, allocator := context.allocator) -> (Otp_Auth_Uri, Error) {
	if len(uri) < len(OTPAUTH_SCHEME) || !ascii_equal_ignore_case(uri[:len(OTPAUTH_SCHEME)], OTPAUTH_SCHEME) {
		return {}, .Invalid_Uri
	}
	rest := uri[len(OTPAUTH_SCHEME):]
	if hash := index_byte(rest, '#'); hash >= 0 {
		rest = rest[:hash]
	}
	authority := rest
	query := ""
	if qmark := index_byte(rest, '?'); qmark >= 0 {
		authority = rest[:qmark]
		query = rest[qmark + 1:]
	}
	slash := index_byte(authority, '/')
	if slash < 0 {
		return {}, .Invalid_Uri
	}
	kind: Uri_Kind
	if ascii_equal_ignore_case(authority[:slash], "totp") {
		kind = .TOTP
	} else if ascii_equal_ignore_case(authority[:slash], "hotp") {
		kind = .HOTP
	} else {
		return {}, .Invalid_Uri
	}

	params, perr := parse_query_params(query)
	if perr != .None {
		return {}, perr
	}
	if !params.has_secret || len(params.secret) == 0 {
		if params.has_secret {
			return {}, .Invalid_Secret
		}
		return {}, .Invalid_Uri
	}
	cfg, cerr := parse_uri_config(params, kind)
	if cerr != .None {
		return {}, cerr
	}
	return build_uri_owned(authority[slash + 1:], params, kind, cfg, allocator)
}

// uri_destroy frees the owned fields of u and resets it to zero. Safe on nil.
uri_destroy :: proc(u: ^Otp_Auth_Uri, allocator := context.allocator) {
	if u == nil {
		return
	}
	if len(u.issuer) > 0 {
		delete(u.issuer, allocator)
	}
	if len(u.account) > 0 {
		delete(u.account, allocator)
	}
	if len(u.secret) > 0 {
		mem.zero_explicit(raw_data(u.secret), len(u.secret))
		delete(u.secret, allocator)
	}
	u^ = {}
}

// format_uri allocates the canonical otpauth URI for u. Release the returned
// string with delete(s, allocator).
@(require_results)
format_uri :: proc(u: Otp_Auth_Uri, allocator := context.allocator) -> (string, Error) {
	if len(u.secret) == 0 {
		return "", .Invalid_Secret
	}
	if u.digits < MIN_DIGITS || u.digits > MAX_DIGITS {
		return "", .Invalid_Digits
	}
	alg_name := algorithm_name(u.algorithm)
	if alg_name == "" {
		return "", .Invalid_Uri
	}
	type_name := "totp"
	period := u.period
	switch u.kind {
	case .TOTP:
		if period == 0 {
			return "", .Invalid_Period
		}
	case .HOTP:
		type_name = "hotp"
	}

	secret_b32_len, len_ok := base32_encoded_len(len(u.secret))
	if !len_ok {
		return "", .Buffer_Too_Small
	}
	issuer_enc_len := percent_encoded_len(u.issuer)
	account_enc_len := percent_encoded_len(u.account)
	label_len := issuer_enc_len + account_enc_len
	if len(u.issuer) > 0 {
		label_len += 1
	}
	total := len(OTPAUTH_SCHEME) + len(type_name) + 1 + label_len
	total += len("?secret=") + secret_b32_len
	if len(u.issuer) > 0 {
		total += len("&issuer=") + issuer_enc_len
	}
	total += len("&algorithm=") + len(alg_name)
	total += len("&digits=") + 1
	if u.kind == .TOTP {
		total += len("&period=") + decimal_len_u64(period)
	} else {
		total += len("&counter=") + decimal_len_u64(u.counter)
	}

	buf, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	pos := 0
	pos = append_string(buf, pos, OTPAUTH_SCHEME)
	pos = append_string(buf, pos, type_name)
	buf[pos] = '/'
	pos += 1
	if len(u.issuer) > 0 {
		pos += percent_encode_into(buf[pos:], u.issuer)
		buf[pos] = ':'
		pos += 1
	}
	pos += percent_encode_into(buf[pos:], u.account)
	pos = append_string(buf, pos, "?secret=")
	_, berr := encode_base32_secret(u.secret, buf[pos:pos + secret_b32_len])
	if berr != .None {
		delete(buf, allocator)
		return "", berr
	}
	pos += secret_b32_len
	if len(u.issuer) > 0 {
		pos = append_string(buf, pos, "&issuer=")
		pos += percent_encode_into(buf[pos:], u.issuer)
	}
	pos = append_string(buf, pos, "&algorithm=")
	pos = append_string(buf, pos, alg_name)
	pos = append_string(buf, pos, "&digits=")
	buf[pos] = u8('0') + u.digits
	pos += 1
	if u.kind == .TOTP {
		pos = append_string(buf, pos, "&period=")
		pos += write_decimal_u64(buf[pos:], period)
	} else {
		pos = append_string(buf, pos, "&counter=")
		pos += write_decimal_u64(buf[pos:], u.counter)
	}
	assert(pos == total, "otpauth URI length mismatch")
	return string(buf), .None
}
