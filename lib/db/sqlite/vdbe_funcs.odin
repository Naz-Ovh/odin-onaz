// Scalar SQL functions executed by the Function opcode.
package sqlite

import "core:math"

@(private, require_results)
func_text_result :: proc(vm: ^VDBE, data: []u8) -> Mem {
	return Mem{kind = .Text, bytes = data}
}

@(private, require_results)
func_utf8_count :: proc(data: []u8) -> int {
	count := 0
	for b in data {
		if (b & 0xc0) != 0x80 {
			count += 1
		}
	}
	return count
}

@(private, require_results)
func_byte_in_set :: proc(c: u8, set: []u8) -> bool {
	for x in set {
		if x == c {
			return true
		}
	}
	return false
}

@(private, require_results)
scalar_abs :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 1 {
		return Mem{}, .Unsupported_Query
	}
	m := args[0]
	if m.kind == .Null {
		return Mem{}, .None
	}
	if m.kind == .Int {
		if m.i == min(i64) {
			return Mem{}, .Type_Mismatch
		}
		if m.i < 0 {
			return Mem{kind = .Int, i = -m.i}, .None
		}
		return m, .None
	}
	r := mem_to_f64(m)
	if r < 0 {
		r = -r
	}
	return Mem{kind = .Real, r = r}, .None
}

@(private, require_results)
scalar_length :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 1 {
		return Mem{}, .Unsupported_Query
	}
	m := args[0]
	switch m.kind {
	case .Null:
		return Mem{}, .None
	case .Text:
		return Mem{kind = .Int, i = i64(func_utf8_count(m.bytes))}, .None
	case .Blob:
		return Mem{kind = .Int, i = i64(len(m.bytes))}, .None
	case .Int, .Real:
		b, err := mem_to_text_bytes(vm, m)
		if err != .None {
			return Mem{}, err
		}
		return Mem{kind = .Int, i = i64(func_utf8_count(b))}, .None
	}
	return Mem{}, .None
}

@(private, require_results)
scalar_case_map :: proc(vm: ^VDBE, args: []Mem, upper: bool) -> (Mem, Error) {
	if len(args) != 1 {
		return Mem{}, .Unsupported_Query
	}
	if args[0].kind == .Null {
		return Mem{}, .None
	}
	src, err := mem_to_text_bytes(vm, args[0])
	if err != .None {
		return Mem{}, err
	}
	dst, aerr := vm_scratch_bytes(vm, len(src))
	if aerr != .None {
		return Mem{}, aerr
	}
	for i in 0 ..< len(src) {
		c := src[i]
		if upper {
			if c >= 'a' && c <= 'z' {
				c -= 32
			}
		} else {
			if c >= 'A' && c <= 'Z' {
				c += 32
			}
		}
		dst[i] = c
	}
	return func_text_result(vm, dst), .None
}

@(private, require_results)
scalar_substr :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 2 && len(args) != 3 {
		return Mem{}, .Unsupported_Query
	}
	for a in args {
		if a.kind == .Null {
			return Mem{}, .None
		}
	}
	blob_mode := args[0].kind == .Blob
	src, err := mem_to_text_bytes(vm, args[0])
	if err != .None {
		return Mem{}, err
	}
	n := len(src)
	y := mem_to_i64(args[1])
	has_z := len(args) == 3
	z: i64
	if has_z {
		z = mem_to_i64(args[2])
	}
	start := 0
	if y > 0 {
		start = int(y - 1)
		if start > n {
			start = n
		}
	} else if y < 0 {
		start = n + int(y)
		if start < 0 {
			if blob_mode {
				return Mem{kind = .Blob}, .None
			}
			return func_text_result(vm, nil), .None
		}
	} else {
		start = 0
		if has_z && z > 0 {
			z -= 1
		}
	}
	end := n
	if has_z {
		if z < 0 {
			end = start
			start = max(0, start + int(z))
		} else {
			end = min(n, start + int(z))
		}
	}
	if start > n {
		start = n
	}
	if end < start {
		end = start
	}
	part := src[start:end]
	if blob_mode {
		return Mem{kind = .Blob, bytes = part}, .None
	}
	return func_text_result(vm, part), .None
}

@(private, require_results)
scalar_coalesce :: proc(args: []Mem) -> (Mem, Error) {
	for a in args {
		if a.kind != .Null {
			return a, .None
		}
	}
	return Mem{}, .None
}

