package applog

// Structured log fields (D2): key=value pairs appended to a text
// line, or extra members of a JSON-lines object. Fields are added
// through write_fields and its *_fields wrappers (core:log's
// Logger_Proc has no field channel, so fielded calls name the
// state explicitly). Rendering is zero-allocation: values go
// straight into the fixed stack line buffer. A field with an
// empty key is skipped in both formats; a key with spaces, '=',
// quotes or controls is skipped in text only (JSON escapes it).

import "core:log"
import "core:strconv"
import "core:time"
import "core:unicode/utf8"

// Field_Value is one structured field value.
Field_Value :: union {
	string,
	i64,
	u64,
	f64,
	bool,
}

// Field is one key=value pair attached to a log line.
Field :: struct {
	key:   string,
	value: Field_Value,
}

field_str :: proc(key: string, value: string) -> Field {
	return Field{key = key, value = value}
}

field_i64 :: proc(key: string, value: i64) -> Field {
	return Field{key = key, value = value}
}

field_u64 :: proc(key: string, value: u64) -> Field {
	return Field{key = key, value = value}
}

field_f64 :: proc(key: string, value: f64) -> Field {
	return Field{key = key, value = value}
}

field_bool :: proc(key: string, value: bool) -> Field {
	return Field{key = key, value = value}
}

// write_fields logs text at level with structured fields, in the
// state's configured format(s). It honours the lowest level from
// install (the context.logger path filters in core:log before
// logger_proc; this direct path filters here). The component is
// derived from location like every other line.
write_fields :: proc(state: ^Data, level: log.Level, text: string, fields: []Field, location := #caller_location) {
	emit(state, level, text, fields, component_of(location.file_path))
}

debug_fields :: proc(state: ^Data, text: string, fields: []Field, location := #caller_location) {
	write_fields(state, .Debug, text, fields, location)
}

info_fields :: proc(state: ^Data, text: string, fields: []Field, location := #caller_location) {
	write_fields(state, .Info, text, fields, location)
}

warn_fields :: proc(state: ^Data, text: string, fields: []Field, location := #caller_location) {
	write_fields(state, .Warning, text, fields, location)
}

error_fields :: proc(state: ^Data, text: string, fields: []Field, location := #caller_location) {
	write_fields(state, .Error, text, fields, location)
}

// valid_text_key reports whether key may appear bare before '='
// in a text line.
valid_text_key :: proc(key: string) -> bool {
	if len(key) == 0 {
		return false
	}
	for i in 0 ..< len(key) {
		c := key[i]
		if c <= 0x20 || c == 0x7f || c == '=' || c == '"' || c == '\\' {
			return false
		}
	}
	return true
}

hex_digit :: proc(nibble: byte) -> byte {
	if nibble < 10 {
		return 48 + nibble
	}
	return 87 + nibble
}

// put_hex_escape writes \u00XX for a byte below 0x20.
put_hex_escape :: proc(line: ^Line_Buf, c: byte) {
	put_byte(line, '\\')
	put_byte(line, 'u')
	put_byte(line, '0')
	put_byte(line, '0')
	put_byte(line, hex_digit(c >> 4))
	put_byte(line, hex_digit(c & 0x0f))
}

// put_json_string writes text as a quoted, escaped JSON string.
// Valid multi-byte UTF-8 passes through; an invalid byte becomes
// \u00XX so the line stays valid JSON.
put_json_string :: proc(line: ^Line_Buf, text: string) {
	put_byte(line, '"')
	at := 0
	for at < len(text) {
		c := text[at]
		switch c {
		case '"', '\\':
			put_byte(line, '\\')
			put_byte(line, c)
			at += 1
		case '\n':
			put_text(line, "\\n")
			at += 1
		case '\r':
			put_text(line, "\\r")
			at += 1
		case '\t':
			put_text(line, "\\t")
			at += 1
		case '\b':
			put_text(line, "\\b")
			at += 1
		case '\f':
			put_text(line, "\\f")
			at += 1
		case:
			if c < 0x20 {
				put_hex_escape(line, c)
				at += 1
			} else if c < 0x80 {
				put_byte(line, c)
				at += 1
			} else {
				r, size := utf8.decode_rune_in_string(text[at:])
				if r == utf8.RUNE_ERROR && size <= 1 {
					put_hex_escape(line, c)
					at += 1
				} else {
					for i in at ..< at + size {
						put_byte(line, text[i])
					}
					at += size
				}
			}
		}
	}
	put_byte(line, '"')
}

f64_is_finite :: proc(value: f64) -> bool {
	bits := transmute(u64)value
	return (bits >> 52) & 0x7ff != 0x7ff
}

