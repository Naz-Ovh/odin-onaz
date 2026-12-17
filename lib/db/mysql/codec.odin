package mysql

// Column_Type is the MySQL protocol field type byte.
Column_Type :: enum u8 {
	Decimal     = 0x00,
	Tiny        = 0x01,
	Short       = 0x02,
	Long        = 0x03,
	Float       = 0x04,
	Double      = 0x05,
	Null        = 0x06,
	Timestamp   = 0x07,
	Longlong    = 0x08,
	Int24       = 0x09,
	Date        = 0x0a,
	Time        = 0x0b,
	Datetime    = 0x0c,
	Year        = 0x0d,
	Newdate     = 0x0e,
	Varchar     = 0x0f,
	Bit         = 0x10,
	Json        = 0xf5,
	Newdecimal  = 0xf6,
	Enum        = 0xf7,
	Set         = 0xf8,
	Tiny_blob   = 0xf9,
	Medium_blob = 0xfa,
	Long_blob   = 0xfb,
	Blob        = 0xfc,
	Var_string  = 0xfd,
	String      = 0xfe,
	Geometry    = 0xff,
}

COLUMN_FLAG_NOT_NULL       :: u16(0x0001)
COLUMN_FLAG_PRI_KEY        :: u16(0x0002)
COLUMN_FLAG_UNIQUE_KEY     :: u16(0x0004)
COLUMN_FLAG_MULTIPLE_KEY   :: u16(0x0008)
COLUMN_FLAG_BLOB           :: u16(0x0010)
COLUMN_FLAG_UNSIGNED       :: u16(0x0020)
COLUMN_FLAG_ZEROFILL       :: u16(0x0040)
COLUMN_FLAG_BINARY         :: u16(0x0080)
COLUMN_FLAG_ENUM           :: u16(0x0100)
COLUMN_FLAG_AUTO_INCREMENT :: u16(0x0200)
COLUMN_FLAG_TIMESTAMP      :: u16(0x0400)
COLUMN_FLAG_SET            :: u16(0x0800)
COLUMN_FLAG_NO_DEFAULT     :: u16(0x1000)
COLUMN_FLAG_NUM            :: u16(0x8000)

// Column_Def is one column definition packet; strings borrow the packet body.
Column_Def :: struct {
	catalog:       string,
	schema:        string,
	table:         string,
	org_table:     string,
	name:          string,
	org_name:      string,
	charset:       u16,
	column_length: u32,
	type:          Column_Type,
	flags:         u16,
	decimals:      u8,
}

// Temporal holds decoded date, datetime, timestamp or time fields.
Temporal :: struct {
	year:        u16,
	month:       u8,
	day:         u8,
	hour:        u8,
	minute:      u8,
	second:      u8,
	microsecond: u32,
	days:        u32,
	is_negative: bool,
}

// Value_Kind identifies the decoded kind stored in Value.
Value_Kind :: enum u8 {
	Null,
	Int,
	Uint,
	Float,
	Double,
	Bytes,
	Date,
	DateTime,
	Time,
}

// Value is one decoded row value; byte slices borrow the row packet until the next feed.
Value :: struct {
	kind:        Value_Kind,
	is_unsigned: bool,
	i:           i64,
	u:           u64,
	f:           f64,
	bytes:       []u8,
	temporal:    Temporal,
	column_type: Column_Type,
}

// Param_Kind identifies the type of a binary prepared-statement parameter.
Param_Kind :: enum u8 {
	Null,
	Int,
	Uint,
	Float,
	Double,
	Bytes,
	String,
	Blob,
	Date,
	DateTime,
	Time,
}

// Param is one binary prepared-statement parameter.
Param :: struct {
	kind:     Param_Kind,
	i:        i64,
	u:        u64,
	f:        f64,
	bytes:    []u8,
	temporal: Temporal,
}

// parse_column_def parses a Protocol::ColumnDefinition41 packet.
@(require_results)
parse_column_def :: proc(data: []u8) -> (col: Column_Def, ok: bool) {
	pos := 0
	fields := [6]^string{&col.catalog, &col.schema, &col.table, &col.org_table, &col.name, &col.org_name}
	for field in fields {
		s, n, sok := read_lenenc_str(data[pos:])
		if !sok {
			return {}, false
		}
		field^ = string(s)
		pos += n
	}
	if len(data) - pos < 1 || data[pos] != 0x0c {
		return {}, false
	}
	pos += 1
	if len(data) - pos < 12 {
		return {}, false
	}
	col.charset, _ = read_u16_le(data[pos:pos + 2])
	col.column_length, _ = read_u32_le(data[pos + 2:pos + 6])
	col.type = Column_Type(data[pos + 6])
	col.flags, _ = read_u16_le(data[pos + 7:pos + 9])
	col.decimals = data[pos + 9]
	return col, true
}