@(private, require_results)
scalar_nullif :: proc(args: []Mem) -> (Mem, Error) {
	if len(args) != 2 {
		return Mem{}, .Unsupported_Query
	}
	if args[0].kind == .Null {
		return Mem{}, .None
	}
	if args[1].kind == .Null {
		return args[0], .None
	}
	if sqlite_compare(args[0], args[1]) == 0 {
		return Mem{}, .None
	}
	return args[0], .None
}

@(private, require_results)
scalar_typeof :: proc(args: []Mem) -> (Mem, Error) {
	if len(args) != 1 {
		return Mem{}, .Unsupported_Query
	}
	text := "null"
	switch args[0].kind {
	case .Null:
		text = "null"
	case .Int:
		text = "integer"
	case .Real:
		text = "real"
	case .Text:
		text = "text"
	case .Blob:
		text = "blob"
	}
	return Mem{kind = .Text, bytes = string_as_bytes(text)}, .None
}

@(private, require_results)
scalar_trim :: proc(vm: ^VDBE, args: []Mem, left, right: bool) -> (Mem, Error) {
	if len(args) != 1 && len(args) != 2 {
		return Mem{}, .Unsupported_Query
	}
	if args[0].kind == .Null {
		return Mem{}, .None
	}
	src, err := mem_to_text_bytes(vm, args[0])
	if err != .None {
		return Mem{}, err
	}
	defaults := [1]u8{' '}
	chars: []u8 = defaults[:]
	if len(args) == 2 {
		if args[1].kind == .Null {
			return Mem{}, .None
		}
		cbytes, cerr := mem_to_text_bytes(vm, args[1])
		if cerr != .None {
			return Mem{}, cerr
		}
		chars = cbytes
	}
	start := 0
	end := len(src)
	if left && len(chars) > 0 {
		for start < end && func_byte_in_set(src[start], chars) {
			start += 1
		}
	}
	if right && len(chars) > 0 {
		for end > start && func_byte_in_set(src[end - 1], chars) {
			end -= 1
		}
	}
	return func_text_result(vm, src[start:end]), .None
}

@(private, require_results)
scalar_replace :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 3 {
		return Mem{}, .Unsupported_Query
	}
	for a in args {
		if a.kind == .Null {
			return Mem{}, .None
		}
	}
	src, err := mem_to_text_bytes(vm, args[0])
	if err != .None {
		return Mem{}, err
	}
	needle, nerr := mem_to_text_bytes(vm, args[1])
	if nerr != .None {
		return Mem{}, nerr
	}
	repl, rerr := mem_to_text_bytes(vm, args[2])
	if rerr != .None {
		return Mem{}, rerr
	}
	if len(needle) == 0 {
		return func_text_result(vm, src), .None
	}
	count := 0
	pos := 0
	for pos + len(needle) <= len(src) {
		if compare_bytes(src[pos:pos + len(needle)], needle) == 0 {
			count += 1
			pos += len(needle)
		} else {
			pos += 1
		}
	}
	if count == 0 {
		return func_text_result(vm, src), .None
	}
	out_len := len(src) - count * len(needle) + count * len(repl)
	dst, aerr := vm_scratch_bytes(vm, out_len)
	if aerr != .None {
		return Mem{}, aerr
	}
	out_pos := 0
	in_pos := 0
	for in_pos < len(src) {
		if in_pos + len(needle) <= len(src) &&
			compare_bytes(src[in_pos:in_pos + len(needle)], needle) == 0 {
			copy(dst[out_pos:], repl)
			out_pos += len(repl)
			in_pos += len(needle)
		} else {
			dst[out_pos] = src[in_pos]
			out_pos += 1
			in_pos += 1
		}
	}
	return func_text_result(vm, dst[:out_pos]), .None
}

@(private, require_results)
scalar_instr :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 2 {
		return Mem{}, .Unsupported_Query
	}
	if args[0].kind == .Null || args[1].kind == .Null {
		return Mem{}, .None
	}
	blob_mode := args[0].kind == .Blob && args[1].kind == .Blob
	hay, err := mem_to_text_bytes(vm, args[0])
	if err != .None {
		return Mem{}, err
	}
	need, nerr := mem_to_text_bytes(vm, args[1])
	if nerr != .None {
		return Mem{}, nerr
	}
	if len(need) == 0 {
		return Mem{kind = .Int, i = 1}, .None
	}
	if len(need) <= len(hay) {
		for i in 0 ..= len(hay) - len(need) {
			if compare_bytes(hay[i:i + len(need)], need) == 0 {
				if blob_mode {
					return Mem{kind = .Int, i = i64(i + 1)}, .None
				}
				return Mem{kind = .Int, i = i64(func_utf8_count(hay[:i]) + 1)}, .None
			}
		}
	}
	return Mem{kind = .Int, i = 0}, .None
}

