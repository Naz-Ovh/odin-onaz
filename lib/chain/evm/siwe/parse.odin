package siwe

import "core:strings"
import types "onaz:chain/evm/types"

// Strict EIP-4361 ABNF parser. The returned Message owns all its
// strings and resource slices; release them with message_destroy.

@(private)
HEADER_SUFFIX :: " wants you to sign in with your Ethereum account:"

@(private)
Cursor :: struct {
	s:   string,
	pos: int,
}

@(private, require_results)
read_line :: proc(c: ^Cursor) -> (line: string, had_lf: bool, ok: bool) {
	if c.pos >= len(c.s) {
		return "", false, false
	}
	start := c.pos
	i := start
	for i < len(c.s) && c.s[i] != '\n' {
		i += 1
	}
	if i < len(c.s) {
		line = c.s[start:i]
		c.pos = i + 1
		return line, true, true
	}
	line = c.s[start:]
	c.pos = len(c.s)
	return line, false, true
}

// parse strictly parses an EIP-4361 message per its ABNF. It validates
// EIP-55 addresses, URIs, version 1, chain id, nonces, RFC 3339 times,
// the optional fields and resources. The returned Message owns its
// strings; release it with message_destroy.
@(require_results)
parse :: proc(text: string, allocator := context.allocator) -> (Message, Error) {
	m: Message
	success := false
	defer if !success {
		message_destroy(&m, allocator)
	}
	if len(text) == 0 {
		return {}, .Empty_Message
	}
	cur := Cursor{s = text}
	if err := parse_header(&cur, &m, allocator); err != .None {
		return {}, err
	}
	if err := parse_address_line(&cur, &m); err != .None {
		return {}, err
	}
	if err := parse_statement(&cur, &m, allocator); err != .None {
		return {}, err
	}
	if err := parse_required(&cur, &m, allocator); err != .None {
		return {}, err
	}
	if cur.pos < len(text) {
		if err := parse_optional(&cur, &m, allocator); err != .None {
			return {}, err
		}
	}
	success = true
	return m, .None
}

@(private, require_results)
parse_header :: proc(cur: ^Cursor, m: ^Message, allocator := context.allocator) -> Error {
	line, had_lf, ok := read_line(cur)
	if !ok || !had_lf || !strings.has_suffix(line, HEADER_SUFFIX) {
		return .Invalid_Header
	}
	prefix := line[:len(line) - len(HEADER_SUFFIX)]
	if len(prefix) == 0 {
		return .Invalid_Domain
	}
	scheme_part := ""
	domain_part := prefix
	if idx := strings.index(prefix, "://"); idx >= 0 {
		scheme_part = prefix[:idx]
		domain_part = prefix[idx + 3:]
		if !valid_scheme(scheme_part) {
			return .Invalid_Scheme
		}
	}
	if !valid_authority(domain_part) {
		return .Invalid_Domain
	}
	if len(scheme_part) > 0 {
		s, serr := clone_string(scheme_part, allocator)
		if serr != .None {
			return serr
		}
		m.scheme = s
	}
	d, derr := clone_string(domain_part, allocator)
	if derr != .None {
		return derr
	}
	m.domain = d
	return .None
}

@(private, require_results)
parse_address_line :: proc(cur: ^Cursor, m: ^Message) -> Error {
	line, had_lf, ok := read_line(cur)
	if !ok || !had_lf {
		return .Invalid_Address
	}
	if len(line) != 42 || line[0] != '0' || line[1] != 'x' {
		return .Invalid_Address
	}
	addr, aerr := types.address_from_hex_eip55(line)
	if aerr != .None {
		return .Invalid_Address
	}
	m.address = addr
	return .None
}

@(private, require_results)
parse_statement :: proc(cur: ^Cursor, m: ^Message, allocator := context.allocator) -> Error {
	if cur.pos >= len(cur.s) || cur.s[cur.pos] != '\n' {
		return .Invalid_Header
	}
	cur.pos += 1
	line, had_lf, ok := read_line(cur)
	if !ok {
		return .Invalid_Header
	}
	if len(line) == 0 {
		if cur.pos < len(cur.s) && cur.s[cur.pos] == '\n' {
			cur.pos += 1
			m.statement = string("")
		}
		return .None
	}
	if !had_lf || !valid_statement(line) {
		return .Invalid_Statement
	}
	if cur.pos >= len(cur.s) || cur.s[cur.pos] != '\n' {
		return .Invalid_Header
	}
	cur.pos += 1
	s, serr := clone_string(line, allocator)
	if serr != .None {
		return serr
	}
	m.statement = s
	return .None
}