// decode_text_row decodes a text-protocol row into out; byte values borrow data.
@(require_results)
decode_text_row :: proc(data: []u8, columns: []Column_Def, out: []Value) -> (n: int, err: Error) {
	if len(out) < len(columns) {
		return 0, .Output_Too_Small
	}
	pos := 0
	for col, i in columns {
		if pos >= len(data) {
			return 0, .Protocol_Error
		}
		if data[pos] == 0xfb {
			out[i] = Value{kind = .Null, column_type = col.type}
			pos += 1
			continue
		}
		s, step, sok := read_lenenc_str(data[pos:])
		if !sok {
			return 0, .Protocol_Error
		}
		out[i] = Value{kind = .Bytes, bytes = s, column_type = col.type}
		pos += step
	}
	if pos != len(data) {
		return 0, .Protocol_Error
	}
	return len(columns), .None
}

// decode_binary_row decodes a binary-protocol row with its 2-bit-offset NULL bitmap.
@(require_results)
decode_binary_row :: proc(data: []u8, columns: []Column_Def, out: []Value) -> (n: int, err: Error) {
	if len(data) < 1 || data[0] != 0x00 {
		return 0, .Protocol_Error
	}
	ncols := len(columns)
	if len(out) < ncols {
		return 0, .Output_Too_Small
	}
	bitmap_len := (ncols + 9) / 8
	if len(data) < 1 + bitmap_len {
		return 0, .Protocol_Error
	}
	pos := 1 + bitmap_len
	for col, i in columns {
		unsigned := (col.flags & COLUMN_FLAG_UNSIGNED) != 0
		bit_index := i + 2
		if data[1 + bit_index / 8] & (u8(1) << uint(bit_index % 8)) != 0 {
			out[i] = Value{kind = .Null, column_type = col.type, is_unsigned = unsigned}
			continue
		}
		v := Value{column_type = col.type, is_unsigned = unsigned}
		switch col.type {
		case .Tiny:
			if len(data) - pos < 1 { return 0, .Protocol_Error }
			if unsigned { v.kind = .Uint; v.u = u64(data[pos]) } else { v.kind = .Int; v.i = i64(i8(data[pos])) }
			pos += 1
		case .Short, .Year:
			if len(data) - pos < 2 { return 0, .Protocol_Error }
			raw, _ := read_u16_le(data[pos:pos + 2])
			if unsigned || col.type == .Year { v.kind = .Uint; v.u = u64(raw) } else { v.kind = .Int; v.i = i64(i16(raw)) }
			pos += 2
		case .Long, .Int24:
			if len(data) - pos < 4 { return 0, .Protocol_Error }
			raw, _ := read_u32_le(data[pos:pos + 4])
			if unsigned { v.kind = .Uint; v.u = u64(raw) } else { v.kind = .Int; v.i = i64(i32(raw)) }
			pos += 4
		case .Longlong:
			if len(data) - pos < 8 { return 0, .Protocol_Error }
			raw, _ := read_u64_le(data[pos:pos + 8])
			if unsigned { v.kind = .Uint; v.u = raw } else { v.kind = .Int; v.i = i64(raw) }
			pos += 8
		case .Float:
			if len(data) - pos < 4 { return 0, .Protocol_Error }
			raw, _ := read_u32_le(data[pos:pos + 4])
			v.kind = .Float
			v.f = f64(transmute(f32)raw)
			pos += 4
		case .Double:
			if len(data) - pos < 8 { return 0, .Protocol_Error }
			raw, _ := read_u64_le(data[pos:pos + 8])
			v.kind = .Double
			v.f = transmute(f64)raw
			pos += 8
		case .Date:
			t, step, tok := decode_temporal(data[pos:], col.type)
			if !tok { return 0, .Protocol_Error }
			v.kind = .Date
			v.temporal = t
			pos += step
		case .Datetime, .Timestamp, .Newdate:
			t, step, tok := decode_temporal(data[pos:], col.type)
			if !tok { return 0, .Protocol_Error }
			v.kind = .DateTime
			v.temporal = t
			pos += step
		case .Time:
			t, step, tok := decode_temporal(data[pos:], col.type)
			if !tok { return 0, .Protocol_Error }
			v.kind = .Time
			v.temporal = t
			pos += step
		case .Null:
			v.kind = .Null
		case .Decimal, .Newdecimal, .Varchar, .Var_string, .String, .Blob, .Tiny_blob,
		     .Medium_blob, .Long_blob, .Bit, .Enum, .Set, .Json, .Geometry:
			s, step, sok := read_lenenc_str(data[pos:])
			if !sok { return 0, .Protocol_Error }
			v.kind = .Bytes
			v.bytes = s
			pos += step
		case:
			return 0, .Protocol_Error
		}
		out[i] = v
	}
	if pos != len(data) {
		return 0, .Protocol_Error
	}
	return ncols, .None
}

