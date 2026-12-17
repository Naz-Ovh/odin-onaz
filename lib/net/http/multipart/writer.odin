package multipart

// Sans-I/O multipart/form-data encoder appending canonical CRLF framing to
// a caller-owned dynamic byte buffer.

Writer :: struct {
	buf:          ^[dynamic]u8,
	boundary:     [MAX_BOUNDARY_LEN]u8,
	boundary_len: int,
	closed:       bool,
	failed:       Error,
}

@(private, require_results)
writer_append_bytes :: proc(w: ^Writer, data: []u8) -> Error {
	if w == nil || w.buf == nil {
		return .Buffer_Too_Small
	}
	if w.failed != .None {
		return w.failed
	}
	if len(data) == 0 {
		return .None
	}
	if _, aerr := append(w.buf, ..data); aerr != nil {
		w.failed = .Out_Of_Memory
		return w.failed
	}
	return .None
}

@(private, require_results)
writer_append_byte :: proc(w: ^Writer, b: u8) -> Error {
	if w == nil || w.buf == nil {
		return .Buffer_Too_Small
	}
	if w.failed != .None {
		return w.failed
	}
	if _, aerr := append(w.buf, b); aerr != nil {
		w.failed = .Out_Of_Memory
		return w.failed
	}
	return .None
}

@(private, require_results)
writer_append_string :: proc(w: ^Writer, s: string) -> Error {
	return writer_append_bytes(w, transmute([]u8)s)
}

// writer_init resets w to write parts with boundary into buf.
@(require_results)
writer_init :: proc(w: ^Writer, buf: ^[dynamic]u8, boundary := DEFAULT_BOUNDARY) -> Error {
	if w == nil {
		return .Buffer_Too_Small
	}
	w^ = {}
	if buf == nil {
		return .Buffer_Too_Small
	}
	if verr := validate_boundary(boundary); verr != .None {
		return verr
	}
	w.buf = buf
	w.boundary_len = len(boundary)
	for i in 0 ..< len(boundary) {
		w.boundary[i] = boundary[i]
	}
	return .None
}

@(private, require_results)
writer_boundary_is_token :: proc "contextless" (w: ^Writer) -> bool {
	for i in 0 ..< w.boundary_len {
		c := w.boundary[i]
		alnum := (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
		if !alnum && c != '\'' && c != '+' && c != '_' && c != '-' && c != '.' {
			return false
		}
	}
	return true
}

// writer_content_type formats the Content-Type header value for the writer's
// boundary. The returned string is allocated with allocator and owned by the
// caller (free with delete(value, allocator)).
@(require_results)
writer_content_type :: proc(w: ^Writer, allocator := context.allocator) -> (string, Error) {
	if w == nil || w.buf == nil || w.boundary_len == 0 {
		return "", .Invalid_Boundary
	}
	alloc := default_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	append_s := proc(b: ^[dynamic]u8, s: string) -> bool {
		if _, aerr := append(b, ..transmute([]u8)s); aerr != nil {
			return false
		}
		return true
	}
	if !append_s(&buf, "multipart/form-data; boundary=") {
		delete(buf)
		return "", .Out_Of_Memory
	}
	quoted := !writer_boundary_is_token(w)
	if quoted {
		if _, aerr := append(&buf, u8('"')); aerr != nil {
			delete(buf)
			return "", .Out_Of_Memory
		}
	}
	if _, aerr := append(&buf, ..w.boundary[:w.boundary_len]); aerr != nil {
		delete(buf)
		return "", .Out_Of_Memory
	}
	if quoted {
		if _, aerr := append(&buf, u8('"')); aerr != nil {
			delete(buf)
			return "", .Out_Of_Memory
		}
	}
	return string(buf[:]), .None
}

// writer_append_escaped_quoted writes a quoted-string escaped name/filename.
@(private, require_results)
writer_append_escaped_quoted :: proc(w: ^Writer, s: string) -> Error {
	hex := "0123456789ABCDEF"
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '"' || c == '\\' {
			if err := writer_append_byte(w, '\\'); err != .None {
				return err
			}
			if err := writer_append_byte(w, c); err != .None {
				return err
			}
		} else if c < 0x20 || c == 0x7f {
			if err := writer_append_string(w, "%"); err != .None {
				return err
			}
			if err := writer_append_byte(w, hex[(c >> 4) & 0xF]); err != .None {
				return err
			}
			if err := writer_append_byte(w, hex[c & 0xF]); err != .None {
				return err
			}
		} else {
			if err := writer_append_byte(w, c); err != .None {
				return err
			}
		}
	}
	return .None
}

