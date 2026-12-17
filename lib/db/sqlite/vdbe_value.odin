// SQLite value comparison, coercion, affinity, CAST, LIKE and GLOB.
package sqlite

import "core:math"
import "core:strconv"

@(private, require_results)
mem_from_value :: proc(v: Value) -> Mem {
	switch x in v {
	case nil:
		return Mem{}
	case i64:
		return Mem{kind = .Int, i = x}
	case f64:
		return Mem{kind = .Real, r = x}
	case string:
		return Mem{kind = .Text, bytes = string_as_bytes(x)}
	case []u8:
		return Mem{kind = .Blob, bytes = x}
	}
	return Mem{}
}

@(private, require_results)
mem_as_owned_deep :: proc(vm: ^VDBE, m: Mem) -> (Mem, Error) {
	if m.kind != .Text && m.kind != .Blob {
		return m, .None
	}
	if len(m.bytes) == 0 {
		return Mem{kind = m.kind}, .None
	}
	copied, err := vm_exec_bytes(vm, len(m.bytes))
	if err != .None {
		return m, err
	}
	copy(copied, m.bytes)
	return Mem{kind = m.kind, bytes = copied}, .None
}

@(private, require_results)
mem_is_numeric :: proc(m: Mem) -> bool {
	return m.kind == .Int || m.kind == .Real
}

@(private, require_results)
mem_storage_rank :: proc(m: Mem) -> int {
	switch m.kind {
	case .Null:
		return 0
	case .Int, .Real:
		return 1
	case .Text:
		return 2
	case .Blob:
		return 3
	}
	return 0
}

@(private, require_results)
compare_i64_f64 :: proc(i: i64, r: f64) -> int {
	if math.is_nan(r) {
		return 1
	}
	if r < -9223372036854775808.0 {
		return 1
	}
	if r >= 9223372036854775808.0 {
		return -1
	}
	if r == -9223372036854775808.0 {
		if i == min(i64) {
			return 0
		}
		return 1
	}
	yi := i64(r)
	if i < yi {
		return -1
	}
	if i > yi {
		return 1
	}
	frac := r - f64(yi)
	if frac > 0 {
		return -1
	}
	if frac < 0 {
		return 1
	}
	return 0
}

@(private, require_results)
compare_bytes :: proc(a, b: []u8) -> int {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	if len(a) < len(b) {
		return -1
	}
	if len(a) > len(b) {
		return 1
	}
	return 0
}

// sqlite_compare orders values by SQLite storage class then value.
@(private, require_results)
sqlite_compare :: proc(a, b: Mem) -> int {
	ra := mem_storage_rank(a)
	rb := mem_storage_rank(b)
	if ra < rb {
		return -1
	}
	if ra > rb {
		return 1
	}
	if a.kind == .Null {
		return 0
	}
	if mem_is_numeric(a) && mem_is_numeric(b) {
		if a.kind == .Int && b.kind == .Int {
			if a.i < b.i {
				return -1
			}
			if a.i > b.i {
				return 1
			}
			return 0
		}
		if a.kind == .Real && b.kind == .Real {
			if a.r < b.r {
				return -1
			}
			if a.r > b.r {
				return 1
			}
			return 0
		}
		if a.kind == .Int {
			return compare_i64_f64(a.i, b.r)
		}
		return -compare_i64_f64(b.i, a.r)
	}
	return compare_bytes(a.bytes, b.bytes)
}

@(private, require_results)
is_ascii_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v'
}

@(private, require_results)
fold_ascii_byte :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