@(private, require_results)
append_hex_bytes :: proc(dst: []u8, src: []u8) -> int {
	digits := "0123456789ABCDEF"
	out := 0
	for b in src {
		if out + 2 > len(dst) {
			break
		}
		dst[out] = digits[b >> 4]
		dst[out + 1] = digits[b & 0x0f]
		out += 2
	}
	return out
}

@(private, require_results)
scalar_hex :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 1 {
		return Mem{}, .Unsupported_Query
	}
	if args[0].kind == .Null {
		return func_text_result(vm, nil), .None
	}
	src, err := mem_to_text_bytes(vm, args[0])
	if err != .None {
		return Mem{}, err
	}
	if len(src) == 0 {
		return func_text_result(vm, nil), .None
	}
	dst, aerr := vm_scratch_bytes(vm, len(src) * 2)
	if aerr != .None {
		return Mem{}, aerr
	}
	n := append_hex_bytes(dst, src)
	return func_text_result(vm, dst[:n]), .None
}

@(private, require_results)
scalar_quote :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 1 {
		return Mem{}, .Unsupported_Query
	}
	m := args[0]
	switch m.kind {
	case .Null:
		return Mem{kind = .Text, bytes = string_as_bytes("NULL")}, .None
	case .Int:
		buf, err := vm_scratch_bytes(vm, 24)
		if err != .None {
			return Mem{}, err
		}
		out := write_i64_bytes(buf, m.i)
		return Mem{kind = .Text, bytes = out}, .None
	case .Real:
		buf, err := vm_scratch_bytes(vm, 64)
		if err != .None {
			return Mem{}, err
		}
		out := format_real_into(buf, m.r)
		return Mem{kind = .Text, bytes = out}, .None
	case .Text:
		dst, err := vm_scratch_bytes(vm, len(m.bytes) + 2 + 1)
		if err != .None {
			return Mem{}, err
		}
		out := 0
		dst[out] = '\''
		out += 1
		for b in m.bytes {
			if b == '\'' {
				dst[out] = '\''
				dst[out + 1] = '\''
				out += 2
			} else {
				dst[out] = b
				out += 1
			}
		}
		dst[out] = '\''
		out += 1
		return Mem{kind = .Text, bytes = dst[:out]}, .None
	case .Blob:
		dst, err := vm_scratch_bytes(vm, len(m.bytes) * 2 + 3)
		if err != .None {
			return Mem{}, err
		}
		dst[0] = 'X'
		dst[1] = '\''
		out := 2 + append_hex_bytes(dst[2:], m.bytes)
		dst[out] = '\''
		out += 1
		return Mem{kind = .Text, bytes = dst[:out]}, .None
	}
	return Mem{}, .None
}

@(private, require_results)
scalar_minmax :: proc(args: []Mem, want_max: bool) -> (Mem, Error) {
	if len(args) < 2 {
		return Mem{}, .Unsupported_Query
	}
	for a in args {
		if a.kind == .Null {
			return Mem{}, .None
		}
	}
	best := args[0]
	for i in 1 ..< len(args) {
		cmp := sqlite_compare(args[i], best)
		if want_max {
			if cmp > 0 {
				best = args[i]
			}
		} else {
			if cmp < 0 {
				best = args[i]
			}
		}
	}
	return best, .None
}

@(private, require_results)
scalar_round :: proc(vm: ^VDBE, args: []Mem) -> (Mem, Error) {
	if len(args) != 1 && len(args) != 2 {
		return Mem{}, .Unsupported_Query
	}
	if args[0].kind == .Null {
		return Mem{}, .None
	}
	n: i64 = 0
	if len(args) == 2 {
		if args[1].kind == .Null {
			return Mem{}, .None
		}
		n = mem_to_i64(args[1])
	}
	if n < 0 {
		n = 0
	}
	if n > 30 {
		n = 30
	}
	x := mem_to_f64(args[0])
	scale := math.pow(10.0, f64(n))
	scaled := x * scale
	rounded: f64
	if scaled >= 0 {
		rounded = math.floor(scaled + 0.5)
	} else {
		rounded = math.ceil(scaled - 0.5)
	}
	return Mem{kind = .Real, r = rounded / scale}, .None
}

