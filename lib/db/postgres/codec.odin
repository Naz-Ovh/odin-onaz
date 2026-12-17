// PostgreSQL binary and text value codecs, OIDs and DataRow field iterator.
package postgres

import "core:encoding/endian"
import "core:strconv"

// Common PostgreSQL type OIDs.
OID_BOOL      :: u32(16)
OID_BYTEA     :: u32(17)
OID_CHAR      :: u32(18)
OID_NAME      :: u32(19)
OID_INT8      :: u32(20)
OID_INT2      :: u32(21)
OID_INT4      :: u32(23)
OID_TEXT      :: u32(25)
OID_OID       :: u32(26)
OID_FLOAT4    :: u32(700)
OID_FLOAT8    :: u32(701)
OID_UNKNOWN   :: u32(705)
OID_VARCHAR   :: u32(1043)
OID_BPCHAR    :: u32(1042)
OID_DATE      :: u32(1082)
OID_TIMESTAMP :: u32(1114)
OID_TIMESTAMPTZ :: u32(1184)
OID_NUMERIC   :: u32(1700)
OID_UUID      :: u32(2950)
OID_JSONB     :: u32(3802)

PG_EPOCH_DAYS :: i64(10957) // Days from 1970-01-01 to PostgreSQL 2000-01-01.
DAY_US :: i64(86_400_000_000)

// decode_bool decodes a bool in binary or text format.
@(require_results)
decode_bool :: proc(data: []byte, format := Format_Code.Binary) -> (v: bool, ok: bool) {
	if format == .Binary {
		if len(data) != 1 || data[0] > 1 {
			return false, false
		}
		return data[0] == 1, true
	}
	switch string(data) {
	case "t", "true", "TRUE", "1", "y", "yes", "on":
		return true, true
	case "f", "false", "FALSE", "0", "n", "no", "off":
		return false, true
	}
	return false, false
}

@(require_results)
decode_i16 :: proc(data: []byte, format := Format_Code.Binary) -> (v: i16, ok: bool) {
	if format == .Binary {
		raw, rok := endian.get_i16(data, .Big)
		return raw, rok && len(data) == 2
	}
	n, nok := strconv.parse_i64_of_base(string(data), 10)
	if !nok || n < i64(min(i16)) || n > i64(max(i16)) {
		return 0, false
	}
	return i16(n), true
}

@(require_results)
decode_i32 :: proc(data: []byte, format := Format_Code.Binary) -> (v: i32, ok: bool) {
	if format == .Binary {
		raw, rok := endian.get_i32(data, .Big)
		return raw, rok && len(data) == 4
	}
	n, nok := strconv.parse_i64_of_base(string(data), 10)
	if !nok || n < i64(min(i32)) || n > i64(max(i32)) {
		return 0, false
	}
	return i32(n), true
}

@(require_results)
decode_i64 :: proc(data: []byte, format := Format_Code.Binary) -> (v: i64, ok: bool) {
	if format == .Binary {
		raw, rok := endian.get_i64(data, .Big)
		return raw, rok && len(data) == 8
	}
	return strconv.parse_i64_of_base(string(data), 10)
}

@(require_results)
decode_f32 :: proc(data: []byte, format := Format_Code.Binary) -> (v: f32, ok: bool) {
	if format == .Binary {
		raw, rok := endian.get_f32(data, .Big)
		return raw, rok && len(data) == 4
	}
	f, fok := strconv.parse_f64(string(data))
	if !fok {
		return 0, false
	}
	return f32(f), true
}

@(require_results)
decode_f64 :: proc(data: []byte, format := Format_Code.Binary) -> (v: f64, ok: bool) {
	if format == .Binary {
		raw, rok := endian.get_f64(data, .Big)
		return raw, rok && len(data) == 8
	}
	return strconv.parse_f64(string(data))
}

@(require_results)
decode_uuid :: proc(data: []byte, format := Format_Code.Binary) -> (v: [16]u8, ok: bool) {
	if format == .Binary {
		if len(data) != 16 {
			return v, false
		}
		copy(v[:], data)
		return v, true
	}
	if len(data) != 36 {
		return v, false
	}
	j := 0
	for i := 0; i < 36; {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if data[i] != '-' {
				return v, false
			}
			i += 1
			continue
		}
		hi, hok := _hex_digit(data[i])
		lo, lok := _hex_digit(data[i + 1])
		if !hok || !lok || j >= 16 {
			return v, false
		}
		v[j] = (hi << 4) | lo
		j += 1
		i += 2
	}
	return v, j == 16
}

