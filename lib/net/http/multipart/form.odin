package multipart

// One-shot multipart/form-data DOM convenience API. Bodies and simple header
// values are zero-copy views into the caller body slice.

import "base:runtime"

// Form_Part is one parsed DOM part. body and simple strings borrow body.
Form_Part :: struct {
	name:         string,
	filename:     string,
	content_type: string,
	headers:      []Header,
	body:         []u8,
}

// Form owns parsed part metadata and any decoded filename storage. It is a
// valid zero value; call form_destroy when finished.
Form :: struct {
	parts:     [dynamic]Form_Part,
	allocator: runtime.Allocator,
	owned:     [dynamic][dynamic]u8,
}

@(private, require_results)
parse_boundary_tail :: proc "contextless" (body: []u8, pos: int) -> (bool, int, Error) {
	n := len(body)
	i := pos
	for i < n && (body[i] == ' ' || body[i] == '\t') {
		i += 1
	}
	if i >= n {
		return false, i, .Eof
	}
	if body[i] == '-' {
		if i + 1 >= n {
			return false, i, .Eof
		}
		if body[i + 1] != '-' {
			return false, i, .Malformed
		}
		return true, i + 2, .None
	}
	if body[i] == '\r' {
		if i + 1 >= n {
			return false, i, .Eof
		}
		if body[i + 1] != '\n' {
			return false, i, .Malformed
		}
		return false, i + 2, .None
	}
	if body[i] == '\n' {
		return false, i + 1, .None
	}
	return false, i, .Malformed
}

// find_header_block finds the blank line ending a part header block within
// max_bytes. end is the header block length and next is after the blank line.
@(private, require_results)
find_header_block :: proc "contextless" (buf: []u8, max_bytes: int) -> (int, int, Error) {
	n := len(buf)
	pos := 0
	line_start := 0
	for pos < n {
		if pos >= max_bytes {
			return 0, 0, .Limit_Exceeded
		}
		c := buf[pos]
		if c == '\r' {
			if pos + 1 >= n {
				return 0, 0, .Eof
			}
			if pos + 1 >= max_bytes {
				return 0, 0, .Limit_Exceeded
			}
			if buf[pos + 1] != '\n' {
				return 0, 0, .Invalid_Header
			}
			if pos == line_start {
				return line_start, pos + 2, .None
			}
			line_start = pos + 2
			pos += 2
			continue
		}
		if c == '\n' {
			if pos == line_start {
				return line_start, pos + 1, .None
			}
			line_start = pos + 1
			pos += 1
			continue
		}
		pos += 1
	}
	return 0, 0, .Eof
}

@(private, require_results)
form_parse_part :: proc(
	f: ^Form,
	body: []u8,
	pos: int,
	boundary: []u8,
	lim: Limits,
) -> (Form_Part, int, bool, Error) {
	if pos > len(body) {
		return {}, pos, false, .Eof
	}
	block_end, headers_next, herr := find_header_block(body[pos:], lim.max_header_bytes)
	if herr != .None {
		return {}, pos, false, herr
	}
	block := body[pos:pos + block_end]
	data_start := pos + headers_next
	headers: [dynamic]Header
	headers.allocator = f.allocator
	decode_buf: [dynamic]u8
	decode_buf.allocator = f.allocator
	meta: Part_Meta
	if perr := parse_header_block(
		block,
		&headers,
		&meta,
		&decode_buf,
		lim.max_headers_per_part,
	); perr != .None {
		delete(headers)
		delete(decode_buf)
		return {}, pos, false, perr
	}
	if len(decode_buf) > 0 {
		if _, aerr := append(&f.owned, decode_buf); aerr != nil {
			delete(headers)
			delete(decode_buf)
			return {}, pos, false, .Out_Of_Memory
		}
	} else {
		delete(decode_buf)
	}
	found_at, dlen, st := find_body_delimiter(body[data_start:], boundary)
	if st != .Full {
		delete(headers)
		return {}, pos, false, st == .Partial ? Error.Eof : Error.Malformed
	}
	data_end := data_start + found_at
	data := body[data_start:data_end]
	if lim.max_part_bytes >= 0 && i64(len(data)) > lim.max_part_bytes {
		delete(headers)
		return {}, pos, false, .Limit_Exceeded
	}
	tail_pos := data_end + dlen
	is_close, next_pos, terr := parse_boundary_tail(body, tail_pos)
	if terr != .None {
		delete(headers)
		return {}, pos, false, terr
	}
	part := Form_Part{
		name         = meta.name,
		filename     = meta.filename,
		content_type = meta.content_type,
		headers      = headers[:],
		body         = data,
	}
	return part, next_pos, is_close, .None
}

// parse_all parses a complete multipart/form-data body into a DOM. Payload
// slices and unescaped header strings borrow body; decoded names/filenames
// are owned by the returned Form. Call form_destroy when finished.
@(require_results)
parse_all :: proc(
	body: []u8,
	boundary: string,
	limits := Limits{},
	allocator := context.allocator,
) -> (form: Form, err: Error) {
	if verr := validate_boundary(boundary); verr != .None {
		return {}, verr
	}
	lim := resolve_limits(limits)
	alloc := default_allocator(allocator)
	form.allocator = alloc
	form.parts.allocator = alloc
	form.owned.allocator = alloc
	b := transmute([]u8)boundary
	marker_start, found := find_first_boundary_slice(body, b)
	if !found {
		if len(body) == 0 {
			return {}, .Eof
		}
		return {}, .Malformed
	}
	after := marker_start + 2 + len(b)
	is_close, pos, terr := parse_boundary_tail(body, after)
	if terr != .None {
		return {}, terr
	}
	if is_close {
		return form, .None
	}
	for {
		if len(form.parts) >= lim.max_parts {
			form_destroy(&form)
			return {}, .Limit_Exceeded
		}
		part, next_pos, close, perr := form_parse_part(&form, body, pos, b, lim)
		if perr != .None {
			form_destroy(&form)
			return {}, perr
		}
		if _, aerr := append(&form.parts, part); aerr != nil {
			delete(part.headers, alloc)
			form_destroy(&form)
			return {}, .Out_Of_Memory
		}
		if close {
			break
		}
		pos = next_pos
	}
	return form, .None
}

// form_destroy frees Form-owned metadata and decoded strings.
form_destroy :: proc(f: ^Form) {
	if f == nil {
		return
	}
	alloc := default_allocator(f.allocator)
	for i in 0 ..< len(f.owned) {
		delete(f.owned[i])
	}
	if raw_data(f.owned) != nil {
		delete(f.owned)
	}
	for i in 0 ..< len(f.parts) {
		h := f.parts[i].headers
		if raw_data(h) != nil {
			delete(h, alloc)
		}
	}
	if raw_data(f.parts) != nil {
		delete(f.parts)
	}
	f^ = {}
}

// form_value returns the first non-file field body named name.
@(require_results)
form_value :: proc(f: ^Form, name: string) -> (string, bool) {
	if f == nil {
		return "", false
	}
	for i in 0 ..< len(f.parts) {
		p := f.parts[i]
		if p.name == name && p.filename == "" {
			return string(p.body), true
		}
	}
	return "", false
}

// form_file returns the first file part named name.
@(require_results)
form_file :: proc(f: ^Form, name: string) -> (Form_Part, bool) {
	if f == nil {
		return {}, false
	}
	for i in 0 ..< len(f.parts) {
		p := f.parts[i]
		if p.name == name && p.filename != "" {
			return p, true
		}
	}
	return {}, false
}
