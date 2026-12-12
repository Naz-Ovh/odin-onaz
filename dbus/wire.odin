// Minimal little-endian D-Bus wire encoder/decoder, ported from the
// Rust tray's dbus_wire.rs (crates/fdm-tray/src/dbus_wire.rs) and its
// tests. Portable: no OS calls. Big-endian messages are rejected.
package dbus

import "core:unicode/utf8"

// Message types.
MSG_METHOD_CALL :: 1
MSG_METHOD_RETURN :: 2
MSG_ERROR :: 3
MSG_SIGNAL :: 4

HDR_PATH :: 1
HDR_INTERFACE :: 2
HDR_MEMBER :: 3
HDR_ERROR_NAME :: 4
HDR_REPLY_SERIAL :: 5
HDR_DESTINATION :: 6
HDR_SENDER :: 7
HDR_SIGNATURE :: 8

// Header parameters for encode_message.
Header :: struct {
	msg_type:     u8,
	flags:        u8,
	serial:       u32,
	path:         Maybe(string),
	interface:    Maybe(string),
	member:       Maybe(string),
	error_name:   Maybe(string),
	reply_serial: Maybe(u32),
	destination:  Maybe(string),
	signature:    Maybe(string),
}

// Message is one decoded D-Bus message. String fields and body are
// views into the buffer passed to decode_message (the connection
// copies them into its pool before queueing).
Message :: struct {
	msg_type:     u8,
	flags:        u8,
	serial:       u32,
	path:         Maybe(string),
	interface:    Maybe(string),
	member:       Maybe(string),
	error_name:   Maybe(string),
	reply_serial: Maybe(u32),
	sender:       Maybe(string),
	signature:    string,
	body:         []u8,
}

// Decode_Status distinguishes more-data-needed from garbage.
Decode_Status :: enum {
	Ok,
	Incomplete,
	Invalid,
}

// Writer builds a little-endian D-Bus payload with alignment padding.
Writer :: struct {
	buf: [dynamic]u8,
}

writer_make :: proc(allocator := context.allocator) -> Writer {
	return Writer{buf = make([dynamic]u8, allocator)}
}

writer_bytes :: proc(w: ^Writer) -> []u8 {
	return w.buf[:]
}

w_align :: proc(w: ^Writer, align: int) {
	rem := len(w.buf) % align
	pad := (align - rem) % align
	for _ in 0 ..< pad {
		append(&w.buf, 0)
	}
}

w_u8 :: proc(w: ^Writer, v: u8) {
	append(&w.buf, v)
}

w_u32 :: proc(w: ^Writer, v: u32) {
	w_align(w, 4)
	append(&w.buf, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
}

w_i32 :: proc(w: ^Writer, v: i32) {
	w_u32(w, u32(v))
}

w_bool :: proc(w: ^Writer, v: bool) {
	w_u32(w, 1 if v else 0)
}

w_string :: proc(w: ^Writer, s: string) {
	w_align(w, 4)
	n := u32(len(s))
	append(&w.buf, u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24))
	append(&w.buf, ..transmute([]u8)s)
	append(&w.buf, 0)
}

w_object_path :: proc(w: ^Writer, s: string) {
	w_string(w, s)
}

w_signature :: proc(w: ^Writer, s: string) {
	n := min(len(s), 255)
	append(&w.buf, u8(n))
	append(&w.buf, ..transmute([]u8)s[:n])
	append(&w.buf, 0)
}

// w_variant writes a signature; the caller then writes the value
// (value writers align themselves per type).
w_variant :: proc(w: ^Writer, sig: string) {
	w_signature(w, sig)
}

// w_struct aligns to 8 then runs the fill procedure.
w_struct :: proc(w: ^Writer, fill: proc(w_: ^Writer)) {
	w_align(w, 8)
	fill(w)
}

// w_array writes a u32 byte-length prefix, aligns, then fills.
w_array :: proc(w: ^Writer, elem_align: int, fill: proc(w_: ^Writer)) {
	w_align(w, 4)
	len_pos := len(w.buf)
	append(&w.buf, 0, 0, 0, 0)
	w_align(w, elem_align)
	start := len(w.buf)
	fill(w)
	n := u32(len(w.buf) - start)
	w.buf[len_pos] = u8(n)
	w.buf[len_pos + 1] = u8(n >> 8)
	w.buf[len_pos + 2] = u8(n >> 16)
	w.buf[len_pos + 3] = u8(n >> 24)
}

// w_bytes_array writes an array of bytes (align 1).
w_bytes_array :: proc(w: ^Writer, bytes: []u8) {
	w_align(w, 4)
	n := u32(len(bytes))
	append(&w.buf, u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24))
	append(&w.buf, ..bytes)
}

