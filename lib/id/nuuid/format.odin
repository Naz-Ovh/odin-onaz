// Fast RFC 9562 UUID formatting and parsing with hex-pair and nibble tables.
package nuuid

// BRACED_LEN is the canonical string length wrapped in braces.
BRACED_LEN :: 38

@(rodata)
HEX_PAIRS_LOWER := [256][2]u8{
	{ '0', '0' }, { '0', '1' }, { '0', '2' }, { '0', '3' }, { '0', '4' }, { '0', '5' }, { '0', '6' }, { '0', '7' },
	{ '0', '8' }, { '0', '9' }, { '0', 'a' }, { '0', 'b' }, { '0', 'c' }, { '0', 'd' }, { '0', 'e' }, { '0', 'f' },
	{ '1', '0' }, { '1', '1' }, { '1', '2' }, { '1', '3' }, { '1', '4' }, { '1', '5' }, { '1', '6' }, { '1', '7' },
	{ '1', '8' }, { '1', '9' }, { '1', 'a' }, { '1', 'b' }, { '1', 'c' }, { '1', 'd' }, { '1', 'e' }, { '1', 'f' },
	{ '2', '0' }, { '2', '1' }, { '2', '2' }, { '2', '3' }, { '2', '4' }, { '2', '5' }, { '2', '6' }, { '2', '7' },
	{ '2', '8' }, { '2', '9' }, { '2', 'a' }, { '2', 'b' }, { '2', 'c' }, { '2', 'd' }, { '2', 'e' }, { '2', 'f' },
	{ '3', '0' }, { '3', '1' }, { '3', '2' }, { '3', '3' }, { '3', '4' }, { '3', '5' }, { '3', '6' }, { '3', '7' },
	{ '3', '8' }, { '3', '9' }, { '3', 'a' }, { '3', 'b' }, { '3', 'c' }, { '3', 'd' }, { '3', 'e' }, { '3', 'f' },
	{ '4', '0' }, { '4', '1' }, { '4', '2' }, { '4', '3' }, { '4', '4' }, { '4', '5' }, { '4', '6' }, { '4', '7' },
	{ '4', '8' }, { '4', '9' }, { '4', 'a' }, { '4', 'b' }, { '4', 'c' }, { '4', 'd' }, { '4', 'e' }, { '4', 'f' },
	{ '5', '0' }, { '5', '1' }, { '5', '2' }, { '5', '3' }, { '5', '4' }, { '5', '5' }, { '5', '6' }, { '5', '7' },
	{ '5', '8' }, { '5', '9' }, { '5', 'a' }, { '5', 'b' }, { '5', 'c' }, { '5', 'd' }, { '5', 'e' }, { '5', 'f' },
	{ '6', '0' }, { '6', '1' }, { '6', '2' }, { '6', '3' }, { '6', '4' }, { '6', '5' }, { '6', '6' }, { '6', '7' },
	{ '6', '8' }, { '6', '9' }, { '6', 'a' }, { '6', 'b' }, { '6', 'c' }, { '6', 'd' }, { '6', 'e' }, { '6', 'f' },
	{ '7', '0' }, { '7', '1' }, { '7', '2' }, { '7', '3' }, { '7', '4' }, { '7', '5' }, { '7', '6' }, { '7', '7' },
	{ '7', '8' }, { '7', '9' }, { '7', 'a' }, { '7', 'b' }, { '7', 'c' }, { '7', 'd' }, { '7', 'e' }, { '7', 'f' },
	{ '8', '0' }, { '8', '1' }, { '8', '2' }, { '8', '3' }, { '8', '4' }, { '8', '5' }, { '8', '6' }, { '8', '7' },
	{ '8', '8' }, { '8', '9' }, { '8', 'a' }, { '8', 'b' }, { '8', 'c' }, { '8', 'd' }, { '8', 'e' }, { '8', 'f' },
	{ '9', '0' }, { '9', '1' }, { '9', '2' }, { '9', '3' }, { '9', '4' }, { '9', '5' }, { '9', '6' }, { '9', '7' },
	{ '9', '8' }, { '9', '9' }, { '9', 'a' }, { '9', 'b' }, { '9', 'c' }, { '9', 'd' }, { '9', 'e' }, { '9', 'f' },
	{ 'a', '0' }, { 'a', '1' }, { 'a', '2' }, { 'a', '3' }, { 'a', '4' }, { 'a', '5' }, { 'a', '6' }, { 'a', '7' },
	{ 'a', '8' }, { 'a', '9' }, { 'a', 'a' }, { 'a', 'b' }, { 'a', 'c' }, { 'a', 'd' }, { 'a', 'e' }, { 'a', 'f' },
	{ 'b', '0' }, { 'b', '1' }, { 'b', '2' }, { 'b', '3' }, { 'b', '4' }, { 'b', '5' }, { 'b', '6' }, { 'b', '7' },
	{ 'b', '8' }, { 'b', '9' }, { 'b', 'a' }, { 'b', 'b' }, { 'b', 'c' }, { 'b', 'd' }, { 'b', 'e' }, { 'b', 'f' },
	{ 'c', '0' }, { 'c', '1' }, { 'c', '2' }, { 'c', '3' }, { 'c', '4' }, { 'c', '5' }, { 'c', '6' }, { 'c', '7' },
	{ 'c', '8' }, { 'c', '9' }, { 'c', 'a' }, { 'c', 'b' }, { 'c', 'c' }, { 'c', 'd' }, { 'c', 'e' }, { 'c', 'f' },
	{ 'd', '0' }, { 'd', '1' }, { 'd', '2' }, { 'd', '3' }, { 'd', '4' }, { 'd', '5' }, { 'd', '6' }, { 'd', '7' },
	{ 'd', '8' }, { 'd', '9' }, { 'd', 'a' }, { 'd', 'b' }, { 'd', 'c' }, { 'd', 'd' }, { 'd', 'e' }, { 'd', 'f' },
	{ 'e', '0' }, { 'e', '1' }, { 'e', '2' }, { 'e', '3' }, { 'e', '4' }, { 'e', '5' }, { 'e', '6' }, { 'e', '7' },
	{ 'e', '8' }, { 'e', '9' }, { 'e', 'a' }, { 'e', 'b' }, { 'e', 'c' }, { 'e', 'd' }, { 'e', 'e' }, { 'e', 'f' },
	{ 'f', '0' }, { 'f', '1' }, { 'f', '2' }, { 'f', '3' }, { 'f', '4' }, { 'f', '5' }, { 'f', '6' }, { 'f', '7' },
	{ 'f', '8' }, { 'f', '9' }, { 'f', 'a' }, { 'f', 'b' }, { 'f', 'c' }, { 'f', 'd' }, { 'f', 'e' }, { 'f', 'f' },
}