@(require_results)
decode_text :: proc(data: []byte, format := Format_Code.Binary) -> (s: string, ok: bool) {
	_ = format
	return string(data), true
}

@(require_results)
decode_bytea :: proc(data: []byte, format := Format_Code.Binary, dst: []byte = nil) -> (out: []byte, ok: bool) {
	if format == .Binary {
		return data, true
	}
	if len(data) < 2 || data[0] != '\\' || (data[1] != 'x' && data[1] != 'X') {
		return nil, false
	}
	hex := data[2:]
	if len(hex) % 2 != 0 || len(dst) < len(hex) / 2 {
		return nil, false
	}
	for i := 0; i < len(hex); i += 2 {
		hi, hok := _hex_digit(hex[i])
		lo, lok := _hex_digit(hex[i + 1])
		if !hok || !lok {
			return nil, false
		}
		dst[i / 2] = (hi << 4) | lo
	}
	return dst[:len(hex) / 2], true
}

@(require_results)
decode_timestamp_us :: proc(data: []byte, format := Format_Code.Binary) -> (v: i64, ok: bool) {
	if format == .Binary {
		raw, rok := endian.get_i64(data, .Big)
		return raw, rok && len(data) == 8
	}
	return _parse_timestamp_text(string(data))
}

@(require_results)
encode_bool :: proc(dst: []byte, v: bool, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if len(dst) < 1 {
			return 0, .Output_Too_Small
		}
		dst[0] = 1 if v else 0
		return 1, .None
	}
	s := "f" if !v else "t"
	if len(dst) < len(s) {
		return 0, .Output_Too_Small
	}
	copy(dst, s)
	return len(s), .None
}

@(require_results)
encode_i16 :: proc(dst: []byte, v: i16, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if !endian.put_i16(dst, .Big, v) {
			return 0, .Output_Too_Small
		}
		return 2, .None
	}
	return _encode_int_text(dst, i64(v))
}

@(require_results)
encode_i32 :: proc(dst: []byte, v: i32, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if !endian.put_i32(dst, .Big, v) {
			return 0, .Output_Too_Small
		}
		return 4, .None
	}
	return _encode_int_text(dst, i64(v))
}

@(require_results)
encode_i64 :: proc(dst: []byte, v: i64, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if !endian.put_i64(dst, .Big, v) {
			return 0, .Output_Too_Small
		}
		return 8, .None
	}
	return _encode_int_text(dst, v)
}

@(require_results)
encode_f32 :: proc(dst: []byte, v: f32, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if !endian.put_f32(dst, .Big, v) {
			return 0, .Output_Too_Small
		}
		return 4, .None
	}
	return _encode_float_text(dst, f64(v), 32)
}

@(require_results)
encode_f64 :: proc(dst: []byte, v: f64, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if !endian.put_f64(dst, .Big, v) {
			return 0, .Output_Too_Small
		}
		return 8, .None
	}
	return _encode_float_text(dst, v, 64)
}

@(require_results)
encode_uuid :: proc(dst: []byte, v: [16]u8, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if len(dst) < 16 {
			return 0, .Output_Too_Small
		}
		for b, i in v {
			dst[i] = b
		}
		return 16, .None
	}
	if len(dst) < 36 {
		return 0, .Output_Too_Small
	}
	j := 0
	for i := 0; i < 16; i += 1 {
		if i == 4 || i == 6 || i == 8 || i == 10 {
			dst[j] = '-'
			j += 1
		}
		_hex_put_lower(dst[j:], v[i])
		j += 2
	}
	return 36, .None
}

@(require_results)
encode_text :: proc(dst: []byte, s: string) -> (n: int, err: Error) {
	if len(dst) < len(s) {
		return 0, .Output_Too_Small
	}
	copy(dst, s)
	return len(s), .None
}

