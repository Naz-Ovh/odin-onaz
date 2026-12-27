package access_log

import "core:time"

// The log line is made in one caller-owned buffer. These helpers format values and escape them so
// no record value can add a field, a line or invalid UTF-8.

@(private)
LOG_FIELD_COUNT :: 12

@(private)
LOG_TIME_LEN :: 24

@(private)
LOG_CUT_MARK :: "..."

@(private)
LOG_FIELD_KEYS := [LOG_FIELD_COUNT]string{
	"time",
	"method",
	"path",
	"query",
	"status",
	"bytes",
	"duration",
	"address",
	"user_agent",
	"referer",
	"request_id",
	"route",
}

@(private)
LOG_DIGITS_HEX := "0123456789abcdef"

@(private)
Log_Out :: struct {
	buf:      []u8, // Destination slice starting at the line start.
	len:      int,
	limit:    int, // Most content bytes the line may use; the newline is kept outside.
	overflow: bool,
}

@(private)
log_out_put_bytes :: #force_inline proc(out: ^Log_Out, s: []u8) {
	if out.overflow || len(s) == 0 {
		return
	}
	if len(s) > out.limit - out.len {
		out.overflow = true
		return
	}
	copy(out.buf[out.len:], s)
	out.len += len(s)
}

@(private)
log_out_put_string :: #force_inline proc(out: ^Log_Out, s: string) {
	log_out_put_bytes(out, transmute([]u8)s)
}

@(private)
log_out_put_byte :: #force_inline proc(out: ^Log_Out, c: u8) {
	if out.overflow {
		return
	}
	if out.len >= out.limit {
		out.overflow = true
		return
	}
	out.buf[out.len] = c
	out.len += 1
}

@(private)
log_out_put_u64 :: proc(out: ^Log_Out, value: u64) {
	if out.overflow {
		return
	}
	d := log_u64_len(value)
	if d > out.limit - out.len {
		out.overflow = true
		return
	}
	at := out.len + d
	v := value
	for at > out.len {
		at -= 1
		out.buf[at] = u8('0' + v % 10)
		v /= 10
	}
	out.len += d
}

@(private)
log_out_put_i64 :: proc(out: ^Log_Out, value: i64) {
	if out.overflow {
		return
	}
	if value >= 0 {
		log_out_put_u64(out, u64(value))
		return
	}
	log_out_put_byte(out, '-')
	u := u64(-(value + 1)) + 1
	log_out_put_u64(out, u)
}

@(private)
log_out_put_hex_escape :: proc(out: ^Log_Out, c: u8) {
	tmp: [6]u8 = {'\\', 'u', '0', '0', LOG_DIGITS_HEX[c >> 4], LOG_DIGITS_HEX[c & 0x0f]}
	log_out_put_bytes(out, tmp[:])
}

@(private)
log_ascii_escape_len :: #force_inline proc(c: u8) -> int {
	switch c {
	case '"', '\\', '\n', '\r', '\t', '\b', '\f':
		return 2
	case:
		return 6
	}
}

@(private)
log_out_put_ascii_escape :: proc(out: ^Log_Out, c: u8) {
	switch c {
	case '"', '\\':
		log_out_put_byte(out, '\\')
		log_out_put_byte(out, c)
	case '\n':
		log_out_put_string(out, "\\n")
	case '\r':
		log_out_put_string(out, "\\r")
	case '\t':
		log_out_put_string(out, "\\t")
	case '\b':
		log_out_put_string(out, "\\b")
	case '\f':
		log_out_put_string(out, "\\f")
	case:
		log_out_put_hex_escape(out, c)
	}
}