@(rodata)
HEX_PAIRS_UPPER := [256][2]u8{
	{ '0', '0' }, { '0', '1' }, { '0', '2' }, { '0', '3' }, { '0', '4' }, { '0', '5' }, { '0', '6' }, { '0', '7' },
	{ '0', '8' }, { '0', '9' }, { '0', 'A' }, { '0', 'B' }, { '0', 'C' }, { '0', 'D' }, { '0', 'E' }, { '0', 'F' },
	{ '1', '0' }, { '1', '1' }, { '1', '2' }, { '1', '3' }, { '1', '4' }, { '1', '5' }, { '1', '6' }, { '1', '7' },
	{ '1', '8' }, { '1', '9' }, { '1', 'A' }, { '1', 'B' }, { '1', 'C' }, { '1', 'D' }, { '1', 'E' }, { '1', 'F' },
	{ '2', '0' }, { '2', '1' }, { '2', '2' }, { '2', '3' }, { '2', '4' }, { '2', '5' }, { '2', '6' }, { '2', '7' },
	{ '2', '8' }, { '2', '9' }, { '2', 'A' }, { '2', 'B' }, { '2', 'C' }, { '2', 'D' }, { '2', 'E' }, { '2', 'F' },
	{ '3', '0' }, { '3', '1' }, { '3', '2' }, { '3', '3' }, { '3', '4' }, { '3', '5' }, { '3', '6' }, { '3', '7' },
	{ '3', '8' }, { '3', '9' }, { '3', 'A' }, { '3', 'B' }, { '3', 'C' }, { '3', 'D' }, { '3', 'E' }, { '3', 'F' },
	{ '4', '0' }, { '4', '1' }, { '4', '2' }, { '4', '3' }, { '4', '4' }, { '4', '5' }, { '4', '6' }, { '4', '7' },
	{ '4', '8' }, { '4', '9' }, { '4', 'A' }, { '4', 'B' }, { '4', 'C' }, { '4', 'D' }, { '4', 'E' }, { '4', 'F' },
	{ '5', '0' }, { '5', '1' }, { '5', '2' }, { '5', '3' }, { '5', '4' }, { '5', '5' }, { '5', '6' }, { '5', '7' },
	{ '5', '8' }, { '5', '9' }, { '5', 'A' }, { '5', 'B' }, { '5', 'C' }, { '5', 'D' }, { '5', 'E' }, { '5', 'F' },
	{ '6', '0' }, { '6', '1' }, { '6', '2' }, { '6', '3' }, { '6', '4' }, { '6', '5' }, { '6', '6' }, { '6', '7' },
	{ '6', '8' }, { '6', '9' }, { '6', 'A' }, { '6', 'B' }, { '6', 'C' }, { '6', 'D' }, { '6', 'E' }, { '6', 'F' },
	{ '7', '0' }, { '7', '1' }, { '7', '2' }, { '7', '3' }, { '7', '4' }, { '7', '5' }, { '7', '6' }, { '7', '7' },
	{ '7', '8' }, { '7', '9' }, { '7', 'A' }, { '7', 'B' }, { '7', 'C' }, { '7', 'D' }, { '7', 'E' }, { '7', 'F' },
	{ '8', '0' }, { '8', '1' }, { '8', '2' }, { '8', '3' }, { '8', '4' }, { '8', '5' }, { '8', '6' }, { '8', '7' },
	{ '8', '8' }, { '8', '9' }, { '8', 'A' }, { '8', 'B' }, { '8', 'C' }, { '8', 'D' }, { '8', 'E' }, { '8', 'F' },
	{ '9', '0' }, { '9', '1' }, { '9', '2' }, { '9', '3' }, { '9', '4' }, { '9', '5' }, { '9', '6' }, { '9', '7' },
	{ '9', '8' }, { '9', '9' }, { '9', 'A' }, { '9', 'B' }, { '9', 'C' }, { '9', 'D' }, { '9', 'E' }, { '9', 'F' },
	{ 'A', '0' }, { 'A', '1' }, { 'A', '2' }, { 'A', '3' }, { 'A', '4' }, { 'A', '5' }, { 'A', '6' }, { 'A', '7' },
	{ 'A', '8' }, { 'A', '9' }, { 'A', 'A' }, { 'A', 'B' }, { 'A', 'C' }, { 'A', 'D' }, { 'A', 'E' }, { 'A', 'F' },
	{ 'B', '0' }, { 'B', '1' }, { 'B', '2' }, { 'B', '3' }, { 'B', '4' }, { 'B', '5' }, { 'B', '6' }, { 'B', '7' },
	{ 'B', '8' }, { 'B', '9' }, { 'B', 'A' }, { 'B', 'B' }, { 'B', 'C' }, { 'B', 'D' }, { 'B', 'E' }, { 'B', 'F' },
	{ 'C', '0' }, { 'C', '1' }, { 'C', '2' }, { 'C', '3' }, { 'C', '4' }, { 'C', '5' }, { 'C', '6' }, { 'C', '7' },
	{ 'C', '8' }, { 'C', '9' }, { 'C', 'A' }, { 'C', 'B' }, { 'C', 'C' }, { 'C', 'D' }, { 'C', 'E' }, { 'C', 'F' },
	{ 'D', '0' }, { 'D', '1' }, { 'D', '2' }, { 'D', '3' }, { 'D', '4' }, { 'D', '5' }, { 'D', '6' }, { 'D', '7' },
	{ 'D', '8' }, { 'D', '9' }, { 'D', 'A' }, { 'D', 'B' }, { 'D', 'C' }, { 'D', 'D' }, { 'D', 'E' }, { 'D', 'F' },
	{ 'E', '0' }, { 'E', '1' }, { 'E', '2' }, { 'E', '3' }, { 'E', '4' }, { 'E', '5' }, { 'E', '6' }, { 'E', '7' },
	{ 'E', '8' }, { 'E', '9' }, { 'E', 'A' }, { 'E', 'B' }, { 'E', 'C' }, { 'E', 'D' }, { 'E', 'E' }, { 'E', 'F' },
	{ 'F', '0' }, { 'F', '1' }, { 'F', '2' }, { 'F', '3' }, { 'F', '4' }, { 'F', '5' }, { 'F', '6' }, { 'F', '7' },
	{ 'F', '8' }, { 'F', '9' }, { 'F', 'A' }, { 'F', 'B' }, { 'F', 'C' }, { 'F', 'D' }, { 'F', 'E' }, { 'F', 'F' },
}

