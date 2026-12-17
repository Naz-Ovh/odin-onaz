// Single-pass JSON scalar token readers and decimal string coercion.
package valo

import "base:builtin"
import "onaz:encoding/njson"

@(private, require_results)
signed_fits_kind :: proc(kind: Target_Kind, value: i64) -> bool {
	#partial switch kind {
	case .I8:
		_, ok := narrow_i8(value)
		return ok
	case .I16:
		_, ok := narrow_i16(value)
		return ok
	case .I32:
		_, ok := narrow_i32(value)
		return ok
	case .I64:
		return true
	case .Int:
		_, ok := narrow_int(value)
		return ok
	}
	return false
}

@(private, require_results)
unsigned_fits_kind :: proc(kind: Target_Kind, value: u64) -> bool {
	#partial switch kind {
	case .U8:
		_, ok := narrow_u8(value)
		return ok
	case .U16:
		_, ok := narrow_u16(value)
		return ok
	case .U32:
		_, ok := narrow_u32(value)
		return ok
	case .U64:
		return true
	case .Uint:
		_, ok := narrow_uint(value)
		return ok
	}
	return false
}

@(private, require_results)
float_fits_kind :: proc(kind: Target_Kind, value: f64) -> bool {
	if kind == .F32 {
		_, ok := narrow_f32(value)
		return ok
	}
	return kind == .F64
}