// type_align returns the alignment of a complete type from its signature.
type_align :: proc(sig: []u8) -> int {
	if len(sig) == 0 {
		return 1
	}
	switch sig[0] {
	case 'b', 'i', 'u', 'h', 's', 'o', 'a':
		return 4
	case 'n', 'q':
		return 2
	case 'x', 't', 'd', '(', '{':
		return 8
	case:
		return 1
	}
}

// encode_message builds a complete message (header + padding + body).
// The caller owns the returned slice (the writer's buffer) and
// deletes it with the same allocator; most callers pass the temp
// allocator and let the batch reset free it.
encode_message :: proc(hdr: Header, body: []u8, allocator := context.allocator) -> []u8 {
	w := writer_make(allocator)
	w_u8(&w, 'l')
	w_u8(&w, hdr.msg_type)
	w_u8(&w, hdr.flags)
	w_u8(&w, 1)
	w_u32(&w, u32(len(body)))
	w_u32(&w, hdr.serial)
	// Header fields array: u32 byte length, align 8, then structs.
	w_align(&w, 4)
	len_pos := len(w.buf)
	append(&w.buf, 0, 0, 0, 0)
	w_align(&w, 8)
	fields_start := len(w.buf)
	if hdr.path != nil {
		hdr_field_string(&w, HDR_PATH, "o", hdr.path.?)
	}
	if hdr.interface != nil {
		hdr_field_string(&w, HDR_INTERFACE, "s", hdr.interface.?)
	}
	if hdr.member != nil {
		hdr_field_string(&w, HDR_MEMBER, "s", hdr.member.?)
	}
	if hdr.error_name != nil {
		hdr_field_string(&w, HDR_ERROR_NAME, "s", hdr.error_name.?)
	}
	if hdr.reply_serial != nil {
		hdr_field_u32(&w, HDR_REPLY_SERIAL, hdr.reply_serial.?)
	}
	if hdr.destination != nil {
		hdr_field_string(&w, HDR_DESTINATION, "s", hdr.destination.?)
	}
	if hdr.signature != nil && len(hdr.signature.?) > 0 {
		w_align(&w, 8)
		w_u8(&w, HDR_SIGNATURE)
		w_signature(&w, "g")
		w_signature(&w, hdr.signature.?)
	}
	n := u32(len(w.buf) - fields_start)
	w.buf[len_pos] = u8(n)
	w.buf[len_pos + 1] = u8(n >> 8)
	w.buf[len_pos + 2] = u8(n >> 16)
	w.buf[len_pos + 3] = u8(n >> 24)
	w_align(&w, 8)
	append(&w.buf, ..body)
	return w.buf[:]
}

hdr_field_string :: proc(w: ^Writer, code: u8, sig, v: string) {
	w_align(w, 8)
	w_u8(w, code)
	w_signature(w, sig)
	w_string(w, v)
}

hdr_field_u32 :: proc(w: ^Writer, code: u8, v: u32) {
	w_align(w, 8)
	w_u8(w, code)
	w_signature(w, "u")
	w_u32(w, v)
}

// Reader decodes D-Bus values from a message buffer (little-endian).
// Errors latch into r.ok = false; returned values are then zero.
Reader :: struct {
	buf: []u8,
	pos: int,
	ok:  bool,
}

reader_make :: proc(buf: []u8) -> Reader {
	return Reader{buf = buf, ok = true}
}

r_align :: proc(r: ^Reader, align: int) -> bool {
	rem := r.pos % align
	if rem != 0 {
		next := r.pos + (align - rem)
		if next > len(r.buf) {
			r.ok = false
			return false
		}
		r.pos = next
	}
	return r.ok
}

r_take :: proc(r: ^Reader, n: int) -> []u8 {
	if !r.ok || n < 0 || r.pos + n > len(r.buf) {
		r.ok = false
		return nil
	}
	slice := r.buf[r.pos:r.pos + n]
	r.pos += n
	return slice
}

r_u8 :: proc(r: ^Reader) -> u8 {
	b := r_take(r, 1)
	if !r.ok {
		return 0
	}
	return b[0]
}

r_u32 :: proc(r: ^Reader) -> u32 {
	if !r_align(r, 4) {
		return 0
	}
	b := r_take(r, 4)
	if !r.ok {
		return 0
	}
	return u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
}

r_i32 :: proc(r: ^Reader) -> i32 {
	return i32(r_u32(r))
}

r_bool :: proc(r: ^Reader) -> bool {
	return r_u32(r) != 0
}

r_string :: proc(r: ^Reader) -> string {
	n := r_u32(r)
	if !r.ok {
		return ""
	}
	bytes := r_take(r, int(n))
	if !r.ok {
		return ""
	}
	_ = r_u8(r)
	if !r.ok {
		return ""
	}
	s := string(bytes)
	if !utf8.valid_string(s) {
		r.ok = false
		return ""
	}
	return s
}