@(rodata)
HEX_NIBBLE := [256]u8{
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 255, 255, 255, 255, 255, 255,
	255, 10, 11, 12, 13, 14, 15, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 10, 11, 12, 13, 14, 15, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
}

// URN_PREFIX is the fixed lowercase URN prefix.
URN_PREFIX :: "urn:uuid:"

@(private, require_results)
format_canonical_table :: proc(u: Uuid, dst: []u8, pairs: ^[256][2]u8) -> (string, Error) {
	if len(dst) < CANONICAL_LEN {
		return "", .Buffer_Too_Small
	}
	pos := 0
	for i in 0 ..< len(Uuid) {
		if i == 4 || i == 6 || i == 8 || i == 10 {
			dst[pos] = '-'
			pos += 1
		}
		p := pairs[u[i]]
		dst[pos] = p[0]
		dst[pos + 1] = p[1]
		pos += 2
	}
	return string(dst[:CANONICAL_LEN]), .None
}

// format_into writes lowercase canonical text into dst.
@(require_results)
format_into :: proc(u: Uuid, dst: []u8) -> (string, Error) {
	return format_canonical_table(u, dst, &HEX_PAIRS_LOWER)
}

// format_upper_into writes uppercase canonical text into dst.
@(require_results)
format_upper_into :: proc(u: Uuid, dst: []u8) -> (string, Error) {
	return format_canonical_table(u, dst, &HEX_PAIRS_UPPER)
}

