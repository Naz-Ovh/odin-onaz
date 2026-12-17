package multipart

// Public types, limits and validation shared by the sans-I/O RFC 7578
// multipart/form-data parser, DOM convenience API and writer.

import "base:runtime"

// MAX_BOUNDARY_LEN is the RFC 2046 boundary length ceiling.
MAX_BOUNDARY_LEN :: 70

// DEFAULT_BOUNDARY is used when writer_init is called without a boundary.
DEFAULT_BOUNDARY :: "onaz-multipart-boundary"

// DEFAULT_MAX_PARTS caps parsed parts when Limits.max_parts is zero.
DEFAULT_MAX_PARTS :: 1024

// DEFAULT_MAX_HEADER_BYTES caps a part header block when the limit is zero.
DEFAULT_MAX_HEADER_BYTES :: 16 * 1024

// DEFAULT_MAX_HEADERS_PER_PART caps header lines per part when the limit is zero.
DEFAULT_MAX_HEADERS_PER_PART :: 64

// DEFAULT_MAX_PART_BYTES caps one part payload when the limit is zero.
DEFAULT_MAX_PART_BYTES :: i64(64 * 1024 * 1024)

// STAGE_EXTRA is added to the boundary length for the overlap staging buffer.
STAGE_EXTRA :: 6

// Error is the result code of every fallible multipart operation. None is success.
Error :: enum {
	None,
	Invalid_Boundary,
	Invalid_Header,
	Malformed,
	Limit_Exceeded,
	Buffer_Too_Small,
	Out_Of_Memory,
	Eof,
}

// Limits bounds parser input. A zero field uses its matching DEFAULT_* value.
// A negative max_part_bytes disables the per-part byte ceiling.
Limits :: struct {
	max_parts:             int,
	max_header_bytes:      int,
	max_headers_per_part:  int,
	max_part_bytes:        i64,
}

// Header is one part header line. Strings borrow the parser header scratch
// buffer (or the caller body slice for parse_all).
Header :: struct {
	name:  string,
	value: string,
}

// Part_Meta describes one parsed multipart part.
Part_Meta :: struct {
	name:         string,
	filename:     string,
	content_type: string,
	headers:      []Header,
}

// Event_Kind is the kind of one parser_step result.
Event_Kind :: enum {
	Need_More,
	Part_Start,
	Part_Data,
	Part_End,
	Done,
}

// Event is one parser_step output. Part_Data data is a zero-copy view into
// the caller input slice, valid until the caller reuses or mutates it.
Event :: struct {
	kind: Event_Kind,
	meta: Part_Meta,
	data: []u8,
}

// resolve_limits fills zero fields with the package defaults.
@(private, require_results)
resolve_limits :: proc(limits: Limits) -> Limits {
	out := limits
	if out.max_parts <= 0 {
		out.max_parts = DEFAULT_MAX_PARTS
	}
	if out.max_header_bytes <= 0 {
		out.max_header_bytes = DEFAULT_MAX_HEADER_BYTES
	}
	if out.max_headers_per_part <= 0 {
		out.max_headers_per_part = DEFAULT_MAX_HEADERS_PER_PART
	}
	if out.max_part_bytes == 0 {
		out.max_part_bytes = DEFAULT_MAX_PART_BYTES
	}
	return out
}

// validate_boundary checks non-empty RFC 2046 boundary characters and length.
@(private, require_results)
validate_boundary :: proc "contextless" (boundary: string) -> Error {
	if len(boundary) == 0 || len(boundary) > MAX_BOUNDARY_LEN {
		return .Invalid_Boundary
	}
	if boundary[len(boundary) - 1] == ' ' {
		return .Invalid_Boundary
	}
	for i in 0 ..< len(boundary) {
		c := boundary[i]
		if c < 0x20 || c == 0x7f {
			return .Invalid_Boundary
		}
		switch c {
		case ' ', '\'', '(', ')', '+', '_', ',', '-', '.', '/', ':', '=', '?':
			// RFC 2046 bcharsnospace plus interior SP.
		case:
			if !(c >= '0' && c <= '9') && !(c >= 'A' && c <= 'Z') && !(c >= 'a' && c <= 'z') {
				return .Invalid_Boundary
			}
		}
	}
	return .None
}