r_signature :: proc(r: ^Reader) -> string {
	n := int(r_u8(r))
	if !r.ok {
		return ""
	}
	bytes := r_take(r, n)
	if !r.ok {
		return ""
	}
	_ = r_u8(r)
	if !r.ok {
		return ""
	}
	s := string(bytes)
	if !utf8.valid_string(s) {
		r.ok = false
		return ""
	}
	return s
}

// r_array_end reads an array byte-length and alignment, returning the
// absolute end position of the array content.
r_array_end :: proc(r: ^Reader, elem_align: int) -> (int, bool) {
	byte_len := r_u32(r)
	if !r.ok || !r_align(r, elem_align) {
		return 0, false
	}
	end := r.pos + int(byte_len)
	if end > len(r.buf) {
		r.ok = false
		return 0, false
	}
	return end, true
}

// r_i32_array reads an array of i32. The caller owns the result and
// deletes it with the same allocator (default: the caller's temp
// batch). On a parse failure the partial array is freed here and
// nil is returned.
r_i32_array :: proc(r: ^Reader, allocator := context.temp_allocator) -> []i32 {
	end, ok := r_array_end(r, 4)
	if !ok {
		return nil
	}
	out := make([dynamic]i32, allocator)
	for r.pos < end {
		v := r_i32(r)
		if !r.ok || r.pos > end {
			r.ok = false
			delete(out)
			return nil
		}
		append(&out, v)
	}
	return out[:]
}

// r_string_array reads an array of strings (views into r.buf; the
// slice itself is caller-owned like r_i32_array).
r_string_array :: proc(r: ^Reader, allocator := context.temp_allocator) -> []string {
	end, ok := r_array_end(r, 4)
	if !ok {
		return nil
	}
	out := make([dynamic]string, allocator)
	for r.pos < end {
		s := r_string(r)
		if !r.ok || r.pos > end {
			r.ok = false
			delete(out)
			return nil
		}
		append(&out, s)
	}
	return out[:]
}

// Maximum container/variant nesting accepted while skipping. The
// D-Bus specification caps container depth at 32; nested variants in
// untrusted messages must not recurse without bound.
SKIP_MAX_DEPTH :: 32

// skip_variant skips one complete variant value.
skip_variant :: proc(r: ^Reader) -> bool {
	return skip_variant_depth(r, 0)
}

skip_variant_depth :: proc(r: ^Reader, depth: int) -> bool {
	if depth >= SKIP_MAX_DEPTH {
		r.ok = false
		return false
	}
	sig := r_signature(r)
	if !r.ok {
		return false
	}
	return skip_complete_type_depth(r, sig, depth)
}

skip_complete_type :: proc(r: ^Reader, sig: string) -> bool {
	return skip_complete_type_depth(r, sig, 0)
}

skip_complete_type_depth :: proc(r: ^Reader, sig: string, depth: int) -> bool {
	if len(sig) == 0 {
		return true
	}
	_, ok := skip_one_depth(r, transmute([]u8)sig, depth)
	return ok
}

// skip_one skips one complete type; returns signature bytes consumed.
skip_one :: proc(r: ^Reader, sig: []u8) -> (int, bool) {
	return skip_one_depth(r, sig, 0)
}

skip_one_depth :: proc(r: ^Reader, sig: []u8, depth: int) -> (int, bool) {
	if len(sig) == 0 {
		return 0, true
	}
	switch sig[0] {
	case 'y':
		_ = r_u8(r)
		return 1, r.ok
	case 'b', 'i', 'u', 'h':
		_ = r_u32(r)
		return 1, r.ok
	case 'n', 'q':
		if !r_align(r, 2) {
			return 0, false
		}
		_ = r_take(r, 2)
		return 1, r.ok
	case 'x', 't', 'd':
		if !r_align(r, 8) {
			return 0, false
		}
		_ = r_take(r, 8)
		return 1, r.ok
	case 's', 'o':
		_ = r_string(r)
		return 1, r.ok
	case 'g':
		_ = r_signature(r)
		return 1, r.ok
	case 'v':
		return 1, skip_variant_depth(r, depth + 1)
	case 'a':
		return skip_array(r, sig)
	case '(', '{':
		return skip_compound_depth(r, sig, depth)
	case:
		r.ok = false
		return 0, false
	}
}

skip_array :: proc(r: ^Reader, sig: []u8) -> (int, bool) {
	byte_len := r_u32(r)
	if !r.ok {
		return 0, false
	}
	if !r_align(r, type_align(sig[1:])) {
		return 0, false
	}
	end := r.pos + int(byte_len)
	if end > len(r.buf) {
		r.ok = false
		return 0, false
	}
	r.pos = end
	return complete_type_len(sig), true
}