// scan_number_prefix returns the end of a decimal numeric prefix.
@(private, require_results)
scan_number_prefix :: proc(data: []u8, allow_float: bool) -> (start, end: int, has_float: bool) {
	pos := 0
	for pos < len(data) && is_ascii_space(data[pos]) {
		pos += 1
	}
	start = pos
	if pos < len(data) && (data[pos] == '+' || data[pos] == '-') {
		pos += 1
	}
	digits := 0
	for pos < len(data) && data[pos] >= '0' && data[pos] <= '9' {
		pos += 1
		digits += 1
	}
	has_float = false
	if allow_float {
		if pos < len(data) && data[pos] == '.' {
			dot_pos := pos
			pos += 1
			frac_digits := 0
			for pos < len(data) && data[pos] >= '0' && data[pos] <= '9' {
				pos += 1
				frac_digits += 1
			}
			if digits > 0 || frac_digits > 0 {
				has_float = true
			} else {
				pos = dot_pos
			}
		}
		if digits > 0 || has_float {
			if pos < len(data) && (data[pos] == 'e' || data[pos] == 'E') {
				exp_pos := pos
				pos += 1
				if pos < len(data) && (data[pos] == '+' || data[pos] == '-') {
					pos += 1
				}
				exp_digits := 0
				for pos < len(data) && data[pos] >= '0' && data[pos] <= '9' {
					pos += 1
					exp_digits += 1
				}
				if exp_digits > 0 {
					has_float = true
				} else {
					pos = exp_pos
				}
			}
		}
	}
	if digits == 0 && !has_float {
		return start, start, false
	}
	return start, pos, has_float
}

@(private, require_results)
parse_i64_decimal_saturate :: proc(s: string) -> (value: i64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	pos := 0
	neg := false
	if s[pos] == '+' {
		pos += 1
	} else if s[pos] == '-' {
		neg = true
		pos += 1
	}
	if pos >= len(s) {
		return 0, false
	}
	acc: u64
	limit := u64(max(i64))
	if neg {
		limit = u64(max(i64)) + 1
	}
	overflow := false
	for i in pos ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if acc > (limit - d) / 10 {
			overflow = true
			acc = limit
		} else if !overflow {
			acc = acc * 10 + d
		}
	}
	if overflow {
		if neg {
			return min(i64), true
		}
		return max(i64), true
	}
	if neg {
		if acc == u64(max(i64)) + 1 {
			return min(i64), true
		}
		return -i64(acc), true
	}
	return i64(acc), true
}

@(private, require_results)
parse_prefix_number :: proc(data: []u8, allow_float: bool) -> Mem {
	start, end, has_float := scan_number_prefix(data, allow_float)
	if end <= start {
		return Mem{kind = .Int, i = 0}
	}
	text := bytes_as_string(data[start:end])
	if !has_float {
		val, ok := parse_i64_decimal_saturate(text)
		if ok && len(text) <= 19 {
			// Reject values that saturated from overflow below.
			if !(val == max(i64) && text != "9223372036854775807") &&
				!(val == min(i64) && text != "-9223372036854775808") {
				return Mem{kind = .Int, i = val}
			}
		}
		f, fok := strconv.parse_f64(text)
		if fok {
			return Mem{kind = .Real, r = f}
		}
		return Mem{kind = .Int, i = val}
	}
	f, fok := strconv.parse_f64(text)
	if !fok {
		return Mem{kind = .Real}
	}
	return Mem{kind = .Real, r = f}
}

@(private, require_results)
text_full_numeric :: proc(data: []u8) -> (Mem, bool) {
	lo := 0
	hi := len(data)
	for lo < hi && is_ascii_space(data[lo]) {
		lo += 1
	}
	for hi > lo && is_ascii_space(data[hi - 1]) {
		hi -= 1
	}
	if lo >= hi {
		return Mem{}, false
	}
	view := data[lo:hi]
	start, end, has_float := scan_number_prefix(view, true)
	if start != 0 || end != len(view) {
		return Mem{}, false
	}
	text := bytes_as_string(view)
	if !has_float {
		val, ok := parse_i64_decimal_saturate(text)
		if ok && len(text) <= 19 {
			if val != max(i64) || text == "9223372036854775807" {
				if val != min(i64) || text == "-9223372036854775808" {
					return Mem{kind = .Int, i = val}, true
				}
			}
		}
		f, fok := strconv.parse_f64(text)
		if !fok {
			return Mem{}, false
		}
		return Mem{kind = .Real, r = f}, true
	}
	f, fok := strconv.parse_f64(text)
	if !fok {
		return Mem{}, false
	}
	if f == math.trunc(f) && f >= -9223372036854775808.0 && f < 9223372036854775808.0 {
		return Mem{kind = .Int, i = i64(f)}, true
	}
	return Mem{kind = .Real, r = f}, true
}