// ascii_equal_ci compares two bytes against an ASCII lowercase literal.
@(private, require_results)
ascii_equal_ci :: proc "contextless" (a: []u8, lower: string) -> bool {
	if len(a) != len(lower) {
		return false
	}
	for i in 0 ..< len(a) {
		c := a[i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		if c != lower[i] {
			return false
		}
	}
	return true
}

// ascii_equal_ci_str compares two strings ASCII case-insensitively.
@(private, require_results)
ascii_equal_ci_str :: proc "contextless" (a, b: string) -> bool {
	return ascii_equal_ci(transmute([]u8)a, b)
}

// default_allocator returns allocator or context.allocator when unset.
@(private, require_results)
default_allocator :: proc(allocator: runtime.Allocator) -> runtime.Allocator {
	if allocator.procedure == nil {
		return context.allocator
	}
	return allocator
}

// parse_content_type_boundary extracts the boundary parameter from a
// Content-Type value, handling quoted and unquoted forms case-insensitively.
@(require_results)
parse_content_type_boundary :: proc(content_type: string) -> (boundary: string, ok: bool) {
	ct := content_type
	n := len(ct)
	pos := 0
	for pos < n && (ct[pos] == ' ' || ct[pos] == '\t') {
		pos += 1
	}
	media_start := pos
	for pos < n && ct[pos] != ';' {
		pos += 1
	}
	media_end := pos
	for media_end > media_start && (ct[media_end - 1] == ' ' || ct[media_end - 1] == '\t') {
		media_end -= 1
	}
	if media_end - media_start < 10 {
		return "", false
	}
	if !ascii_equal_ci_str(ct[media_start:media_start + 10], "multipart/") {
		return "", false
	}
	for pos < n {
		for pos < n && (ct[pos] == ';' || ct[pos] == ' ' || ct[pos] == '\t') {
			pos += 1
		}
		if pos >= n {
			break
		}
		name_start := pos
		for pos < n && ct[pos] != '=' && ct[pos] != ';' && ct[pos] != ' ' && ct[pos] != '\t' {
			pos += 1
		}
		name_end := pos
		for pos < n && (ct[pos] == ' ' || ct[pos] == '\t') {
			pos += 1
		}
		if pos >= n || ct[pos] != '=' {
			for pos < n && ct[pos] != ';' {
				pos += 1
			}
			continue
		}
		pos += 1
		for pos < n && (ct[pos] == ' ' || ct[pos] == '\t') {
			pos += 1
		}
		if pos >= n {
			break
		}
		value: string
		if ct[pos] == '"' {
			pos += 1
			vstart := pos
			for pos < n && ct[pos] != '"' {
				if ct[pos] == '\\' && pos + 1 < n {
					pos += 2
				} else {
					pos += 1
				}
			}
			if pos >= n {
				return "", false
			}
			value = ct[vstart:pos]
			pos += 1
		} else {
			vstart := pos
			for pos < n && ct[pos] != ';' {
				pos += 1
			}
			vend := pos
			for vend > vstart && (ct[vend - 1] == ' ' || ct[vend - 1] == '\t') {
				vend -= 1
			}
			value = ct[vstart:vend]
		}
		if name_end > name_start && ascii_equal_ci_str(ct[name_start:name_end], "boundary") {
			if len(value) == 0 {
				return "", false
			}
			return value, true
		}
	}
	return "", false
}

@(private)
Value_Ref_Kind :: enum u8 {
	None,
	Slice,
	Decoded,
}

@(private)
Value_Ref :: struct {
	kind: Value_Ref_Kind,
	text: string,
	off:  int,
	len:  int,
}

@(private, require_results)
resolve_ref :: proc "contextless" (ref: Value_Ref, decode_buf: []u8) -> string {
	switch ref.kind {
	case .None:
		return ""
	case .Slice:
		return ref.text
	case .Decoded:
		return string(decode_buf[ref.off:ref.off + ref.len])
	}
	return ""
}

@(private, require_results)
decode_hex :: #force_inline proc "contextless" (c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10, true
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10, true
	}
	return 0, false
}

// parse_quoted_param parses a quoted-string starting at raw[start] == '"'.
@(private, require_results)
parse_quoted_param :: proc(raw: []u8, start: int, decode_buf: ^[dynamic]u8) -> (Value_Ref, int, Error) {
	n := len(raw)
	i := start + 1
	has_escape := false
	closing := -1
	for i < n {
		c := raw[i]
		if c == '\\' {
			has_escape = true
			if i + 1 >= n {
				return {}, i, .Invalid_Header
			}
			i += 2
			continue
		}
		if c == '"' {
			closing = i
			break
		}
		if c == '\r' || c == '\n' {
			return {}, i, .Invalid_Header
		}
		i += 1
	}
	if closing < 0 {
		return {}, n, .Invalid_Header
	}
	if !has_escape {
		ref := Value_Ref{
			kind = .Slice,
			text = string(raw[start + 1:closing]),
		}
		return ref, closing + 1, .None
	}
	off := len(decode_buf^)
	i = start + 1
	for i < closing {
		if raw[i] == '\\' && i + 1 < closing {
			i += 1
		}
		if _, aerr := append(decode_buf, raw[i]); aerr != nil {
			return {}, closing + 1, .Out_Of_Memory
		}
		i += 1
	}
	return Value_Ref{kind = .Decoded, off = off, len = len(decode_buf^) - off}, closing + 1, .None
}