@(private)
log_utf8_len :: proc(s: string, pos: int) -> int {
	n := len(s)
	c := s[pos]
	if c < 0x80 {
		return 1
	}
	cont :: proc(b: u8) -> bool {
		return b & 0xc0 == 0x80
	}
	switch {
	case c >= 0xc2 && c <= 0xdf:
		if pos + 1 < n && cont(s[pos + 1]) {
			return 2
		}
	case c == 0xe0:
		if pos + 2 < n && s[pos + 1] >= 0xa0 && s[pos + 1] <= 0xbf && cont(s[pos + 2]) {
			return 3
		}
	case c >= 0xe1 && c <= 0xec, c >= 0xee && c <= 0xef:
		if pos + 2 < n && cont(s[pos + 1]) && cont(s[pos + 2]) {
			return 3
		}
	case c == 0xed:
		if pos + 2 < n && s[pos + 1] >= 0x80 && s[pos + 1] <= 0x9f && cont(s[pos + 2]) {
			return 3
		}
	case c == 0xf0:
		if pos + 3 < n && s[pos + 1] >= 0x90 && s[pos + 1] <= 0xbf && cont(s[pos + 2]) && cont(s[pos + 3]) {
			return 4
		}
	case c >= 0xf1 && c <= 0xf3:
		if pos + 3 < n && cont(s[pos + 1]) && cont(s[pos + 2]) && cont(s[pos + 3]) {
			return 4
		}
	case c == 0xf4:
		if pos + 3 < n && s[pos + 1] >= 0x80 && s[pos + 1] <= 0x8f && cont(s[pos + 2]) && cont(s[pos + 3]) {
			return 4
		}
	}
	return 0
}

// log_write_escaped writes s with the JSON string escapes, without the surrounding quotes.
@(private)
log_write_escaped :: proc(out: ^Log_Out, s: string) {
	i := 0
	for i < len(s) && !out.overflow {
		j := i
		for j < len(s) {
			c := s[j]
			if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' {
				j += 1
				continue
			}
			if c >= 0x80 {
				ul := log_utf8_len(s, j)
				if ul > 0 {
					j += ul
					continue
				}
			}
			break
		}
		if j > i {
			log_out_put_bytes(out, transmute([]u8)s[i:j])
			i = j
			if out.overflow {
				return
			}
		}
		if i >= len(s) {
			return
		}
		c := s[i]
		if c >= 0x80 {
			ul := log_utf8_len(s, i)
			if ul > 0 {
				log_out_put_bytes(out, transmute([]u8)s[i:i + ul])
				i += ul
				continue
			}
			log_out_put_hex_escape(out, c)
			i += 1
			continue
		}
		if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' {
			log_out_put_byte(out, c)
			i += 1
			continue
		}
		log_out_put_ascii_escape(out, c)
		i += 1
	}
}

// log_escaped_len returns the exact byte count log_write_escaped would write.
@(private)
log_escaped_len :: proc(s: string) -> int {
	total := 0
	i := 0
	for i < len(s) {
		c := s[i]
		if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' {
			total += 1
			i += 1
			continue
		}
		if c >= 0x80 {
			ul := log_utf8_len(s, i)
			if ul > 0 {
				total += ul
				i += ul
				continue
			}
			total += 6
			i += 1
			continue
		}
		if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' {
			total += 1
		} else {
			total += log_ascii_escape_len(c)
		}
		i += 1
	}
	return total
}

// log_text_scan tells whether a text value needs quotes and gives its escaped length.
@(private)
log_text_scan :: proc(s: string) -> (quoted: bool, escaped_len: int) {
	needs := false
	total := 0
	i := 0
	for i < len(s) {
		c := s[i]
		if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' && c != '=' {
			total += 1
			i += 1
			continue
		}
		if c >= 0x80 {
			ul := log_utf8_len(s, i)
			if ul > 0 {
				total += ul
				i += ul
				continue
			}
			needs = true
			total += 6
			i += 1
			continue
		}
		needs = true
		if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' && c != '=' {
			total += 1
		} else {
			total += log_ascii_escape_len(c)
		}
		i += 1
	}
	if !needs {
		return false, len(s)
	}
	return true, total
}

