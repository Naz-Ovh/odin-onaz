package smtp

import "core:encoding/base64"
import "core:sync"
import "core:time"

// Sequence for generated Message-ID and boundaries. The atomic update only
// needs a unique value across threads; no other memory is published with it.
@(private)
message_seq: u64

@(private)
next_seq :: proc() -> u64 {
	return sync.atomic_add(&message_seq, u64(1)) + 1
}

@(private)
append_u64_dec :: proc(dst: ^[dynamic]u8, value: u64) -> Error {
	if value == 0 {
		return append_raw_byte(dst, '0')
	}
	buf: [20]u8
	n := 0
	v := value
	for v > 0 {
		buf[n] = u8('0' + v % 10)
		v /= 10
		n += 1
	}
	for i := n - 1; i >= 0; i -= 1 {
		append_raw_byte(dst, buf[i]) or_return
	}
	return .None
}

@(private)
append_two_digits :: proc(dst: ^[dynamic]u8, value: int) -> Error {
	v := max(value, 0)
	append_raw_byte(dst, u8('0' + (v / 10) % 10)) or_return
	return append_raw_byte(dst, u8('0' + v % 10))
}

@(private)
append_base64_chunk :: proc(dst: ^[dynamic]u8, chunk: []u8) -> Error {
	if len(chunk) == 0 {
		return .None
	}
	buf: [76]u8
	enc, err := base64.encode_into_buf(buf[:], chunk)
	if err != nil {
		return .Invalid_Argument
	}
	return append_raw_bytes(dst, enc)
}

@(private)
append_base64_unwrapped :: proc(dst: ^[dynamic]u8, data: []u8) -> Error {
	rest := data
	for len(rest) > 0 {
		take := min(len(rest), 57)
		append_base64_chunk(dst, rest[:take]) or_return
		rest = rest[take:]
	}
	return .None
}

@(private)
append_base64_wrapped :: proc(dst: ^[dynamic]u8, data: []u8) -> Error {
	rest := data
	for len(rest) > 0 {
		take := min(len(rest), 57)
		append_base64_chunk(dst, rest[:take]) or_return
		append_raw_string(dst, "\r\n") or_return
		rest = rest[take:]
	}
	return .None
}

@(private)
is_ascii_printable :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] < 0x20 || s[i] > 0x7E {
			return false
		}
	}
	return true
}

// append_encoded_word writes s as RFC 2047 UTF-8 B encoded-words.
@(private)
append_encoded_word :: proc(dst: ^[dynamic]u8, s: string) -> Error {
	rest := transmute([]u8)s
	for len(rest) > 0 {
		take := min(len(rest), 45)
		append_raw_string(dst, "=?UTF-8?B?") or_return
		append_base64_chunk(dst, rest[:take]) or_return
		append_raw_string(dst, "?=") or_return
		rest = rest[take:]
		if len(rest) > 0 {
			append_raw_string(dst, "\r\n ") or_return
		}
	}
	return .None
}

@(private)
append_subject :: proc(dst: ^[dynamic]u8, subject: string) -> Error {
	if is_ascii_printable(subject) {
		return append_raw_string(dst, subject)
	}
	return append_encoded_word(dst, subject)
}

@(private)
append_address :: proc(dst: ^[dynamic]u8, addr: string) -> Error {
	for i in 0 ..< len(addr) {
		if addr[i] == '<' {
			return append_raw_string(dst, addr)
		}
	}
	append_raw_byte(dst, '<') or_return
	append_raw_string(dst, addr) or_return
	return append_raw_byte(dst, '>')
}

@(private)
append_address_list :: proc(dst: ^[dynamic]u8, addrs: []string) -> Error {
	for addr, i in addrs {
		if i > 0 {
			append_raw_string(dst, ", ") or_return
		}
		append_address(dst, addr) or_return
	}
	return .None
}