@(private, require_results)
parse_ext_value :: proc(raw: []u8, decode_buf: ^[dynamic]u8) -> (Value_Ref, Error) {
	q1 := -1
	q2 := -1
	for i in 0 ..< len(raw) {
		if raw[i] == '\'' {
			if q1 < 0 {
				q1 = i
			} else {
				q2 = i
				break
			}
		}
	}
	if q1 < 0 || q2 < 0 {
		return {}, .Invalid_Header
	}
	charset := raw[:q1]
	if !ascii_equal_ci(charset, "utf-8") && !ascii_equal_ci(charset, "us-ascii") &&
		!ascii_equal_ci(charset, "iso-8859-1") {
		return {}, .Invalid_Header
	}
	off := len(decode_buf^)
	i := q2 + 1
	for i < len(raw) {
		c := raw[i]
		if c == '%' {
			if i + 2 >= len(raw) {
				return {}, .Invalid_Header
			}
			hi, ok1 := decode_hex(raw[i + 1])
			lo, ok2 := decode_hex(raw[i + 2])
			if !ok1 || !ok2 {
				return {}, .Invalid_Header
			}
			if _, aerr := append(decode_buf, (hi << 4) | lo); aerr != nil {
				return {}, .Out_Of_Memory
			}
			i += 3
			continue
		}
		if c == '\r' || c == '\n' {
			return {}, .Invalid_Header
		}
		if _, aerr := append(decode_buf, c); aerr != nil {
			return {}, .Out_Of_Memory
		}
		i += 1
	}
	return Value_Ref{kind = .Decoded, off = off, len = len(decode_buf^) - off}, .None
}

@(private, require_results)
parse_disposition :: proc(value: string, meta: ^Part_Meta, decode_buf: ^[dynamic]u8) -> Error {
	raw := transmute([]u8)value
	n := len(raw)
	pos := 0
	for pos < n && raw[pos] != ';' {
		if raw[pos] == '\r' || raw[pos] == '\n' {
			return .Invalid_Header
		}
		pos += 1
	}
	name_ref: Value_Ref
	filename_ref: Value_Ref
	filename_star_ref: Value_Ref
	for pos < n {
		for pos < n && (raw[pos] == ';' || raw[pos] == ' ' || raw[pos] == '\t') {
			pos += 1
		}
		if pos >= n {
			break
		}
		pstart := pos
		for pos < n && raw[pos] != '=' && raw[pos] != ';' && raw[pos] != ' ' && raw[pos] != '\t' {
			pos += 1
		}
		pend := pos
		if pend == pstart {
			return .Invalid_Header
		}
		for pos < n && (raw[pos] == ' ' || raw[pos] == '\t') {
			pos += 1
		}
		if pos >= n || raw[pos] != '=' {
			return .Invalid_Header
		}
		pos += 1
		for pos < n && (raw[pos] == ' ' || raw[pos] == '\t') {
			pos += 1
		}
		if pos >= n {
			return .Invalid_Header
		}
		ref: Value_Ref
		had_escape := false
		if raw[pos] == '"' {
			pr, next, perr := parse_quoted_param(raw, pos, decode_buf)
			if perr != .None {
				return perr
			}
			ref = pr
			had_escape = pr.kind == .Decoded
			pos = next
			for pos < n && (raw[pos] == ' ' || raw[pos] == '\t') {
				pos += 1
			}
			if pos < n && raw[pos] != ';' {
				return .Invalid_Header
			}
		} else {
			vstart := pos
			for pos < n && raw[pos] != ';' {
				pos += 1
			}
			vend := pos
			for vend > vstart && (raw[vend - 1] == ' ' || raw[vend - 1] == '\t') {
				vend -= 1
			}
			ref = Value_Ref{kind = .Slice, text = string(raw[vstart:vend])}
		}
		pname := raw[pstart:pend]
		if ascii_equal_ci(pname, "name") {
			if name_ref.kind == .None {
				name_ref = ref
			}
		} else if ascii_equal_ci(pname, "filename") {
			if filename_ref.kind == .None {
				filename_ref = ref
			}
		} else if ascii_equal_ci(pname, "filename*") {
			if had_escape {
				return .Invalid_Header
			}
			ext_raw := transmute([]u8)ref.text
			ext_ref, eerr := parse_ext_value(ext_raw, decode_buf)
			if eerr != .None {
				return eerr
			}
			filename_star_ref = ext_ref
		}
	}
	db := decode_buf[:]
	meta.name = resolve_ref(name_ref, db)
	if filename_star_ref.kind != .None {
		meta.filename = resolve_ref(filename_star_ref, db)
	} else {
		meta.filename = resolve_ref(filename_ref, db)
	}
	return .None
}