@(require_results)
encode_bytea :: proc(dst: []byte, data: []byte, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if len(dst) < len(data) {
			return 0, .Output_Too_Small
		}
		copy(dst, data)
		return len(data), .None
	}
	if len(dst) < 2 + len(data) * 2 {
		return 0, .Output_Too_Small
	}
	dst[0] = '\\'
	dst[1] = 'x'
	for b, i in data {
		_hex_put_lower(dst[2 + i * 2:], b)
	}
	return 2 + len(data) * 2, .None
}

@(require_results)
encode_timestamp_us :: proc(dst: []byte, v: i64, format := Format_Code.Binary) -> (n: int, err: Error) {
	if format == .Binary {
		if !endian.put_i64(dst, .Big, v) {
			return 0, .Output_Too_Small
		}
		return 8, .None
	}
	return _encode_timestamp_text(dst, v)
}

// Field_Iterator walks a borrowed Data_Row field slice.
Field_Iterator :: struct {
	fields: []Field_View,
	index:  int,
}

@(require_results)
field_iter :: proc(fields: []Field_View) -> Field_Iterator {
	return Field_Iterator{fields = fields}
}

field_iter_next :: proc(it: ^Field_Iterator) -> (field: Field_View, ok: bool) {
	if it == nil || it.index >= len(it.fields) {
		return {}, false
	}
	field = it.fields[it.index]
	it.index += 1
	return field, true
}

@(require_results)
event_field_iter :: proc(ev: Event) -> Field_Iterator {
	return field_iter(ev.fields)
}

@(require_results)
event_field :: proc(ev: Event, index: int) -> (Field_View, bool) {
	if index < 0 || index >= len(ev.fields) {
		return {}, false
	}
	return ev.fields[index], true
}