@(private, require_results)
header_is_valid :: proc "contextless" (name, value: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for i in 0 ..< len(name) {
		c := name[i]
		if c <= 0x20 || c >= 0x7f || c == ':' {
			return false
		}
	}
	for i in 0 ..< len(value) {
		c := value[i]
		if c == '\r' || c == '\n' || c == 0 || c == 0x7f {
			return false
		}
	}
	return true
}

@(private, require_results)
writer_begin_part :: proc(w: ^Writer) -> Error {
	if err := writer_append_string(w, "--"); err != .None {
		return err
	}
	if err := writer_append_bytes(w, w.boundary[:w.boundary_len]); err != .None {
		return err
	}
	return writer_append_string(w, "\r\n")
}

@(private, require_results)
writer_end_part :: proc(w: ^Writer, data: []u8) -> Error {
	if err := writer_append_bytes(w, data); err != .None {
		return err
	}
	return writer_append_string(w, "\r\n")
}

@(private, require_results)
writer_check_open :: proc(w: ^Writer) -> Error {
	if w == nil || w.buf == nil || w.boundary_len == 0 {
		return .Buffer_Too_Small
	}
	if w.failed != .None {
		return w.failed
	}
	if w.closed {
		return .Malformed
	}
	return .None
}

// writer_write_field appends one form field part.
@(require_results)
writer_write_field :: proc(w: ^Writer, name: string, value: []u8) -> Error {
	if err := writer_check_open(w); err != .None {
		return err
	}
	if err := writer_begin_part(w); err != .None {
		return err
	}
	if err := writer_append_string(w, "Content-Disposition: form-data; name=\""); err != .None {
		return err
	}
	if err := writer_append_escaped_quoted(w, name); err != .None {
		return err
	}
	if err := writer_append_string(w, "\"\r\n\r\n"); err != .None {
		return err
	}
	return writer_end_part(w, value)
}

// writer_write_file appends one file part with escaped field name and filename.
@(require_results)
writer_write_file :: proc(
	w: ^Writer,
	field_name: string,
	filename: string,
	content_type: string,
	data: []u8,
) -> Error {
	if err := writer_check_open(w); err != .None {
		return err
	}
	if len(content_type) > 0 && !header_is_valid("Content-Type", content_type) {
		return .Invalid_Header
	}
	if err := writer_begin_part(w); err != .None {
		return err
	}
	if err := writer_append_string(w, "Content-Disposition: form-data; name=\""); err != .None {
		return err
	}
	if err := writer_append_escaped_quoted(w, field_name); err != .None {
		return err
	}
	if err := writer_append_string(w, "\"; filename=\""); err != .None {
		return err
	}
	if err := writer_append_escaped_quoted(w, filename); err != .None {
		return err
	}
	if err := writer_append_string(w, "\"\r\n"); err != .None {
		return err
	}
	if len(content_type) > 0 {
		if err := writer_append_string(w, "Content-Type: "); err != .None {
			return err
		}
		if err := writer_append_string(w, content_type); err != .None {
			return err
		}
		if err := writer_append_string(w, "\r\n"); err != .None {
			return err
		}
	}
	if err := writer_append_string(w, "\r\n"); err != .None {
		return err
	}
	return writer_end_part(w, data)
}

// writer_write_part appends one part with caller-supplied headers and data.
@(require_results)
writer_write_part :: proc(w: ^Writer, headers: []Header, data: []u8) -> Error {
	if err := writer_check_open(w); err != .None {
		return err
	}
	for h in headers {
		if !header_is_valid(h.name, h.value) {
			return .Invalid_Header
		}
	}
	if err := writer_begin_part(w); err != .None {
		return err
	}
	for h in headers {
		if err := writer_append_string(w, h.name); err != .None {
			return err
		}
		if err := writer_append_string(w, ": "); err != .None {
			return err
		}
		if err := writer_append_string(w, h.value); err != .None {
			return err
		}
		if err := writer_append_string(w, "\r\n"); err != .None {
			return err
		}
	}
	if err := writer_append_string(w, "\r\n"); err != .None {
		return err
	}
	return writer_end_part(w, data)
}

// writer_close appends the closing delimiter. It is idempotent.
@(require_results)
writer_close :: proc(w: ^Writer) -> Error {
	if w == nil || w.buf == nil || w.boundary_len == 0 {
		return .Buffer_Too_Small
	}
	if w.failed != .None {
		return w.failed
	}
	if w.closed {
		return .None
	}
	if err := writer_append_string(w, "--"); err != .None {
		return err
	}
	if err := writer_append_bytes(w, w.boundary[:w.boundary_len]); err != .None {
		return err
	}
	if err := writer_append_string(w, "--\r\n"); err != .None {
		return err
	}
	w.closed = true
	return .None
}