// parse_header_block parses complete header lines from block into headers,
// extracting Content-Disposition fields and Content-Type. Header name/value
// strings slice into block; decoded values append into decode_buf.
@(private, require_results)
parse_header_block :: proc(
	block: []u8,
	headers: ^[dynamic]Header,
	meta: ^Part_Meta,
	decode_buf: ^[dynamic]u8,
	max_headers: int,
) -> Error {
	n := len(block)
	i := 0
	for i < n {
		line_end := i
		for line_end < n && block[line_end] != '\n' {
			line_end += 1
		}
		end := line_end
		if end > i && block[end - 1] == '\r' {
			end -= 1
		}
		line := block[i:end]
		if len(line) > 0 {
			colon := -1
			for k in 0 ..< len(line) {
				if line[k] == ':' {
					colon = k
					break
				}
			}
			if colon <= 0 {
				return .Invalid_Header
			}
			name_b := line[:colon]
			for c in name_b {
				if c <= 0x20 || c >= 0x7f || c == ':' {
					return .Invalid_Header
				}
			}
			val_b := line[colon + 1:]
			vs := 0
			ve := len(val_b)
			for vs < ve && (val_b[vs] == ' ' || val_b[vs] == '\t') {
				vs += 1
			}
			for ve > vs && (val_b[ve - 1] == ' ' || val_b[ve - 1] == '\t') {
				ve -= 1
			}
			val_b = val_b[vs:ve]
			for c in val_b {
				if c == '\r' || c == '\n' || c == 0x7f || (c < 0x20 && c != '\t') {
					return .Invalid_Header
				}
			}
			if len(headers) >= max_headers {
				return .Limit_Exceeded
			}
			if _, aerr := append(headers, Header{name = string(name_b), value = string(val_b)}); aerr != nil {
				return .Out_Of_Memory
			}
		}
		i = line_end + 1
	}
	found_disp := false
	found_ct := false
	for h in headers^ {
		if !found_disp && ascii_equal_ci_str(h.name, "content-disposition") {
			found_disp = true
			if derr := parse_disposition(h.value, meta, decode_buf); derr != .None {
				return derr
			}
		} else if !found_ct && ascii_equal_ci_str(h.name, "content-type") {
			found_ct = true
			meta.content_type = h.value
		}
	}
	meta.headers = headers[:]
	return .None
}


@(private)
Match_Status :: enum {
	No,
	Partial,
	Full,
}

@(private, require_results)
preamble_marker_byte :: #force_inline proc "contextless" (boundary: []u8, idx: int) -> u8 {
	if idx < 2 {
		return '-'
	}
	return boundary[idx - 2]
}

@(private, require_results)
match_preamble_marker :: proc "contextless" (buf: []u8, pos: int, boundary: []u8) -> (int, Match_Status) {
	mlen := 2 + len(boundary)
	avail := len(buf) - pos
	if avail > mlen {
		avail = mlen
	}
	for i in 0 ..< avail {
		if buf[pos + i] != preamble_marker_byte(boundary, i) {
			return i, .No
		}
	}
	if avail == mlen {
		return avail, .Full
	}
	return avail, .Partial
}

// find_first_boundary_slice locates the first --boundary at a line start in a
// contiguous slice (preamble ignored).
@(private, require_results)
find_first_boundary_slice :: proc "contextless" (body: []u8, boundary: []u8) -> (int, bool) {
	mlen := 2 + len(boundary)
	n := len(body)
	i := find_byte(body, 0, '-')
	for i < n {
		line_start := i == 0 || body[i - 1] == '\n'
		if line_start && i + mlen <= n {
			matched, st := match_preamble_marker(body, i, boundary)
			if st == .Full && matched == mlen {
				return i, true
			}
		}
		i = find_byte(body, i + 1, '-')
	}
	return 0, false
}