@(private)
_hex_digit :: proc(c: u8) -> (v: u8, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

@(private)
_hex_put_lower :: proc(dst: []byte, b: u8) {
	hi := b >> 4
	lo := b & 0x0F
	dst[0] = u8('0' + hi) if hi < 10 else u8('a' + hi - 10)
	dst[1] = u8('0' + lo) if lo < 10 else u8('a' + lo - 10)
}

@(private)
_encode_int_text :: proc(dst: []byte, v: i64) -> (n: int, err: Error) {
	tmp: [32]byte
	s, ok := strconv.write_int(tmp[:], v, 10)
	if !ok {
		return 0, .Output_Too_Small
	}
	if len(dst) < len(s) {
		return 0, .Output_Too_Small
	}
	copy(dst, s)
	return len(s), .None
}

@(private)
_encode_float_text :: proc(dst: []byte, v: f64, bits: int) -> (n: int, err: Error) {
	tmp: [64]byte
	prec := 17 if bits == 64 else 9
	s, ok := strconv.write_float(tmp[:], v, 'g', prec, bits, {})
	if !ok {
		return 0, .Output_Too_Small
	}
	if len(dst) < len(s) {
		return 0, .Output_Too_Small
	}
	copy(dst, s)
	return len(s), .None
}

@(private)
_parse_timestamp_text :: proc(s: string) -> (v: i64, ok: bool) {
	if len(s) < 19 {
		return 0, false
	}
	y, yok := _digits_u64(s, 0, 4)
	mo, mok := _digits_u64(s, 5, 2)
	d, dok := _digits_u64(s, 8, 2)
	h, hok := _digits_u64(s, 11, 2)
	mi, miok := _digits_u64(s, 14, 2)
	se, seok := _digits_u64(s, 17, 2)
	if !yok || !mok || !dok || !hok || !miok || !seok {
		return 0, false
	}
	if s[4] != '-' || s[7] != '-' || (s[10] != ' ' && s[10] != 'T') || s[13] != ':' || s[16] != ':' {
		return 0, false
	}
	if mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || se > 60 {
		return 0, false
	}
	pos := 19
	frac: i64 = 0
	if pos < len(s) && s[pos] == '.' {
		pos += 1
		start := pos
		for pos < len(s) && s[pos] >= '0' && s[pos] <= '9' && pos - start < 6 {
			frac = frac * 10 + i64(s[pos] - '0')
			pos += 1
		}
		if pos - start == 0 || (pos < len(s) && s[pos] >= '0' && s[pos] <= '9') {
			return 0, false
		}
		for k in pos - start ..< 6 {
			_ = k
			frac *= 10
		}
	}
	offset_min: i64 = 0
	if pos < len(s) {
		switch s[pos] {
		case 'Z', 'z':
			pos += 1
		case '+', '-':
			sign: i64 = 1 if s[pos] == '+' else -1
			pos += 1
			if pos + 2 > len(s) {
				return 0, false
			}
			oh, ohok := _digits_u64(s, pos, 2)
			if !ohok || oh > 23 {
				return 0, false
			}
			pos += 2
			om: u64 = 0
			if pos < len(s) && s[pos] == ':' {
				pos += 1
			}
			if pos + 2 <= len(s) && s[pos] >= '0' && s[pos] <= '9' {
				om, mok = _digits_u64(s, pos, 2)
				if !mok || om > 59 {
					return 0, false
				}
				pos += 2
			}
			offset_min = sign * i64(oh * 60 + om)
		case:
			return 0, false
		}
	}
	if pos != len(s) {
		return 0, false
	}
	days := _days_from_civil(i64(y), i64(mo), i64(d))
	secs := ((days - PG_EPOCH_DAYS) * 86400 + i64(h) * 3600 + i64(mi) * 60 + i64(se) - offset_min * 60)
	return secs * 1_000_000 + frac, true
}

@(private)
_digits_u64 :: proc(s: string, start, count: int) -> (v: u64, ok: bool) {
	if start < 0 || count <= 0 || start + count > len(s) {
		return 0, false
	}
	for i in start ..< start + count {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		v = v * 10 + u64(s[i] - '0')
	}
	return v, true
}

@(private)
_days_from_civil :: proc(y, m, d: i64) -> i64 {
	yy := y - 1 if m <= 2 else y
	era := (yy if yy >= 0 else yy - 399) / 400
	yoe := yy - era * 400
	doy := (153 * (m + (-3 if m > 2 else 9)) + 2) / 5 + d - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

@(private)
_civil_from_days :: proc(z: i64) -> (y, m, d: i64) {
	zz := z + 719468
	era := (zz if zz >= 0 else zz - 146096) / 146097
	doe := zz - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	yy := yoe + era * 400
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	d = doy - (153 * mp + 2) / 5 + 1
	m = mp + 3 if mp < 10 else mp - 9
	y = yy + 1 if m <= 2 else yy
	return y, m, d
}

@(private)
_encode_timestamp_text :: proc(dst: []byte, v: i64) -> (n: int, err: Error) {
	total_us := v + PG_EPOCH_DAYS * DAY_US
	days := total_us / DAY_US
	rem := total_us - days * DAY_US
	if rem < 0 {
		days -= 1
		rem += DAY_US
	}
	y, mo, d := _civil_from_days(days)
	secs := rem / 1_000_000
	frac := rem % 1_000_000
	if y < 1 || y > 9999 {
		return 0, .Invalid_Argument
	}
	if len(dst) < 19 {
		return 0, .Output_Too_Small
	}
	_put_2(dst, 0, u8((y / 1000) % 10), u8((y / 100) % 10))
	_put_2(dst, 2, u8((y / 10) % 10), u8(y % 10))
	dst[4] = '-'
	_put_2(dst, 5, u8(mo / 10), u8(mo % 10))
	dst[7] = '-'
	_put_2(dst, 8, u8(d / 10), u8(d % 10))
	dst[10] = ' '
	h := secs / 3600
	mi := (secs % 3600) / 60
	se := secs % 60
	_put_2(dst, 11, u8(h / 10), u8(h % 10))
	dst[13] = ':'
	_put_2(dst, 14, u8(mi / 10), u8(mi % 10))
	dst[16] = ':'
	_put_2(dst, 17, u8(se / 10), u8(se % 10))
	if frac == 0 {
		return 19, .None
	}
	if len(dst) < 26 {
		return 0, .Output_Too_Small
	}
	dst[19] = '.'
	val := frac
	for i := 25; i >= 20; i -= 1 {
		dst[i] = u8('0' + val % 10)
		val /= 10
	}
	return 26, .None
}

@(private)
_put_2 :: proc(dst: []byte, off: int, a, b: u8) {
	dst[off] = u8('0' + a)
	dst[off + 1] = u8('0' + b)
}