// format_compact_into writes 32 lowercase hex characters with no hyphens.
@(require_results)
format_compact_into :: proc(u: Uuid, dst: []u8) -> (string, Error) {
	if len(dst) < COMPACT_LEN {
		return "", .Buffer_Too_Small
	}
	pos := 0
	for i in 0 ..< len(Uuid) {
		p := HEX_PAIRS_LOWER[u[i]]
		dst[pos] = p[0]
		dst[pos + 1] = p[1]
		pos += 2
	}
	return string(dst[:COMPACT_LEN]), .None
}

// format_urn_into writes a lowercase "urn:uuid:" canonical string into dst.
@(require_results)
format_urn_into :: proc(u: Uuid, dst: []u8) -> (string, Error) {
	if len(dst) < URN_LEN {
		return "", .Buffer_Too_Small
	}
	copy(dst[:len(URN_PREFIX)], URN_PREFIX)
	_, err := format_canonical_table(u, dst[len(URN_PREFIX):], &HEX_PAIRS_LOWER)
	if err != .None {
		return "", err
	}
	return string(dst[:URN_LEN]), .None
}

// format_braced_into writes canonical text wrapped in braces into dst.
@(require_results)
format_braced_into :: proc(u: Uuid, dst: []u8) -> (string, Error) {
	if len(dst) < BRACED_LEN {
		return "", .Buffer_Too_Small
	}
	dst[0] = '{'
	_, err := format_canonical_table(u, dst[1:], &HEX_PAIRS_LOWER)
	if err != .None {
		return "", err
	}
	dst[BRACED_LEN - 1] = '}'
	return string(dst[:BRACED_LEN]), .None
}