@(private, require_results)
number_int_error :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	start: int,
	type_msg: string,
) -> Pipe_Error {
	raw: []u8
	if c.pos > start {
		raw = c.src[start:c.pos]
	} else {
		look := c^
		raw_out, rerr := njson.cursor_read_raw(&look)
		if rerr.code != .None {
			return Pipe_Error{code = .Syntax}
		}
		raw = raw_out
		if .Fail_Fast not_in ctx.opts.flags {
			c^ = look
		}
	}
	is_float := false
	for b in raw {
		if b == '.' || b == 'e' || b == 'E' {
			is_float = true
			break
		}
	}
	if is_float {
		return Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	return Pipe_Error{code = .Out_Of_Range}
}

@(private, require_results)
number_float_error :: proc(ctx: ^Parse_Ctx, c: ^njson.Cursor, start: int) -> Pipe_Error {
	if c.pos <= start {
		look := c^
		_, rerr := njson.cursor_read_raw(&look)
		if rerr.code != .None {
			return Pipe_Error{code = .Syntax}
		}
		if .Fail_Fast not_in ctx.opts.flags {
			c^ = look
		}
	}
	return Pipe_Error{code = .Out_Of_Range}
}

@(private, require_results)
parse_dec_i64_str :: proc(s: string, type_msg: string) -> (i64, Pipe_Error) {
	if len(s) == 0 {
		return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	pos := 0
	neg := false
	if s[0] == '-' {
		neg = true
		pos = 1
	}
	if pos >= len(s) {
		return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	acc: u64
	for i := pos; i < len(s); i += 1 {
		ch := s[i]
		if ch < '0' || ch > '9' {
			return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
		}
		digit := u64(ch - '0')
		if acc > (builtin.max(u64) - digit) / 10 {
			return 0, Pipe_Error{code = .Out_Of_Range}
		}
		acc = acc * 10 + digit
	}
	if neg {
		limit := u64(1) << 63
		if acc > limit {
			return 0, Pipe_Error{code = .Out_Of_Range}
		}
		if acc == limit {
			return builtin.min(i64), {}
		}
		return -i64(acc), {}
	}
	if acc > u64(builtin.max(i64)) {
		return 0, Pipe_Error{code = .Out_Of_Range}
	}
	return i64(acc), {}
}

@(private, require_results)
parse_dec_u64_str :: proc(s: string, type_msg: string) -> (u64, Pipe_Error) {
	if len(s) == 0 {
		return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	pos := 0
	neg := false
	if s[0] == '-' {
		neg = true
		pos = 1
	}
	if pos >= len(s) {
		return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	acc: u64
	for i := pos; i < len(s); i += 1 {
		ch := s[i]
		if ch < '0' || ch > '9' {
			return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
		}
		digit := u64(ch - '0')
		if acc > (builtin.max(u64) - digit) / 10 {
			return 0, Pipe_Error{code = .Out_Of_Range}
		}
		acc = acc * 10 + digit
	}
	if neg {
		if acc != 0 {
			return 0, Pipe_Error{code = .Out_Of_Range}
		}
		return 0, {}
	}
	return acc, {}
}

@(private, require_results)
parse_dec_f64_str :: proc(s: string, type_msg: string) -> (f64, Pipe_Error) {
	if len(s) == 0 {
		return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	nc := njson.cursor_init_string(s)
	kind, kerr := njson.cursor_peek_kind(&nc)
	if kerr.code != .None || kind != .Float {
		return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	val, nerr := njson.cursor_read_f64(&nc)
	if nerr.code != .None {
		check := njson.cursor_init_string(s)
		_, rerr := njson.cursor_read_raw(&check)
		if rerr.code != .None {
			return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
		}
		return 0, Pipe_Error{code = .Out_Of_Range}
	}
	if terr := njson.cursor_finish_trailing(&nc); terr.code != .None {
		return 0, Pipe_Error{code = .Wrong_Type, message = type_msg}
	}
	return val, {}
}

@(private, require_results)
read_i64_value :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	field: ^Field,
) -> (i64, Pipe_Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return 0, Pipe_Error{code = .Syntax}
	}
	if kind == .Float {
		start := c.pos
		val, nerr := njson.cursor_read_i64(c)
		if nerr.code == .None {
			return val, {}
		}
		return 0, number_int_error(ctx, c, start, field_type_msg(field))
	}
	if kind == .String && .Coerce in ctx.opts.flags {
		raw, _, serr := ctx_read_string_value(ctx, c, field)
		if serr.code != .None {
			return 0, serr
		}
		return parse_dec_i64_str(raw, field_type_msg(field))
	}
	if .Fail_Fast not_in ctx.opts.flags {
		if serr := njson.cursor_skip(c); serr.code != .None {
			return 0, Pipe_Error{code = .Syntax}
		}
	}
	return 0, Pipe_Error{code = .Wrong_Type, message = field_type_msg(field)}
}

@(private, require_results)
read_u64_value :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	field: ^Field,
) -> (u64, Pipe_Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return 0, Pipe_Error{code = .Syntax}
	}
	if kind == .Float {
		start := c.pos
		val, nerr := njson.cursor_read_u64(c)
		if nerr.code == .None {
			return val, {}
		}
		return 0, number_int_error(ctx, c, start, field_type_msg(field))
	}
	if kind == .String && .Coerce in ctx.opts.flags {
		raw, _, serr := ctx_read_string_value(ctx, c, field)
		if serr.code != .None {
			return 0, serr
		}
		return parse_dec_u64_str(raw, field_type_msg(field))
	}
	if .Fail_Fast not_in ctx.opts.flags {
		if serr := njson.cursor_skip(c); serr.code != .None {
			return 0, Pipe_Error{code = .Syntax}
		}
	}
	return 0, Pipe_Error{code = .Wrong_Type, message = field_type_msg(field)}
}

@(private, require_results)
read_f64_value :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	field: ^Field,
) -> (f64, Pipe_Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return 0, Pipe_Error{code = .Syntax}
	}
	if kind == .Float {
		start := c.pos
		val, nerr := njson.cursor_read_f64(c)
		if nerr.code == .None {
			return val, {}
		}
		return 0, number_float_error(ctx, c, start)
	}
	if kind == .String && .Coerce in ctx.opts.flags {
		raw, _, serr := ctx_read_string_value(ctx, c, field)
		if serr.code != .None {
			return 0, serr
		}
		return parse_dec_f64_str(raw, field_type_msg(field))
	}
	if .Fail_Fast not_in ctx.opts.flags {
		if serr := njson.cursor_skip(c); serr.code != .None {
			return 0, Pipe_Error{code = .Syntax}
		}
	}
	return 0, Pipe_Error{code = .Wrong_Type, message = field_type_msg(field)}
}

@(private, require_results)
read_bool_value :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	field: ^Field,
) -> (bool, Pipe_Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return false, Pipe_Error{code = .Syntax}
	}
	if kind == .Bool {
		val, nerr := njson.cursor_read_bool(c)
		if nerr.code != .None {
			return false, Pipe_Error{code = .Syntax}
		}
		return val, {}
	}
	if kind == .String && .Coerce in ctx.opts.flags {
		raw, _, serr := ctx_read_string_value(ctx, c, field)
		if serr.code != .None {
			return false, serr
		}
		if raw == "true" {
			return true, {}
		}
		if raw == "false" {
			return false, {}
		}
		return false, Pipe_Error{code = .Wrong_Type, message = field_type_msg(field)}
	}
	if .Fail_Fast not_in ctx.opts.flags {
		if serr := njson.cursor_skip(c); serr.code != .None {
			return false, Pipe_Error{code = .Syntax}
		}
	}
	return false, Pipe_Error{code = .Wrong_Type, message = field_type_msg(field)}
}