// log_write_escaped_capped writes at most content_limit escaped bytes.
@(private)
log_write_escaped_capped :: proc(out: ^Log_Out, s: string, content_limit: int) {
	written := 0
	i := 0
	for i < len(s) && written < content_limit && !out.overflow {
		c := s[i]
		if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' {
			room := content_limit - written
			j := i
			for j < len(s) && j - i < room {
				cj := s[j]
				if cj < 0x20 || cj >= 0x7f || cj == '"' || cj == '\\' {
					break
				}
				j += 1
			}
			if j > i {
				log_out_put_bytes(out, transmute([]u8)s[i:j])
				written += j - i
				i = j
				continue
			}
		}
		if c >= 0x80 {
			ul := log_utf8_len(s, i)
			if ul > 0 {
				if written + ul > content_limit {
					return
				}
				log_out_put_bytes(out, transmute([]u8)s[i:i + ul])
				written += ul
				i += ul
				continue
			}
			if written + 6 > content_limit {
				return
			}
			log_out_put_hex_escape(out, c)
			written += 6
			i += 1
			continue
		}
		el := log_ascii_escape_len(c)
		if written + el > content_limit {
			return
		}
		log_out_put_ascii_escape(out, c)
		written += el
		i += 1
	}
}

// log_write_bare_capped writes a known-safe text value cut at a UTF-8 boundary.
@(private)
log_write_bare_capped :: proc(out: ^Log_Out, s: string, content_limit: int) {
	written := 0
	i := 0
	for i < len(s) && written < content_limit && !out.overflow {
		c := s[i]
		if c < 0x80 {
			room := content_limit - written
			j := i
			for j < len(s) && j - i < room && s[j] < 0x80 {
				j += 1
			}
			if j > i {
				log_out_put_bytes(out, transmute([]u8)s[i:j])
				written += j - i
				i = j
				continue
			}
		}
		ul := log_utf8_len(s, i)
		if ul <= 0 {
			ul = 1
		}
		if written + ul > content_limit {
			return
		}
		log_out_put_bytes(out, transmute([]u8)s[i:i + ul])
		written += ul
		i += ul
	}
}

@(private)
log_digit2 :: #force_inline proc(dst: []u8, off: int, v: int) {
	dst[off] = u8('0' + v / 10)
	dst[off + 1] = u8('0' + v % 10)
}

@(private)
log_time_update_cache :: proc(b: ^Log_Buffer, sec: i64) {
	b.time_text[19] = '.'
	b.time_text[23] = 'Z'
	dt, ok := time.time_to_datetime(time.unix(sec, 0))
	if !ok || dt.year < 0 || dt.year > 9999 {
		copy(b.time_text[:19], "1970-01-01T00:00:00")
		return
	}
	year := int(dt.year)
	b.time_text[0] = u8('0' + (year / 1000) % 10)
	b.time_text[1] = u8('0' + (year / 100) % 10)
	b.time_text[2] = u8('0' + (year / 10) % 10)
	b.time_text[3] = u8('0' + year % 10)
	b.time_text[4] = '-'
	log_digit2(b.time_text[:], 5, int(dt.month))
	b.time_text[7] = '-'
	log_digit2(b.time_text[:], 8, int(dt.day))
	b.time_text[10] = 'T'
	log_digit2(b.time_text[:], 11, int(dt.hour))
	b.time_text[13] = ':'
	log_digit2(b.time_text[:], 14, int(dt.minute))
	b.time_text[16] = ':'
	log_digit2(b.time_text[:], 17, int(dt.second))
}

// log_write_time_value writes the RFC 3339 UTC time with milliseconds, reusing the cached second.
@(private)
log_write_time_value :: proc(out: ^Log_Out, b: ^Log_Buffer, time_unix_ns: i64) {
	sec := time_unix_ns / 1_000_000_000
	rem := time_unix_ns % 1_000_000_000
	if rem < 0 {
		rem += 1_000_000_000
		sec -= 1
	}
	if !b.has_time || b.time_sec != sec {
		b.time_sec = sec
		b.has_time = true
		log_time_update_cache(b, sec)
	}
	ms := int(rem / 1_000_000)
	b.time_text[20] = u8('0' + ms / 100)
	b.time_text[21] = u8('0' + (ms / 10) % 10)
	b.time_text[22] = u8('0' + ms % 10)
	log_out_put_bytes(out, b.time_text[:])
}