@(private, require_results)
parse_chain_id :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 || (len(s) > 1 && s[0] == '0') {
		return 0, false
	}
	v: u64 = 0
	for i in 0 ..< len(s) {
		c := s[i]
		if !is_digit_ascii(c) {
			return 0, false
		}
		d := u64(c - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

@(private, require_results)
parse_required :: proc(cur: ^Cursor, m: ^Message, allocator := context.allocator) -> Error {
	line, had_lf, ok := read_line(cur)
	if !ok || !had_lf || !strings.has_prefix(line, "URI: ") {
		return .Invalid_Uri
	}
	uri := line[5:]
	if !valid_uri(uri) {
		return .Invalid_Uri
	}
	uri_copy, uerr := clone_string(uri, allocator)
	if uerr != .None {
		return uerr
	}
	m.uri = uri_copy

	line, had_lf, ok = read_line(cur)
	if !ok || !had_lf || !strings.has_prefix(line, "Version: ") || line[9:] != "1" {
		return .Invalid_Version
	}
	m.version = "1"

	line, had_lf, ok = read_line(cur)
	if !ok || !had_lf || !strings.has_prefix(line, "Chain ID: ") {
		return .Invalid_Chain_Id
	}
	chain_id, cid_ok := parse_chain_id(line[10:])
	if !cid_ok {
		return .Invalid_Chain_Id
	}
	m.chain_id = chain_id

	line, had_lf, ok = read_line(cur)
	if !ok || !had_lf || !strings.has_prefix(line, "Nonce: ") {
		return .Invalid_Nonce
	}
	nonce := line[7:]
	if !valid_nonce(nonce) {
		return .Invalid_Nonce
	}
	nonce_copy, nerr := clone_string(nonce, allocator)
	if nerr != .None {
		return nerr
	}
	m.nonce = nonce_copy

	line, had_lf, ok = read_line(cur)
	if !ok || !strings.has_prefix(line, "Issued At: ") {
		return .Invalid_Time_Format
	}
	issued := line[11:]
	if _, time_ok := parse_date_time(issued); !time_ok {
		return .Invalid_Time_Format
	}
	if had_lf && cur.pos >= len(cur.s) {
		return .Trailing_Data
	}
	issued_copy, ierr := clone_string(issued, allocator)
	if ierr != .None {
		return ierr
	}
	m.issued_at = issued_copy
	return .None
}

@(private, require_results)
parse_resources :: proc(cur: ^Cursor, title_had_lf: bool, allocator := context.allocator) -> (Maybe([]string), Error) {
	if !title_had_lf {
		empty: []string
		return empty, .None
	}
	items := make([dynamic]string, 0, 0, allocator)
	on_error := true
	defer if on_error {
		destroy_string_list(items[:], allocator)
	}
	for cur.pos < len(cur.s) {
		line, had_lf, ok := read_line(cur)
		if !ok || !strings.has_prefix(line, "- ") || !valid_uri(line[2:]) {
			return nil, .Invalid_Resource
		}
		if had_lf && cur.pos >= len(cur.s) {
			return nil, .Trailing_Data
		}
		copy, serr := clone_string(line[2:], allocator)
		if serr != .None {
			return nil, serr
		}
		if _, aerr := append(&items, copy); aerr != nil {
			free_string(copy, allocator)
			return nil, .Alloc_Failed
		}
	}
	if len(items) == 0 {
		return nil, .Trailing_Data
	}
	on_error = false
	return items[:], .None
}

@(private, require_results)
parse_optional :: proc(cur: ^Cursor, m: ^Message, allocator := context.allocator) -> Error {
	stage := -1
	for cur.pos < len(cur.s) {
		line, had_lf, ok := read_line(cur)
		if !ok {
			return .Invalid_Header
		}
		if had_lf && cur.pos >= len(cur.s) {
			return .Trailing_Data
		}
		switch {
		case strings.has_prefix(line, "Expiration Time: "):
			if stage >= 0 {
				return .Invalid_Field
			}
			val := line[17:]
			if _, time_ok := parse_date_time(val); !time_ok {
				return .Invalid_Time_Format
			}
			v, cerr := clone_string(val, allocator)
			if cerr != .None {
				return cerr
			}
			m.expiration_time = v
			stage = 0
		case strings.has_prefix(line, "Not Before: "):
			if stage >= 1 {
				return .Invalid_Field
			}
			val := line[12:]
			if _, time_ok := parse_date_time(val); !time_ok {
				return .Invalid_Time_Format
			}
			v, cerr := clone_string(val, allocator)
			if cerr != .None {
				return cerr
			}
			m.not_before = v
			stage = 1
		case strings.has_prefix(line, "Request ID: "):
			if stage >= 2 {
				return .Invalid_Field
			}
			val := line[12:]
			if !valid_request_id(val) {
				return .Invalid_Request_Id
			}
			v, cerr := clone_string(val, allocator)
			if cerr != .None {
				return cerr
			}
			m.request_id = v
			stage = 2
		case line == "Resources:":
			if stage >= 3 {
				return .Invalid_Field
			}
			items, rerr := parse_resources(cur, had_lf, allocator)
			if rerr != .None {
				return rerr
			}
			m.resources = items
			return .None
		case:
			return .Invalid_Field
		}
	}
	return .None
}