// put_f64 writes a shortest-round-trip decimal, or "null" for
// non-finite / unformattable values (JSON has no NaN/Inf).
put_f64 :: proc(line: ^Line_Buf, value: f64) {
	if !f64_is_finite(value) {
		put_text(line, "null")
		return
	}
	buf: [40]byte
	text, ok := strconv.write_float(buf[:], value, 'g', -1, 64, {})
	if !ok {
		put_text(line, "null")
		return
	}
	put_text(line, text)
}

// put_field_value_json writes value as a JSON token.
put_field_value_json :: proc(line: ^Line_Buf, value: Field_Value) {
	switch v in value {
	case string:
		put_json_string(line, v)
	case i64:
		put_i64(line, v)
	case u64:
		put_u64_pad(line, v, 1)
	case f64:
		put_f64(line, v)
	case bool:
		put_text(line, v ? "true" : "false")
	}
}

text_value_needs_quotes :: proc(text: string) -> bool {
	for i in 0 ..< len(text) {
		c := text[i]
		if c <= 0x20 || c == 0x7f || c == '"' || c == '\\' || c == '=' {
			return true
		}
	}
	return false
}

// put_field_value_text writes value as key=value text: bare when
// safe, otherwise double-quoted with escapes, so the pair stays
// one whitespace-delimited token on one physical line.
put_field_value_text :: proc(line: ^Line_Buf, value: Field_Value) {
	switch v in value {
	case string:
		if !text_value_needs_quotes(v) {
			put_text(line, v)
			return
		}
		put_byte(line, '"')
		for i in 0 ..< len(v) {
			c := v[i]
			switch c {
			case '"', '\\':
				put_byte(line, '\\')
				put_byte(line, c)
			case '\n':
				put_text(line, "\\n")
			case '\r':
				put_text(line, "\\r")
			case '\t':
				put_text(line, "\\t")
			case:
				if c < 0x20 || c == 0x7f {
					put_hex_escape(line, c)
				} else {
					put_byte(line, c)
				}
			}
		}
		put_byte(line, '"')
	case i64:
		put_i64(line, v)
	case u64:
		put_u64_pad(line, v, 1)
	case f64:
		put_f64(line, v)
	case bool:
		put_text(line, v ? "true" : "false")
	}
}

// put_fields_text appends " key=value" per usable field.
put_fields_text :: proc(line: ^Line_Buf, fields: []Field) {
	for field in fields {
		if !valid_text_key(field.key) {
			continue
		}
		put_byte(line, ' ')
		put_text(line, field.key)
		put_byte(line, '=')
		put_field_value_text(line, field.value)
	}
}

// put_fields_json appends ,"key":value per field with a key.
put_fields_json :: proc(line: ^Line_Buf, fields: []Field) {
	for field in fields {
		if len(field.key) == 0 {
			continue
		}
		put_text(line, ",")
		put_json_string(line, field.key)
		put_byte(line, ':')
		put_field_value_json(line, field.value)
	}
}

// begin_json_line writes the fixed JSON-lines members up to and
// including the opening quote of "message".
begin_json_line :: proc(line: ^Line_Buf, state: ^Data, level_text: string, component: string) {
	put_text(line, "{\"ts\":\"")
	put_timestamp(line, time.now())
	put_text(line, "\",\"level\":")
	put_json_string(line, level_text)
	put_text(line, ",\"process\":")
	put_json_string(line, state_label(state))
	put_text(line, ",\"pid\":")
	put_i64(line, i64(state.pid))
	put_text(line, ",\"component\":")
	put_json_string(line, component)
	put_text(line, ",\"message\":\"")
}

// put_json_message writes the message body (the opening quote is
// already out) with JSON escapes but no surrounding quotes.
put_json_message :: proc(line: ^Line_Buf, text: string) {
	at := 0
	for at < len(text) {
		c := text[at]
		switch c {
		case '"', '\\':
			put_byte(line, '\\')
			put_byte(line, c)
			at += 1
		case '\n':
			put_text(line, "\\n")
			at += 1
		case '\r':
			put_text(line, "\\r")
			at += 1
		case '\t':
			put_text(line, "\\t")
			at += 1
		case:
			if c < 0x20 {
				put_hex_escape(line, c)
				at += 1
			} else if c < 0x80 {
				put_byte(line, c)
				at += 1
			} else {
				r, size := utf8.decode_rune_in_string(text[at:])
				if r == utf8.RUNE_ERROR && size <= 1 {
					put_hex_escape(line, c)
					at += 1
				} else {
					for i in at ..< at + size {
						put_byte(line, text[i])
					}
					at += size
				}
			}
		}
	}
}

// finish_json_line closes the message string, appends fields,
// then the closing brace and newline.
finish_json_line :: proc(line: ^Line_Buf, fields: []Field) {
	put_byte(line, '"')
	put_fields_json(line, fields)
	put_byte(line, '}')
	finish_line(line)
}