@(private, require_results)
mem_to_i64 :: proc(m: Mem) -> i64 {
	switch m.kind {
	case .Null, .Text, .Blob:
		if m.kind == .Null {
			return 0
		}
		parsed := parse_prefix_number(m.bytes, true)
		return mem_to_i64(parsed)
	case .Int:
		return m.i
	case .Real:
		r := m.r
		if math.is_nan(r) {
			return 0
		}
		if r >= 9223372036854775808.0 {
			return max(i64)
		}
		if r <= -9223372036854775808.0 {
			return min(i64)
		}
		return i64(r)
	}
	return 0
}

@(private, require_results)
mem_to_f64 :: proc(m: Mem) -> f64 {
	switch m.kind {
	case .Null:
		return 0
	case .Int:
		return f64(m.i)
	case .Real:
		return m.r
	case .Text, .Blob:
		parsed := parse_prefix_number(m.bytes, true)
		return mem_to_f64(parsed)
	}
	return 0
}

// mem_numeric_operand applies SQLite numeric coercion for arithmetic.
@(private, require_results)
mem_numeric_operand :: proc(m: Mem) -> Mem {
	switch m.kind {
	case .Null:
		return Mem{}
	case .Int, .Real:
		return m
	case .Text, .Blob:
		return parse_prefix_number(m.bytes, true)
	}
	return Mem{}
}

@(private, require_results)
mem_is_true :: proc(m: Mem) -> bool {
	switch m.kind {
	case .Null:
		return false
	case .Int:
		return m.i != 0
	case .Real:
		return m.r != 0.0
	case .Text, .Blob:
		parsed := parse_prefix_number(m.bytes, true)
		if parsed.kind == .Int {
			return parsed.i != 0
		}
		return parsed.r != 0.0
	}
	return false
}

@(private, require_results)
write_i64_bytes :: proc(buf: []u8, value: i64) -> []u8 {
	pos := len(buf)
	v := value
	neg := v < 0
	var_mag: u64
	if neg {
		var_mag = u64(-(v + 1)) + 1
	} else {
		var_mag = u64(v)
	}
	if var_mag == 0 {
		pos -= 1
		buf[pos] = '0'
	} else {
		for var_mag > 0 && pos > 0 {
			pos -= 1
			buf[pos] = u8('0' + var_mag % 10)
			var_mag /= 10
		}
	}
	if neg && pos > 0 {
		pos -= 1
		buf[pos] = '-'
	}
	return buf[pos:]
}

@(private, require_results)
format_real_into :: proc(buf: []u8, value: f64) -> []u8 {
	if math.is_nan(value) {
		copy(buf[:4], []u8{0x00, 0x00, 0x00, 0x00})
		return buf[:0]
	}
	tmp: [128]u8
	text, ok := strconv.write_float(tmp[:], value, 'g', 15, 64, {})
	if !ok || len(text) == 0 {
		return buf[:0]
	}
	start := 0
	if len(text) > 0 && text[0] == '+' {
		start = 1
	}
	body := text[start:]
	out := 0
	has_dot := false
	exp_pos := -1
	for i in 0 ..< len(body) {
		c := body[i]
		if c == '.' {
			has_dot = true
		}
		if (c == 'e' || c == 'E') && exp_pos < 0 {
			exp_pos = i
		}
	}
	if exp_pos >= 0 && !has_dot {
		for i in 0 ..< exp_pos {
			if out < len(buf) {
				buf[out] = body[i]
				out += 1
			}
		}
		if out + 2 > len(buf) {
			return buf[:out]
		}
		buf[out] = '.'
		buf[out + 1] = '0'
		out += 2
		for i in exp_pos ..< len(body) {
			if out < len(buf) {
				buf[out] = body[i]
				out += 1
			}
		}
		return buf[:out]
	}
	for i in 0 ..< len(body) {
		if out < len(buf) {
			buf[out] = body[i]
			out += 1
		}
	}
	if !has_dot && exp_pos < 0 {
		if out + 2 <= len(buf) {
			buf[out] = '.'
			buf[out + 1] = '0'
			out += 2
		}
	}
	return buf[:out]
}