// to_string allocates a lowercase canonical string using allocator.
@(require_results)
to_string :: proc(u: Uuid, allocator := context.allocator) -> (string, Error) {
	buf, aerr := make([]u8, CANONICAL_LEN, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	str, ferr := format_canonical_table(u, buf, &HEX_PAIRS_LOWER)
	if ferr != .None {
		delete(buf, allocator)
		return "", ferr
	}
	return str, .None
}

@(private, require_results)
ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

@(private, require_results)
has_prefix_ignore_case :: proc(s, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if ascii_lower(s[i]) != ascii_lower(prefix[i]) {
			return false
		}
	}
	return true
}

@(private, require_results)
parse_canonical_body :: proc(s: string) -> (Uuid, Error) {
	out: Uuid
	src := 0
	for i in 0 ..< len(Uuid) {
		if i == 4 || i == 6 || i == 8 || i == 10 {
			if s[src] != '-' {
				return Uuid{}, .Invalid_Syntax
			}
			src += 1
		}
		hi := HEX_NIBBLE[s[src]]
		lo := HEX_NIBBLE[s[src + 1]]
		if hi == 0xff || lo == 0xff {
			if s[src] == '-' || s[src + 1] == '-' {
				return Uuid{}, .Invalid_Syntax
			}
			return Uuid{}, .Invalid_Hex
		}
		out[i] = (hi << 4) | lo
		src += 2
	}
	return out, .None
}

// parse_canonical parses exactly 36 canonical characters, accepting hex case.
@(require_results)
parse_canonical :: proc(s: string) -> (Uuid, Error) {
	if len(s) != CANONICAL_LEN {
		return Uuid{}, .Invalid_Length
	}
	return parse_canonical_body(s)
}

@(private, require_results)
parse_compact_body :: proc(s: string) -> (Uuid, Error) {
	out: Uuid
	for i in 0 ..< len(Uuid) {
		hi := HEX_NIBBLE[s[i * 2]]
		lo := HEX_NIBBLE[s[i * 2 + 1]]
		if hi == 0xff || lo == 0xff {
			if s[i * 2] == '-' || s[i * 2 + 1] == '-' {
				return Uuid{}, .Invalid_Syntax
			}
			return Uuid{}, .Invalid_Hex
		}
		out[i] = (hi << 4) | lo
	}
	return out, .None
}

// parse accepts canonical, compact, braced and urn:uuid string forms.
@(require_results)
parse :: proc(s: string) -> (Uuid, Error) {
	switch len(s) {
	case CANONICAL_LEN:
		return parse_canonical_body(s)
	case COMPACT_LEN:
		return parse_compact_body(s)
	case BRACED_LEN:
		if s[0] != '{' || s[BRACED_LEN - 1] != '}' {
			return Uuid{}, .Invalid_Syntax
		}
		return parse_canonical_body(s[1:BRACED_LEN - 1])
	case URN_LEN:
		if !has_prefix_ignore_case(s, URN_PREFIX) {
			return Uuid{}, .Invalid_Syntax
		}
		return parse_canonical_body(s[len(URN_PREFIX):])
	case:
		return Uuid{}, .Invalid_Length
	}
}