@(private, require_results)
normalize_limit_value :: proc(m: Mem, is_offset: bool) -> (Mem, Error) {
	value := m
	if m.kind == .Text || m.kind == .Blob {
		if m.kind == .Blob {
			return Mem{}, .Type_Mismatch
		}
		trimmed := bytes_as_string(m.bytes)
		_ = trimmed
		lo := 0
		hi := len(m.bytes)
		for lo < hi && is_ascii_space(m.bytes[lo]) {
			lo += 1
		}
		for hi > lo && is_ascii_space(m.bytes[hi - 1]) {
			hi -= 1
		}
		converted, ok := text_full_numeric(m.bytes[lo:hi])
		if !ok {
			return Mem{}, .Type_Mismatch
		}
		value = converted
	}
	if value.kind == .Null {
		return Mem{}, .Type_Mismatch
	}
	if value.kind == .Real {
		if math.is_nan(value.r) || value.r != math.trunc(value.r) {
			return Mem{}, .Type_Mismatch
		}
		if value.r < -9223372036854775808.0 || value.r >= 9223372036854775808.0 {
			return Mem{}, .Type_Mismatch
		}
		value = Mem{kind = .Int, i = i64(value.r)}
	}
	if value.kind != .Int {
		return Mem{}, .Type_Mismatch
	}
	if is_offset {
		if value.i < 0 {
			return Mem{kind = .Int, i = 0}, .None
		}
		return value, .None
	}
	if value.i < 0 {
		return Mem{kind = .Int, i = -1}, .None
	}
	return value, .None
}

@(private, require_results)
call_scalar :: proc(vm: ^VDBE, name: string, args: []Mem) -> (result: Mem, err: Error) {
	if catalog_eq_fold(name, "abs") {
		return scalar_abs(vm, args)
	}
	if catalog_eq_fold(name, "length") {
		return scalar_length(vm, args)
	}
	if catalog_eq_fold(name, "lower") {
		return scalar_case_map(vm, args, false)
	}
	if catalog_eq_fold(name, "upper") {
		return scalar_case_map(vm, args, true)
	}
	if catalog_eq_fold(name, "substr") || catalog_eq_fold(name, "substring") {
		return scalar_substr(vm, args)
	}
	if catalog_eq_fold(name, "coalesce") || catalog_eq_fold(name, "ifnull") {
		return scalar_coalesce(args)
	}
	if catalog_eq_fold(name, "nullif") {
		return scalar_nullif(args)
	}
	if catalog_eq_fold(name, "typeof") {
		return scalar_typeof(args)
	}
	if catalog_eq_fold(name, "trim") {
		return scalar_trim(vm, args, true, true)
	}
	if catalog_eq_fold(name, "ltrim") {
		return scalar_trim(vm, args, true, false)
	}
	if catalog_eq_fold(name, "rtrim") {
		return scalar_trim(vm, args, false, true)
	}
	if catalog_eq_fold(name, "replace") {
		return scalar_replace(vm, args)
	}
	if catalog_eq_fold(name, "instr") {
		return scalar_instr(vm, args)
	}
	if catalog_eq_fold(name, "hex") {
		return scalar_hex(vm, args)
	}
	if catalog_eq_fold(name, "quote") {
		return scalar_quote(vm, args)
	}
	if catalog_eq_fold(name, "min") {
		return scalar_minmax(args, false)
	}
	if catalog_eq_fold(name, "max") {
		return scalar_minmax(args, true)
	}
	if catalog_eq_fold(name, "round") {
		return scalar_round(vm, args)
	}
	if catalog_eq_fold(name, "__limit") {
		if len(args) != 1 {
			return Mem{}, .Unsupported_Query
		}
		return normalize_limit_value(args[0], false)
	}
	if catalog_eq_fold(name, "__offset") {
		if len(args) != 1 {
			return Mem{}, .Unsupported_Query
		}
		return normalize_limit_value(args[0], true)
	}
	return Mem{}, .Unsupported_Query
}