@(private, require_results)
mem_to_text_bytes :: proc(vm: ^VDBE, m: Mem) -> ([]u8, Error) {
	switch m.kind {
	case .Null:
		return nil, .None
	case .Text, .Blob:
		return m.bytes, .None
	case .Int:
		buf, err := vm_scratch_bytes(vm, 24)
		if err != .None {
			return nil, err
		}
		return write_i64_bytes(buf, m.i), .None
	case .Real:
		buf, err := vm_scratch_bytes(vm, 64)
		if err != .None {
			return nil, err
		}
		return format_real_into(buf, m.r), .None
	}
	return nil, .None
}

@(private, require_results)
mem_to_text_string :: proc(vm: ^VDBE, m: Mem) -> string {
	b, err := mem_to_text_bytes(vm, m)
	if err != .None {
		return ""
	}
	return bytes_as_string(b)
}

@(private, require_results)
mem_apply_affinity :: proc(vm: ^VDBE, m: Mem, affinity: Affinity) -> (Mem, Error) {
	if m.kind == .Null || affinity == .None {
		return m, .None
	}
	if affinity == .Text {
		if m.kind == .Int || m.kind == .Real {
			b, err := mem_to_text_bytes(vm, m)
			if err != .None {
				return m, err
			}
			return Mem{kind = .Text, bytes = b}, .None
		}
		return m, .None
	}
	if m.kind == .Text {
		if converted, ok := text_full_numeric(m.bytes); ok {
			return converted, .None
		}
	}
	return m, .None
}

@(private, require_results)
mem_cast_value :: proc(
	vm: ^VDBE,
	m: Mem,
	type_name: string,
	is_affinity: bool,
) -> (Mem, Error) {
	if is_affinity {
		aff := catalog_affinity(type_name)
		return mem_apply_affinity(vm, m, aff)
	}
	target := catalog_affinity(type_name)
	if m.kind == .Null {
		return m, .None
	}
	#partial switch target {
	case .Integer:
		return Mem{kind = .Int, i = mem_to_i64(m)}, .None
	case .Real:
		return Mem{kind = .Real, r = mem_to_f64(m)}, .None
	case .Text:
		if m.kind == .Text {
			return m, .None
		}
		if m.kind == .Blob {
			return Mem{kind = .Text, bytes = m.bytes}, .None
		}
		b, err := mem_to_text_bytes(vm, m)
		if err != .None {
			return m, err
		}
		return Mem{kind = .Text, bytes = b}, .None
	case .Numeric:
		if m.kind == .Int || m.kind == .Real {
			return m, .None
		}
		parsed := parse_prefix_number(m.bytes, true)
		if parsed.kind == .Real {
			f := parsed.r
			if !math.is_nan(f) && f == math.trunc(f) &&
				f >= -9223372036854775808.0 && f < 9223372036854775808.0 {
				return Mem{kind = .Int, i = i64(f)}, .None
			}
		}
		return parsed, .None
	case .None:
		if m.kind == .Blob {
			return m, .None
		}
		if m.kind == .Text {
			return Mem{kind = .Blob, bytes = m.bytes}, .None
		}
		b, err := mem_to_text_bytes(vm, m)
		if err != .None {
			return m, err
		}
		return Mem{kind = .Blob, bytes = b}, .None
	}
	return m, .None
}