skip_compound :: proc(r: ^Reader, sig: []u8) -> (int, bool) {
	return skip_compound_depth(r, sig, 0)
}

skip_compound_depth :: proc(r: ^Reader, sig: []u8, depth: int) -> (int, bool) {
	if depth >= SKIP_MAX_DEPTH {
		r.ok = false
		return 0, false
	}
	if !r_align(r, 8) {
		return 0, false
	}
	total := complete_type_len(sig)
	close_ch: u8 = ')' if sig[0] == '(' else '}'
	if total < 2 || total > len(sig) || sig[total - 1] != close_ch {
		r.ok = false
		return 0, false
	}
	inner := sig[1:total - 1]
	idx := 0
	for idx < len(inner) {
		step, ok := skip_one_depth(r, inner[idx:], depth + 1)
		if !ok || step == 0 {
			return 0, false
		}
		idx += step
	}
	return total, true
}

complete_type_len :: proc(sig: []u8) -> int {
	if len(sig) == 0 {
		return 0
	}
	// Count a run of array markers iteratively so a long run of 'a'
	// bytes cannot recurse.
	lead := 0
	for lead < len(sig) && sig[lead] == 'a' {
		lead += 1
	}
	if lead > 0 {
		if lead >= len(sig) {
			return lead
		}
		return lead + complete_type_len(sig[lead:])
	}
	switch sig[0] {
	case '(', '{':
		open := sig[0]
		close: u8 = ')' if open == '(' else '}'
		depth := 0
		for ch, i in sig {
			if ch == open {
				depth += 1
			} else if ch == close {
				depth -= 1
				if depth == 0 {
					return i + 1
				}
			}
		}
		return 0
	case:
		return 1
	}
}

read_u32le :: proc(b: []u8) -> u32 {
	return u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
}

align8_up :: proc(v: int) -> int {
	return (v + 7) &~ 7
}

// decode_message parses one complete message from buf (which must
// start at a message boundary). consumed is the unpadded message
// length; callers align up to the next multiple of 8.
decode_message :: proc(buf: []u8) -> (msg: Message, consumed: int, status: Decode_Status) {
	if len(buf) < 16 {
		return {}, 0, .Incomplete
	}
	if buf[0] != 'l' {
		return {}, 0, .Invalid
	}
	body_len := int(read_u32le(buf[4:8]))
	serial := read_u32le(buf[8:12])
	fields_len := int(read_u32le(buf[12:16]))
	if fields_len > 64 * 1024 || body_len > 4 * 1024 * 1024 || fields_len < 0 || body_len < 0 {
		return {}, 0, .Invalid
	}
	hdr_padded := align8_up(16 + fields_len)
	total := hdr_padded + body_len
	if len(buf) < total {
		return {}, 0, .Incomplete
	}
	msg = Message{
		msg_type = buf[1],
		flags = buf[2],
		serial = serial,
		body = buf[hdr_padded:total],
	}
	r := reader_make(buf[16:16 + fields_len])
	for r.pos < fields_len {
		if !r_align(&r, 8) {
			return {}, 0, .Invalid
		}
		if r.pos >= fields_len {
			break
		}
		code := r_u8(&r)
		sig := r_signature(&r)
		if !r.ok {
			return {}, 0, .Invalid
		}
		switch code {
		case HDR_PATH:
			if sig == "o" { msg.path = r_string(&r) } else if !skip_complete_type(&r, sig) { return {}, 0, .Invalid }
		case HDR_INTERFACE:
			if sig == "s" { msg.interface = r_string(&r) } else if !skip_complete_type(&r, sig) { return {}, 0, .Invalid }
		case HDR_MEMBER:
			if sig == "s" { msg.member = r_string(&r) } else if !skip_complete_type(&r, sig) { return {}, 0, .Invalid }
		case HDR_ERROR_NAME:
			if sig == "s" { msg.error_name = r_string(&r) } else if !skip_complete_type(&r, sig) { return {}, 0, .Invalid }
		case HDR_REPLY_SERIAL:
			if sig == "u" { msg.reply_serial = r_u32(&r) } else if !skip_complete_type(&r, sig) { return {}, 0, .Invalid }
		case HDR_SENDER:
			if sig == "s" { msg.sender = r_string(&r) } else if !skip_complete_type(&r, sig) { return {}, 0, .Invalid }
		case HDR_SIGNATURE:
			if sig == "g" { msg.signature = r_signature(&r) } else if !skip_complete_type(&r, sig) { return {}, 0, .Invalid }
		case:
			if !skip_complete_type(&r, sig) {
				return {}, 0, .Invalid
			}
		}
		if !r.ok {
			return {}, 0, .Invalid
		}
	}
	return msg, total, .Ok
}