// SQL casts, LIKE/GLOB matching and scalar/aggregate function evaluation.
package turso

import "core:math"

@(private = "package", require_results)
_hex_val :: proc(c: u8) -> int {
	if c >= '0' && c <= '9' { return int(c - '0') }
	if c >= 'a' && c <= 'f' { return int(c - 'a') + 10 }
	if c >= 'A' && c <= 'F' { return int(c - 'A') + 10 }
	return -1
}

@(private = "package", require_results)
_ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private = "package", require_results)
_like_match :: proc(value, pattern: []u8, esc: u8, use_esc: bool) -> bool {
	si := 0
	pi := 0
	star_pi := -1
	star_si := 0
	for {
		if pi >= len(pattern) {
			if si >= len(value) {
				return true
			}
			if star_pi < 0 {
				return false
			}
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		ch := pattern[pi]
		if use_esc && ch == esc {
			if pi + 1 >= len(pattern) {
				return false
			}
			pi += 1
			ch = pattern[pi]
		}
		if ch == '%' {
			star_pi = pi
			star_si = si
			pi += 1
			continue
		}
		if si < len(value) && (ch == '_' ||
			_ascii_lower(ch) == _ascii_lower(value[si])) {
			si += 1
			pi += 1
			continue
		}
		if star_pi >= 0 {
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		return false
	}
}

@(private = "package", require_results)
_glob_match :: proc(value, pattern: []u8) -> bool {
	si := 0
	pi := 0
	star_pi := -1
	star_si := 0
	for {
		if pi >= len(pattern) {
			if si >= len(value) {
				return true
			}
			if star_pi < 0 {
				return false
			}
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		ch := pattern[pi]
		if ch == '*' {
			star_pi = pi
			star_si = si
			pi += 1
			continue
		}
		if si < len(value) && (ch == '?' || ch == value[si]) {
			si += 1
			pi += 1
			continue
		}
		if star_pi >= 0 {
			star_si += 1
			if star_si > len(value) {
				return false
			}
			si = star_si
			pi = star_pi
			continue
		}
		return false
	}
}

@(require_results)
eval_cast :: proc(ctx: ^Eval_Ctx, m: Mem, type_name: string) -> (Mem, Error) {
	aff := catalog_affinity(type_name)
	if m.kind == .Null {
		return mem_null(), .None
	}
	if aff == .Integer {
		return mem_int(mem_to_i64(m)), .None
	}
	if aff == .Real {
		return mem_real(mem_to_f64(m)), .None
	}
	if aff == .Text || aff == .Numeric {
		if aff == .Numeric {
			if n, ok := _mem_try_numeric(m); ok {
				return n, .None
			}
			return mem_int(mem_to_i64(m)), .None
		}
		lower := type_name
		_ = lower
		if m.kind == .Text {
			return m, .None
		}
		buf: [64]u8
		s, _ := mem_text_buffer(m, buf[:])
		b, err := ctx_alloc_bytes(ctx, transmute([]u8)s)
		if err != .None { return mem_null(), err }
		return mem_text(b), .None
	}
	return m, .None
}

@(private = "package", require_results)
_eval_mem_args :: proc(ctx: ^Eval_Ctx, call: Call_Expr) -> ([]Mem, Error) {
	if call.arg_count <= 0 {
		return nil, .None
	}
	ids := ast_expr_ids(&ctx.stmt.ast, call.arg_start, call.arg_count)
	if len(ids) == 0 {
		return nil, .None
	}
	out, aerr := make([]Mem, len(ids), ctx.stmt.allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if _, perr := append(&ctx.stmt.temp_slices, out); perr != nil {
		delete(out, ctx.stmt.allocator)
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< len(ids) {
		m, err := eval_expr(ctx, ids[i])
		if err != .None {
			return nil, err
		}
		out[i] = m
	}
	return out, .None
}

@(private = "package", require_results)
_is_agg_name :: proc(name: string) -> bool {
	return catalog_eq_fold(name, "count") || catalog_eq_fold(name, "sum") ||
		catalog_eq_fold(name, "total") || catalog_eq_fold(name, "avg") ||
		catalog_eq_fold(name, "min") || catalog_eq_fold(name, "max")
}

@(require_results)
eval_call :: proc(ctx: ^Eval_Ctx, call: Call_Expr) -> (Mem, Error) {
	if call.over_index >= 0 || call.filter != EXPR_NONE {
		return mem_null(), .Unsupported_Query
	}
	if ctx.group_active && _is_agg_name(call.name) {
		return eval_aggregate(ctx, call)
	}
	args, err := _eval_mem_args(ctx, call)
	if err != .None {
		return mem_null(), err
	}
	return eval_scalar(ctx, call.name, args)
}

@(private = "package", require_results)
_eval_agg_value :: proc(ctx: ^Eval_Ctx, id: Expr_Id, row: []Mem) -> (Mem, Error) {
	sub := ctx^
	sub.row = row
	sub.group_active = false
	sub.group_rows = nil
	return eval_expr(&sub, id)
}

@(private = "package", require_results)
_distinct_contains :: proc(vals: []Mem, m: Mem) -> bool {
	for v in vals {
		if mem_compare(v, m) == 0 {
			return true
		}
	}
	return false
}

@(private = "package", require_results)
eval_aggregate :: proc(ctx: ^Eval_Ctx, call: Call_Expr) -> (Mem, Error) {
	name := call.name
	if catalog_eq_fold(name, "count") {
		if call.star {
			return mem_int(i64(len(ctx.group_rows))), .None
		}
		if call.arg_count != 1 { return mem_null(), .Syntax_Error }
		arg_id := ast_expr_ids(&ctx.stmt.ast, call.arg_start, 1)[0]
		count: i64 = 0
		seen: [dynamic]Mem
		defer delete(seen)
		for row in ctx.group_rows {
			m, err := _eval_agg_value(ctx, arg_id, row)
			if err != .None { return mem_null(), err }
			if m.kind == .Null { continue }
			if call.distinct_mode && _distinct_contains(seen[:], m) { continue }
			if call.distinct_mode { append(&seen, m) }
			count += 1
		}
		return mem_int(count), .None
	}
	if call.arg_count != 1 { return mem_null(), .Syntax_Error }
	arg_id := ast_expr_ids(&ctx.stmt.ast, call.arg_start, 1)[0]
	seen: [dynamic]Mem
	defer delete(seen)
	count: i64 = 0
	isum: i64 = 0
	rsum: f64 = 0
	has_int := true
	has_val := false
	best := mem_null()
	for row in ctx.group_rows {
		m, err := _eval_agg_value(ctx, arg_id, row)
		if err != .None { return mem_null(), err }
		if m.kind == .Null { continue }
		if call.distinct_mode {
			if _distinct_contains(seen[:], m) { continue }
			append(&seen, m)
		}
		count += 1
		has_val = true
		if catalog_eq_fold(name, "sum") || catalog_eq_fold(name, "total") ||
			catalog_eq_fold(name, "avg") {
			n, _ := _mem_try_numeric(m)
			if n.kind == .Int && has_int {
				isum += n.i
			} else {
				if has_int {
					rsum = f64(isum)
					has_int = false
				}
				rsum += mem_to_f64(n)
			}
		} else if catalog_eq_fold(name, "min") {
			if best.kind == .Null || mem_compare(m, best) < 0 { best = m }
		} else if catalog_eq_fold(name, "max") {
			if best.kind == .Null || mem_compare(m, best) > 0 { best = m }
		}
	}
	if catalog_eq_fold(name, "sum") {
		if !has_val { return mem_null(), .None }
		return mem_int(isum) if has_int else mem_real(rsum), .None
	}
	if catalog_eq_fold(name, "total") {
		if has_int { return mem_real(f64(isum)), .None }
		return mem_real(rsum), .None
	}
	if catalog_eq_fold(name, "avg") {
		if !has_val { return mem_null(), .None }
		total := f64(isum) if has_int else rsum
		return mem_real(total / f64(count)), .None
	}
	return best, .None
}

@(private = "package", require_results)
_ascii_map :: proc(ctx: ^Eval_Ctx, m: Mem, upper: bool) -> (Mem, Error) {
	if m.kind == .Null { return mem_null(), .None }
	b := m.bytes
	out, aerr := make([]u8, len(b), ctx.stmt.allocator)
	if aerr != nil { return mem_null(), .Out_Of_Memory }
	for i in 0 ..< len(b) {
		c := b[i]
		if upper && c >= 'a' && c <= 'z' {
			c -= 32
		} else if !upper && c >= 'A' && c <= 'Z' {
			c += 32
		}
		out[i] = c
	}
	if _, perr := append(&ctx.stmt.temps, out); perr != nil {
		delete(out, ctx.stmt.allocator)
		return mem_null(), .Out_Of_Memory
	}
	return mem_text(out), .None
}

@(private = "package", require_results)
_trim_bytes :: proc(data: []u8, chars: []u8, left, right: bool) -> []u8 {
	lo := 0
	hi := len(data)
	if len(chars) == 0 {
		for lo < hi && (data[lo] == ' ' || data[lo] == '\t' || data[lo] == '\n' || data[lo] == '\r') { lo += 1 }
		for hi > lo && (data[hi - 1] == ' ' || data[hi - 1] == '\t' || data[hi - 1] == '\n' || data[hi - 1] == '\r') { hi -= 1 }
		return data[lo:hi]
	}
	if left {
		outer: for lo < hi {
			for c in chars {
				if data[lo] == c { lo += 1; continue outer }
			}
			break
		}
	}
	if right {
		outer2: for hi > lo {
			for c in chars {
				if data[hi - 1] == c { hi -= 1; continue outer2 }
			}
			break
		}
	}
	return data[lo:hi]
}

@(private = "package", require_results)
_scalar_text_arg :: proc(ctx: ^Eval_Ctx, m: Mem) -> ([]u8, Error) {
	if m.kind == .Null { return nil, .None }
	return _mem_to_text_bytes(ctx, m)
}

@(private = "package", require_results)
eval_scalar :: proc(ctx: ^Eval_Ctx, name: string, args: []Mem) -> (Mem, Error) {
	if catalog_eq_fold(name, "abs") || catalog_eq_fold(name, "typeof") ||
		catalog_eq_fold(name, "length") || catalog_eq_fold(name, "lower") ||
		catalog_eq_fold(name, "upper") || catalog_eq_fold(name, "coalesce") ||
		catalog_eq_fold(name, "ifnull") || catalog_eq_fold(name, "nullif") ||
		catalog_eq_fold(name, "hex") || catalog_eq_fold(name, "round") {
		return _scalar_core(ctx, name, args)
	}
	if catalog_eq_fold(name, "substr") || catalog_eq_fold(name, "substring") ||
		catalog_eq_fold(name, "trim") || catalog_eq_fold(name, "ltrim") ||
		catalog_eq_fold(name, "rtrim") || catalog_eq_fold(name, "replace") ||
		catalog_eq_fold(name, "instr") || catalog_eq_fold(name, "quote") {
		return _scalar_text(ctx, name, args)
	}
	if catalog_eq_fold(name, "min") || catalog_eq_fold(name, "max") ||
		catalog_eq_fold(name, "sqlite_version") {
		return _scalar_misc(ctx, name, args)
	}
	return mem_null(), .Unsupported_Query
}

@(private = "package", require_results)
_scalar_core :: proc(ctx: ^Eval_Ctx, name: string, args: []Mem) -> (Mem, Error) {
	if catalog_eq_fold(name, "abs") {
		if len(args) != 1 || args[0].kind == .Null { return mem_null(), .None }
		if args[0].kind == .Int {
			v := args[0].i
			return mem_int(-v if v < 0 else v), .None
		}
		return mem_real(math.abs(mem_to_f64(args[0]))), .None
	}
	if catalog_eq_fold(name, "typeof") {
		if len(args) != 1 { return mem_null(), .Syntax_Error }
		s := "null"
		switch args[0].kind {
		case .Null: s = "null"
		case .Int: s = "integer"
		case .Real: s = "real"
		case .Text: s = "text"
		case .Blob: s = "blob"
		}
		b, err := ctx_alloc_string(ctx, s)
		if err != .None { return mem_null(), err }
		return mem_text_str(b), .None
	}
	if catalog_eq_fold(name, "length") {
		if len(args) != 1 || args[0].kind == .Null { return mem_null(), .None }
		if args[0].kind == .Blob { return mem_int(i64(len(args[0].bytes))), .None }
		b, err := _scalar_text_arg(ctx, args[0])
		if err != .None { return mem_null(), err }
		count := 0
		for i in 0 ..< len(b) {
			if (b[i] & 0xc0) != 0x80 { count += 1 }
		}
		return mem_int(i64(count)), .None
	}
	if catalog_eq_fold(name, "lower") || catalog_eq_fold(name, "upper") {
		if len(args) != 1 { return mem_null(), .Syntax_Error }
		return _ascii_map(ctx, args[0], catalog_eq_fold(name, "upper"))
	}
	if catalog_eq_fold(name, "coalesce") || catalog_eq_fold(name, "ifnull") {
		for a in args {
			if a.kind != .Null { return a, .None }
		}
		return mem_null(), .None
	}
	if catalog_eq_fold(name, "nullif") {
		if len(args) != 2 { return mem_null(), .Syntax_Error }
		if args[0].kind != .Null && args[1].kind != .Null && mem_compare(args[0], args[1]) == 0 {
			return mem_null(), .None
		}
		return args[0], .None
	}
	if catalog_eq_fold(name, "hex") {
		if len(args) != 1 || args[0].kind == .Null { return mem_null(), .None }
		b := args[0].bytes
		out := make([]u8, len(b) * 2, ctx.stmt.allocator)
		if out == nil { return mem_null(), .Out_Of_Memory }
		digits := "0123456789ABCDEF"
		for i in 0 ..< len(b) {
			out[i * 2] = digits[b[i] >> 4]
			out[i * 2 + 1] = digits[b[i] & 0xf]
		}
		if _, perr := append(&ctx.stmt.temps, out); perr != nil {
			delete(out, ctx.stmt.allocator)
			return mem_null(), .Out_Of_Memory
		}
		return mem_text(out), .None
	}
	if catalog_eq_fold(name, "round") {
		if len(args) < 1 || len(args) > 2 { return mem_null(), .Syntax_Error }
		if args[0].kind == .Null { return mem_null(), .None }
		digits := i64(0)
		if len(args) == 2 {
			if args[1].kind == .Null { return mem_null(), .None }
			digits = mem_to_i64(args[1])
		}
		scale := math.pow(10, f64(digits))
		v := math.round(mem_to_f64(args[0]) * scale) / scale
		return mem_real(v), .None
	}
	return mem_null(), .Unsupported_Query
}

@(private = "package", require_results)
_scalar_text :: proc(ctx: ^Eval_Ctx, name: string, args: []Mem) -> (Mem, Error) {
	if catalog_eq_fold(name, "substr") || catalog_eq_fold(name, "substring") {
		if len(args) < 2 || len(args) > 3 { return mem_null(), .Syntax_Error }
		if args[0].kind == .Null || args[1].kind == .Null { return mem_null(), .None }
		b, err := _scalar_text_arg(ctx, args[0])
		if err != .None { return mem_null(), err }
		start := int(mem_to_i64(args[1]))
		length := len(b)
		has_len := false
		if len(args) == 3 {
			if args[2].kind == .Null { return mem_null(), .None }
			length = int(mem_to_i64(args[2]))
			has_len = true
		}
		idx := start - 1 if start > 0 else len(b) + start
		if idx < 0 { idx = 0 }
		if idx > len(b) { return mem_text(nil), .None }
		end := len(b)
		if has_len {
			if length < 0 { return mem_text(nil), .None }
			end = min(len(b), idx + length)
		}
		part, perr := ctx_alloc_bytes(ctx, b[idx:end])
		if perr != .None { return mem_null(), perr }
		return mem_text(part), .None
	}
	if catalog_eq_fold(name, "trim") || catalog_eq_fold(name, "ltrim") ||
		catalog_eq_fold(name, "rtrim") {
		if len(args) < 1 || len(args) > 2 { return mem_null(), .Syntax_Error }
		if args[0].kind == .Null { return mem_null(), .None }
		b, err := _scalar_text_arg(ctx, args[0])
		if err != .None { return mem_null(), err }
		chars: []u8 = nil
		if len(args) == 2 {
			if args[1].kind == .Null { return mem_null(), .None }
			cb, cerr := _scalar_text_arg(ctx, args[1])
			if cerr != .None { return mem_null(), cerr }
			chars = cb
		}
		left := !catalog_eq_fold(name, "rtrim")
		right := !catalog_eq_fold(name, "ltrim")
		part := _trim_bytes(b, chars, left, right)
		out, oerr := ctx_alloc_bytes(ctx, part)
		if oerr != .None { return mem_null(), oerr }
		return mem_text(out), .None
	}
	if catalog_eq_fold(name, "replace") {
		if len(args) != 3 { return mem_null(), .Syntax_Error }
		if args[0].kind == .Null || args[1].kind == .Null || args[2].kind == .Null {
			return mem_null(), .None
		}
		src, e1 := _scalar_text_arg(ctx, args[0])
		if e1 != .None { return mem_null(), e1 }
		old, e2 := _scalar_text_arg(ctx, args[1])
		if e2 != .None { return mem_null(), e2 }
		nw, e3 := _scalar_text_arg(ctx, args[2])
		if e3 != .None { return mem_null(), e3 }
		return _scalar_replace(ctx, src, old, nw)
	}
	if catalog_eq_fold(name, "instr") {
		if len(args) != 2 { return mem_null(), .Syntax_Error }
		if args[0].kind == .Null || args[1].kind == .Null { return mem_null(), .None }
		hay, e1 := _scalar_text_arg(ctx, args[0])
		if e1 != .None { return mem_null(), e1 }
		needle, e2 := _scalar_text_arg(ctx, args[1])
		if e2 != .None { return mem_null(), e2 }
		if len(needle) == 0 { return mem_int(1), .None }
		for i := 0; i + len(needle) <= len(hay); i += 1 {
			match := true
			for j in 0 ..< len(needle) {
				if hay[i + j] != needle[j] { match = false; break }
			}
			if match { return mem_int(i64(i + 1)), .None }
		}
		return mem_int(0), .None
	}
	if catalog_eq_fold(name, "quote") {
		if len(args) != 1 { return mem_null(), .Syntax_Error }
		return _scalar_quote(ctx, args[0])
	}
	return mem_null(), .Unsupported_Query
}

@(private = "package", require_results)
_scalar_misc :: proc(ctx: ^Eval_Ctx, name: string, args: []Mem) -> (Mem, Error) {
	if catalog_eq_fold(name, "min") || catalog_eq_fold(name, "max") {
		if len(args) == 0 { return mem_null(), .Syntax_Error }
		best := mem_null()
		for a in args {
			if a.kind == .Null { continue }
			if best.kind == .Null {
				best = a
			} else if catalog_eq_fold(name, "min") && mem_compare(a, best) < 0 {
				best = a
			} else if catalog_eq_fold(name, "max") && mem_compare(a, best) > 0 {
				best = a
			}
		}
		return best, .None
	}
	if catalog_eq_fold(name, "sqlite_version") {
		s, err := ctx_alloc_string(ctx, "3.53.4")
		if err != .None { return mem_null(), err }
		return mem_text_str(s), .None
	}
	return mem_null(), .Unsupported_Query
}

@(private = "package", require_results)
_scalar_replace :: proc(ctx: ^Eval_Ctx, src, old, nw: []u8) -> (Mem, Error) {
	if len(old) == 0 {
		return mem_text(src), .None
	}
	out: [dynamic]u8
	out.allocator = ctx.stmt.allocator
	defer delete(out)
	i := 0
	for i < len(src) {
		match := i + len(old) <= len(src)
		if match {
			for j in 0 ..< len(old) {
				if src[i + j] != old[j] { match = false; break }
			}
		}
		if match {
			if _, aerr := append(&out, ..nw); aerr != nil {
				return mem_null(), .Out_Of_Memory
			}
			i += len(old)
		} else {
			if _, aerr := append(&out, src[i]); aerr != nil {
				return mem_null(), .Out_Of_Memory
			}
			i += 1
		}
	}
	if len(out) == 0 { return mem_text(nil), .None }
	cloned, cerr := ctx_alloc_bytes(ctx, out[:])
	if cerr != .None { return mem_null(), cerr }
	return mem_text(cloned), .None
}

@(private = "package", require_results)
_scalar_quote :: proc(ctx: ^Eval_Ctx, m: Mem) -> (Mem, Error) {
	if m.kind == .Null {
		s, err := ctx_alloc_string(ctx, "NULL")
		if err != .None { return mem_null(), err }
		return mem_text_str(s), .None
	}
	if m.kind == .Int || m.kind == .Real {
		buf: [64]u8
		s, _ := mem_text_buffer(m, buf[:])
		o, err := ctx_alloc_string(ctx, s)
		if err != .None { return mem_null(), err }
		return mem_text_str(o), .None
	}
	if m.kind == .Text {
		out := make([]u8, len(m.bytes) + 2, ctx.stmt.allocator)
		if out == nil { return mem_null(), .Out_Of_Memory }
		out[0] = '\''
		copy(out[1:], m.bytes)
		out[len(out) - 1] = '\''
		if _, perr := append(&ctx.stmt.temps, out); perr != nil {
			delete(out, ctx.stmt.allocator)
			return mem_null(), .Out_Of_Memory
		}
		return mem_text(out), .None
	}
	out := make([]u8, len(m.bytes) * 2 + 3, ctx.stmt.allocator)
	if out == nil { return mem_null(), .Out_Of_Memory }
	out[0] = 'X'
	out[1] = '\''
	digits := "0123456789ABCDEF"
	for i in 0 ..< len(m.bytes) {
		out[2 + i * 2] = digits[m.bytes[i] >> 4]
		out[3 + i * 2] = digits[m.bytes[i] & 0xf]
	}
	out[len(out) - 1] = '\''
	if _, perr := append(&ctx.stmt.temps, out); perr != nil {
		delete(out, ctx.stmt.allocator)
		return mem_null(), .Out_Of_Memory
	}
	return mem_text(out), .None
}