@(private)
decode_temporal :: proc(data: []u8, typ: Column_Type) -> (t: Temporal, step: int, ok: bool) {
	if len(data) < 1 {
		return {}, 0, false
	}
	length := int(data[0])
	if length > len(data) - 1 {
		return {}, 0, false
	}
	if length == 0 {
		return {}, 1, true
	}
	if typ == .Date {
		if length != 4 {
			return {}, 0, false
		}
		t.year, _ = read_u16_le(data[1:3])
		t.month = data[3]
		t.day = data[4]
		return t, 5, true
	}
	if typ == .Time {
		if length != 8 && length != 12 {
			return {}, 0, false
		}
		t.is_negative = data[1] != 0
		t.days, _ = read_u32_le(data[2:6])
		t.hour = data[6]
		t.minute = data[7]
		t.second = data[8]
		if length == 12 {
			t.microsecond, _ = read_u32_le(data[9:13])
		}
		return t, 1 + length, true
	}
	if length != 4 && length != 7 && length != 11 {
		return {}, 0, false
	}
	t.year, _ = read_u16_le(data[1:3])
	t.month = data[3]
	t.day = data[4]
	if length >= 7 {
		t.hour = data[5]
		t.minute = data[6]
		t.second = data[7]
	}
	if length == 11 {
		t.microsecond, _ = read_u32_le(data[8:12])
	}
	return t, 1 + length, true
}

// binary_param_info returns the protocol field type and unsigned flag for a Param.
@(require_results)
binary_param_info :: proc(p: Param) -> (typ: Column_Type, unsigned_flag: u8, ok: bool) {
	switch p.kind {
	case .Null:     return .Null, 0, true
	case .Int:      return .Longlong, 0, true
	case .Uint:     return .Longlong, 0x80, true
	case .Float:    return .Float, 0, true
	case .Double:   return .Double, 0, true
	case .Bytes, .String: return .String, 0, true
	case .Blob:     return .Blob, 0, true
	case .Date:     return .Date, 0, true
	case .DateTime: return .Datetime, 0, true
	case .Time:     return .Time, 0, true
	}
	return .Null, 0, false
}

// encode_binary_param writes only the value bytes of one non-NULL Param into dst.
@(require_results)
encode_binary_param :: proc(dst: []u8, p: Param) -> (n: int, ok: bool) {
	switch p.kind {
	case .Null:
		return 0, true
	case .Int:
		if len(dst) < 8 { return 0, false }
		write_u64_le(dst[:8], u64(p.i))
		return 8, true
	case .Uint:
		if len(dst) < 8 { return 0, false }
		write_u64_le(dst[:8], p.u)
		return 8, true
	case .Float:
		if len(dst) < 4 { return 0, false }
		bits := transmute(u32)f32(p.f)
		write_u32_le(dst[:4], bits)
		return 4, true
	case .Double:
		if len(dst) < 8 { return 0, false }
		write_u64_le(dst[:8], transmute(u64)p.f)
		return 8, true
	case .Bytes, .String, .Blob:
		return write_lenenc_str(dst, p.bytes)
	case .Date:
		if temporal_is_zero(p.temporal) { if len(dst) < 1 { return 0, false }; dst[0] = 0; return 1, true }
		if len(dst) < 5 { return 0, false }
		dst[0] = 4
		write_u16_le(dst[1:3], p.temporal.year)
		dst[3] = p.temporal.month
		dst[4] = p.temporal.day
		return 5, true
	case .DateTime:
		if temporal_datetime_is_zero(p.temporal) { if len(dst) < 1 { return 0, false }; dst[0] = 0; return 1, true }
		if p.temporal.microsecond == 0 {
			if len(dst) < 8 { return 0, false }
			dst[0] = 7
			write_u16_le(dst[1:3], p.temporal.year)
			dst[3] = p.temporal.month
			dst[4] = p.temporal.day
			dst[5] = p.temporal.hour
			dst[6] = p.temporal.minute
			dst[7] = p.temporal.second
			return 8, true
		}
		if len(dst) < 12 { return 0, false }
		dst[0] = 11
		write_u16_le(dst[1:3], p.temporal.year)
		dst[3] = p.temporal.month
		dst[4] = p.temporal.day
		dst[5] = p.temporal.hour
		dst[6] = p.temporal.minute
		dst[7] = p.temporal.second
		write_u32_le(dst[8:12], p.temporal.microsecond)
		return 12, true
	case .Time:
		if temporal_time_is_zero(p.temporal) { if len(dst) < 1 { return 0, false }; dst[0] = 0; return 1, true }
		if p.temporal.microsecond == 0 {
			if len(dst) < 9 { return 0, false }
			dst[0] = 8
			dst[1] = 1 if p.temporal.is_negative else 0
			write_u32_le(dst[2:6], p.temporal.days)
			dst[6] = p.temporal.hour
			dst[7] = p.temporal.minute
			dst[8] = p.temporal.second
			return 9, true
		}
		if len(dst) < 13 { return 0, false }
		dst[0] = 12
		dst[1] = 1 if p.temporal.is_negative else 0
		write_u32_le(dst[2:6], p.temporal.days)
		dst[6] = p.temporal.hour
		dst[7] = p.temporal.minute
		dst[8] = p.temporal.second
		write_u32_le(dst[9:13], p.temporal.microsecond)
		return 13, true
	}
	return 0, false
}