@(private)
append_filename_param :: proc(dst: ^[dynamic]u8, filename: string) -> Error {
	append_raw_byte(dst, '"') or_return
	if !is_ascii_printable(filename) {
		append_encoded_word(dst, filename) or_return
		return append_raw_byte(dst, '"')
	}
	for i in 0 ..< len(filename) {
		c := filename[i]
		if c == '"' || c == '\\' {
			append_raw_byte(dst, '\\') or_return
		}
		append_raw_byte(dst, c) or_return
	}
	return append_raw_byte(dst, '"')
}

// append_rfc5322_date writes the current UTC date in RFC 5322 form.
@(private)
append_rfc5322_date :: proc(dst: ^[dynamic]u8) -> Error {
	stamp := time.unix(time.time_to_unix(time.now()), 0)
	year, month, day := time.date(stamp)
	hour, min, second := time.clock(stamp)
	wd := time.weekday(stamp)
	weekdays := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
	months := [13]string{"", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
		"Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	append_raw_string(dst, weekdays[int(wd)]) or_return
	append_raw_string(dst, ", ") or_return
	append_two_digits(dst, day) or_return
	append_raw_byte(dst, ' ') or_return
	append_raw_string(dst, months[int(month)]) or_return
	append_raw_byte(dst, ' ') or_return
	append_u64_dec(dst, u64(max(year, 0))) or_return
	append_raw_byte(dst, ' ') or_return
	append_two_digits(dst, hour) or_return
	append_raw_byte(dst, ':') or_return
	append_two_digits(dst, min) or_return
	append_raw_byte(dst, ':') or_return
	append_two_digits(dst, second) or_return
	return append_raw_string(dst, " +0000\r\n")
}

@(private)
append_message_id :: proc(dst: ^[dynamic]u8) -> Error {
	append_raw_byte(dst, '<') or_return
	append_u64_dec(dst, u64(time.time_to_unix_nano(time.now()))) or_return
	append_raw_byte(dst, '.') or_return
	append_u64_dec(dst, next_seq()) or_return
	return append_raw_string(dst, "@onaz.smtp>\r\n")
}

@(private)
append_hex_u64 :: proc(buf: []u8, pos: int, value: u64) -> int {
	digits := "0123456789abcdef"
	p := pos
	v := value
	tmp: [16]u8
	n := 0
	if v == 0 {
		tmp[0] = '0'
		n = 1
	} else {
		for v > 0 {
			tmp[n] = digits[v & 15]
			v >>= 4
			n += 1
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		if p < len(buf) {
			buf[p] = tmp[i]
			p += 1
		}
	}
	return p
}

@(private)
make_boundary :: proc(buf: []u8, tag: string) -> string {
	prefix := "=_onaz_"
	need := len(prefix) + len(tag) + 1 + 16 + 1 + 16
	if len(buf) < need {
		return ""
	}
	pos := 0
	for i in 0 ..< len(prefix) {
		buf[pos] = prefix[i]
		pos += 1
	}
	for i in 0 ..< len(tag) {
		buf[pos] = tag[i]
		pos += 1
	}
	pos = append_hex_u64(buf, pos, u64(time.time_to_unix_nano(time.now())))
	buf[pos] = '_'
	pos += 1
	pos = append_hex_u64(buf, pos, next_seq())
	return string(buf[:pos])
}

// append_normalized_body writes body with canonical CRLF endings and ensures
// a non-empty body ends with CRLF.
@(private)
append_normalized_body :: proc(dst: ^[dynamic]u8, body: string) -> Error {
	i := 0
	for i < len(body) {
		c := body[i]
		if c == '\r' {
			append_raw_string(dst, "\r\n") or_return
			if i + 1 < len(body) && body[i + 1] == '\n' {
				i += 2
			} else {
				i += 1
			}
			continue
		}
		if c == '\n' {
			append_raw_string(dst, "\r\n") or_return
			i += 1
			continue
		}
		j := i
		for j < len(body) && body[j] != '\r' && body[j] != '\n' {
			j += 1
		}
		append_raw_string(dst, body[i:j]) or_return
		i = j
	}
	if len(body) == 0 {
		return .None
	}
	d := dst^
	if len(d) >= 2 && d[len(d) - 2] == '\r' && d[len(d) - 1] == '\n' {
		return .None
	}
	return append_raw_string(dst, "\r\n")
}

@(private)
validate_mime :: proc(msg: Message) -> Error {
	validate_address(msg.from) or_return
	total := 0
	lists := [3][]string{msg.to, msg.cc, msg.bcc}
	for list in lists {
		for addr in list {
			validate_address(addr) or_return
			total += 1
		}
	}
	if total == 0 {
		return .Invalid_Argument
	}
	if len(msg.reply_to) > 0 {
		validate_address(msg.reply_to) or_return
	}
	if has_crlf(msg.subject) {
		return .Header_Injection
	}
	for h in msg.headers {
		if has_crlf(h.name) || has_crlf(h.value) {
			return .Header_Injection
		}
		if len(h.name) == 0 {
			return .Invalid_Argument
		}
		for i in 0 ..< len(h.name) {
			c := h.name[i]
			if c <= 0x20 || c >= 0x7F || c == ':' {
				return .Invalid_Argument
			}
		}
	}
	for a in msg.attachments {
		if has_crlf(a.filename) || has_crlf(a.content_type) || has_crlf(a.inline_cid) {
			return .Header_Injection
		}
	}
	return .None
}

@(private)
append_headers :: proc(dst: ^[dynamic]u8, msg: Message) -> Error {
	append_raw_string(dst, "From: ") or_return
	append_address(dst, msg.from) or_return
	append_raw_string(dst, "\r\n") or_return
	if len(msg.to) > 0 {
		append_raw_string(dst, "To: ") or_return
		append_address_list(dst, msg.to) or_return
		append_raw_string(dst, "\r\n") or_return
	}
	if len(msg.cc) > 0 {
		append_raw_string(dst, "Cc: ") or_return
		append_address_list(dst, msg.cc) or_return
		append_raw_string(dst, "\r\n") or_return
	}
	if len(msg.reply_to) > 0 {
		append_raw_string(dst, "Reply-To: ") or_return
		append_address(dst, msg.reply_to) or_return
		append_raw_string(dst, "\r\n") or_return
	}
	append_raw_string(dst, "Subject: ") or_return
	append_subject(dst, msg.subject) or_return
	append_raw_string(dst, "\r\nDate: ") or_return
	append_rfc5322_date(dst) or_return
	append_raw_string(dst, "Message-ID: ") or_return
	append_message_id(dst) or_return
	append_raw_string(dst, "MIME-Version: 1.0\r\n") or_return
	for h in msg.headers {
		append_raw_string(dst, h.name) or_return
		append_raw_string(dst, ": ") or_return
		append_raw_string(dst, h.value) or_return
		append_raw_string(dst, "\r\n") or_return
	}
	return .None
}

@(private)
append_alternative_parts :: proc(dst: ^[dynamic]u8, msg: Message, boundary: string) -> Error {
	append_raw_string(dst, "--") or_return
	append_raw_string(dst, boundary) or_return
	append_raw_string(dst, "\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n") or_return
	append_normalized_body(dst, msg.text_body) or_return
	append_raw_string(dst, "--") or_return
	append_raw_string(dst, boundary) or_return
	append_raw_string(dst, "\r\nContent-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n") or_return
	append_normalized_body(dst, msg.html_body) or_return
	append_raw_string(dst, "--") or_return
	append_raw_string(dst, boundary) or_return
	return append_raw_string(dst, "--\r\n")
}

@(private)
append_attachment_part :: proc(dst: ^[dynamic]u8, a: Attachment) -> Error {
	ct := a.content_type
	if len(ct) == 0 {
		ct = "application/octet-stream"
	}
	append_raw_string(dst, "Content-Type: ") or_return
	append_raw_string(dst, ct) or_return
	append_raw_string(dst, "\r\nContent-Transfer-Encoding: base64\r\n") or_return
	disp := "attachment"
	if len(a.inline_cid) > 0 {
		disp = "inline"
	}
	append_raw_string(dst, "Content-Disposition: ") or_return
	append_raw_string(dst, disp) or_return
	append_raw_string(dst, "; filename=") or_return
	append_filename_param(dst, a.filename) or_return
	append_raw_string(dst, "\r\n") or_return
	if len(a.inline_cid) > 0 {
		append_raw_string(dst, "Content-ID: <") or_return
		append_raw_string(dst, a.inline_cid) or_return
		append_raw_string(dst, ">\r\n") or_return
	}
	append_raw_string(dst, "\r\n") or_return
	return append_base64_wrapped(dst, a.data)
}

@(private)
open_boundary :: proc(dst: ^[dynamic]u8, boundary: string) -> Error {
	append_raw_string(dst, "--") or_return
	append_raw_string(dst, boundary) or_return
	return append_raw_string(dst, "\r\n")
}

@(private)
append_single_body_headers :: proc(dst: ^[dynamic]u8, html: bool) -> Error {
	if html {
		return append_raw_string(dst, "Content-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n")
	}
	return append_raw_string(dst, "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n")
}

@(private)
append_mixed_body :: proc(dst: ^[dynamic]u8, msg: Message, outer: string, alt_buf: []u8) -> Error {
	has_text := len(msg.text_body) > 0
	has_html := len(msg.html_body) > 0
	if has_text || has_html {
		open_boundary(dst, outer) or_return
		if has_text && has_html {
			alt := make_boundary(alt_buf, "alt_")
			if len(alt) == 0 {
				return .Invalid_Argument
			}
			append_raw_string(dst, "Content-Type: multipart/alternative; boundary=\"") or_return
			append_raw_string(dst, alt) or_return
			append_raw_string(dst, "\"\r\n\r\n") or_return
			append_alternative_parts(dst, msg, alt) or_return
		} else if has_html {
			append_single_body_headers(dst, true) or_return
			append_normalized_body(dst, msg.html_body) or_return
		} else {
			append_single_body_headers(dst, false) or_return
			append_normalized_body(dst, msg.text_body) or_return
		}
	}
	for a in msg.attachments {
		open_boundary(dst, outer) or_return
		append_attachment_part(dst, a) or_return
	}
	append_raw_string(dst, "--") or_return
	append_raw_string(dst, outer) or_return
	return append_raw_string(dst, "--\r\n")
}

// build_mime appends an RFC 5322 MIME message to dst. Non-ASCII subjects use
// UTF-8 B encoded-words, bodies use CRLF, and attachments use wrapped Base64.
@(require_results)
build_mime :: proc(msg: Message, dst: ^[dynamic]u8, boundary := "") -> Error {
	if dst == nil {
		return .Invalid_Argument
	}
	validate_mime(msg) or_return
	if has_crlf(boundary) {
		return .Header_Injection
	}
	boundary_buf: [64]u8
	alt_boundary_buf: [64]u8
	outer := boundary
	if len(outer) == 0 {
		outer = make_boundary(boundary_buf[:], "")
		if len(outer) == 0 {
			return .Invalid_Argument
		}
	}
	has_atts := len(msg.attachments) > 0
	has_text := len(msg.text_body) > 0
	has_html := len(msg.html_body) > 0
	both := has_text && has_html
	append_headers(dst, msg) or_return
	if has_atts {
		append_raw_string(dst, "Content-Type: multipart/mixed; boundary=\"") or_return
		append_raw_string(dst, outer) or_return
		append_raw_string(dst, "\"\r\n\r\n") or_return
		return append_mixed_body(dst, msg, outer, alt_boundary_buf[:])
	}
	if both {
		append_raw_string(dst, "Content-Type: multipart/alternative; boundary=\"") or_return
		append_raw_string(dst, outer) or_return
		append_raw_string(dst, "\"\r\n\r\n") or_return
		return append_alternative_parts(dst, msg, outer)
	}
	append_single_body_headers(dst, has_html) or_return
	if has_html {
		return append_normalized_body(dst, msg.html_body)
	}
	return append_normalized_body(dst, msg.text_body)
}