// buf_put_binary_param appends the value bytes of one non-NULL Param to buf.
buf_put_binary_param :: proc(buf: ^[dynamic]u8, p: Param) {
	switch p.kind {
	case .Null:
	case .Int:
		buf_put_u64_le(buf, u64(p.i))
	case .Uint:
		buf_put_u64_le(buf, p.u)
	case .Float:
		buf_put_u32_le(buf, transmute(u32)f32(p.f))
	case .Double:
		buf_put_u64_le(buf, transmute(u64)p.f)
	case .Bytes, .String, .Blob:
		buf_put_lenenc_str(buf, p.bytes)
	case .Date:
		if temporal_is_zero(p.temporal) {
			buf_put_u8(buf, 0)
		} else {
			buf_put_u8(buf, 4)
			buf_put_u16_le(buf, p.temporal.year)
			buf_put_u8(buf, p.temporal.month)
			buf_put_u8(buf, p.temporal.day)
		}
	case .DateTime:
		if temporal_datetime_is_zero(p.temporal) {
			buf_put_u8(buf, 0)
		} else if p.temporal.microsecond == 0 {
			buf_put_u8(buf, 7)
			buf_put_u16_le(buf, p.temporal.year)
			buf_put_u8(buf, p.temporal.month)
			buf_put_u8(buf, p.temporal.day)
			buf_put_u8(buf, p.temporal.hour)
			buf_put_u8(buf, p.temporal.minute)
			buf_put_u8(buf, p.temporal.second)
		} else {
			buf_put_u8(buf, 11)
			buf_put_u16_le(buf, p.temporal.year)
			buf_put_u8(buf, p.temporal.month)
			buf_put_u8(buf, p.temporal.day)
			buf_put_u8(buf, p.temporal.hour)
			buf_put_u8(buf, p.temporal.minute)
			buf_put_u8(buf, p.temporal.second)
			buf_put_u32_le(buf, p.temporal.microsecond)
		}
	case .Time:
		if temporal_time_is_zero(p.temporal) {
			buf_put_u8(buf, 0)
		} else if p.temporal.microsecond == 0 {
			buf_put_u8(buf, 8)
			buf_put_u8(buf, 1 if p.temporal.is_negative else 0)
			buf_put_u32_le(buf, p.temporal.days)
			buf_put_u8(buf, p.temporal.hour)
			buf_put_u8(buf, p.temporal.minute)
			buf_put_u8(buf, p.temporal.second)
		} else {
			buf_put_u8(buf, 12)
			buf_put_u8(buf, 1 if p.temporal.is_negative else 0)
			buf_put_u32_le(buf, p.temporal.days)
			buf_put_u8(buf, p.temporal.hour)
			buf_put_u8(buf, p.temporal.minute)
			buf_put_u8(buf, p.temporal.second)
			buf_put_u32_le(buf, p.temporal.microsecond)
		}
	}
}

@(private)
temporal_is_zero :: proc(t: Temporal) -> bool {
	return t.year == 0 && t.month == 0 && t.day == 0
}

@(private)
temporal_datetime_is_zero :: proc(t: Temporal) -> bool {
	return t.year == 0 && t.month == 0 && t.day == 0 && t.hour == 0 && t.minute == 0 &&
		t.second == 0 && t.microsecond == 0
}

@(private)
temporal_time_is_zero :: proc(t: Temporal) -> bool {
	return !t.is_negative && t.days == 0 && t.hour == 0 && t.minute == 0 && t.second == 0 &&
		t.microsecond == 0
}
