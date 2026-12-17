// SQL runtime values, comparisons, coercions, arithmetic and tiny functions.
package turso

import "base:intrinsics"
import "core:math"
import "core:strconv"

Mem_Kind :: enum u8 {
	Null,
	Int,
	Real,
	Text,
	Blob,
}

// Mem is one runtime SQL value; bytes borrow or point at statement storage.
Mem :: struct {
	kind:  Mem_Kind,
	i:     i64,
	r:     f64,
	bytes: []u8,
}

Column_Type :: enum u8 {
	Null,
	Integer,
	Real,
	Text,
	Blob,
}

Step_Result :: enum u8 {
	Row,
	Done,
}

mem_null :: proc() -> Mem { return Mem{kind = .Null} }
mem_int :: proc(v: i64) -> Mem { return Mem{kind = .Int, i = v} }
mem_real :: proc(v: f64) -> Mem { return Mem{kind = .Real, r = v} }
mem_text_str :: proc(s: string) -> Mem { return Mem{kind = .Text, bytes = transmute([]u8)s} }
mem_text :: proc(b: []u8) -> Mem { return Mem{kind = .Text, bytes = b} }
mem_blob :: proc(b: []u8) -> Mem { return Mem{kind = .Blob, bytes = b} }

@(require_results)
mem_from_value :: proc(v: Value) -> Mem {
	switch x in v {
	case nil:
		return mem_null()
	case i64:
		return mem_int(x)
	case f64:
		return mem_real(x)
	case string:
		return mem_text_str(x)
	case []u8:
		return mem_blob(x)
	}
	return mem_null()
}

@(require_results)
value_from_mem :: proc(m: Mem) -> Value {
	switch m.kind {
	case .Null:
		return nil
	case .Int:
		return m.i
	case .Real:
		return m.r
	case .Text:
		return string(m.bytes)
	case .Blob:
		return m.bytes
	}
	return nil
}

@(require_results)
mem_as_string :: proc(b: []u8) -> string {
	return string(b)
}

@(require_results)
mem_text_bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private = "package", require_results)
_mem_trim_slice :: proc(b: []u8) -> []u8 {
	lo := 0
	hi := len(b)
	for lo < hi && (b[lo] == ' ' || b[lo] == '\t' || b[lo] == '\n' || b[lo] == '\r') {
		lo += 1
	}
	for hi > lo && (b[hi - 1] == ' ' || b[hi - 1] == '\t' || b[hi - 1] == '\n' || b[hi - 1] == '\r') {
		hi -= 1
	}
	return b[lo:hi]
}

@(require_results)
mem_to_i64 :: proc(m: Mem) -> i64 {
	switch m.kind {
	case .Null:
		return 0
	case .Int:
		return m.i
	case .Real:
		return i64(m.r)
	case .Text, .Blob:
		s := _mem_trim_slice(m.bytes)
		if len(s) == 0 {
			return 0
		}
		if iv, ok := strconv.parse_i64(string(s)); ok {
			return iv
		}
		if fv, ok := strconv.parse_f64(string(s)); ok {
			return i64(fv)
		}
		return 0
	}
	return 0
}

@(require_results)
mem_to_f64 :: proc(m: Mem) -> f64 {
	switch m.kind {
	case .Null:
		return 0
	case .Int:
		return f64(m.i)
	case .Real:
		return m.r
	case .Text, .Blob:
		s := _mem_trim_slice(m.bytes)
		if len(s) == 0 {
			return 0
		}
		if fv, ok := strconv.parse_f64(string(s)); ok {
			return fv
		}
		if iv, ok := strconv.parse_i64(string(s)); ok {
			return f64(iv)
		}
		return 0
	}
	return 0
}

@(require_results)
mem_truth :: proc(m: Mem) -> i32 {
	switch m.kind {
	case .Null:
		return -1
	case .Int:
		return 1 if m.i != 0 else 0
	case .Real:
		return 1 if m.r != 0 else 0
	case .Text, .Blob:
		s := _mem_trim_slice(m.bytes)
		if len(s) == 0 {
			return 0
		}
		if fv, ok := strconv.parse_f64(string(s)); ok {
			return 1 if fv != 0 else 0
		}
		return 1
	}
	return 0
}

@(private = "package", require_results)
_mem_try_numeric :: proc(m: Mem) -> (n: Mem, ok: bool) {
	switch m.kind {
	case .Int, .Real:
		return m, true
	case .Text:
		s := _mem_trim_slice(m.bytes)
		if len(s) == 0 {
			return m, false
		}
		if iv, iok := strconv.parse_i64(string(s)); iok {
			return mem_int(iv), true
		}
		if fv, fok := strconv.parse_f64(string(s)); fok {
			return mem_real(fv), true
		}
		return m, false
	case .Null, .Blob:
		return m, false
	}
	return m, false
}

@(private = "package", require_results)
_mem_type_rank :: proc(m: Mem) -> int {
	#partial switch m.kind {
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

// mem_compare orders values for ORDER BY and grouping; NULL sorts first.
@(require_results)
mem_compare :: proc(a, b: Mem) -> int {
	if a.kind == .Null && b.kind == .Null {
		return 0
	}
	if a.kind == .Null {
		return -1
	}
	if b.kind == .Null {
		return 1
	}
	na, aok := _mem_try_numeric(a)
	nb, bok := _mem_try_numeric(b)
	if aok && bok {
		if na.kind == .Int && nb.kind == .Int {
			return -1 if na.i < nb.i else (1 if na.i > nb.i else 0)
		}
		fa := mem_to_f64(na)
		fb := mem_to_f64(nb)
		return -1 if fa < fb else (1 if fa > fb else 0)
	}
	ra := _mem_type_rank(a)
	rb := _mem_type_rank(b)
	if ra != rb {
		return -1 if ra < rb else 1
	}
	if a.kind == .Blob || a.kind == .Text {
		ab := a.bytes
		bb := b.bytes
		n := min(len(ab), len(bb))
		for i in 0 ..< n {
			if ab[i] != bb[i] {
				return -1 if ab[i] < bb[i] else 1
			}
		}
		return -1 if len(ab) < len(bb) else (1 if len(ab) > len(bb) else 0)
	}
	return 0
}

@(require_results)
mem_equal :: proc(a, b: Mem) -> bool {
	if a.kind == .Null || b.kind == .Null {
		return a.kind == .Null && b.kind == .Null
	}
	return mem_compare(a, b) == 0
}

@(require_results)
mem_apply_affinity :: proc(m: Mem, affinity: Affinity) -> Mem {
	if m.kind == .Null || affinity == .None {
		return m
	}
	if affinity == .Text {
		if m.kind == .Int || m.kind == .Real {
			return m
		}
		return m
	}
	if m.kind == .Text {
		n, ok := _mem_try_numeric(m)
		if !ok {
			return m
		}
		if affinity == .Integer && n.kind == .Real {
			return mem_int(i64(n.r))
		}
		if affinity == .Real && n.kind == .Int {
			return mem_real(f64(n.i))
		}
		return n
	}
	if affinity == .Real && m.kind == .Int {
		return mem_real(f64(m.i))
	}
	return m
}

@(require_results)
mem_text_buffer :: proc(m: Mem, buf: []u8) -> (string, bool) {
	switch m.kind {
	case .Null:
		return "", true
	case .Int:
		s, ok := strconv.write_int(buf, m.i, 10)
		return s, ok
	case .Real:
		s, ok := strconv.write_float(buf, m.r, 'g', -1, 64, {})
		return s, ok
	case .Text, .Blob:
		return string(m.bytes), true
	}
	return "", true
}

@(require_results)
mem_add :: proc(a, b: Mem) -> (Mem, Error) {
	if a.kind == .Null || b.kind == .Null {
		return mem_null(), .None
	}
	na, aok := _mem_try_numeric(a)
	nb, bok := _mem_try_numeric(b)
	if !aok || !bok {
		return mem_real(mem_to_f64(a) + mem_to_f64(b)), .None
	}
	if na.kind == .Int && nb.kind == .Int {
		ovf, overflowed := intrinsics.overflow_add(na.i, nb.i)
		if overflowed {
			return mem_real(f64(na.i) + f64(nb.i)), .None
		}
		return mem_int(ovf), .None
	}
	return mem_real(mem_to_f64(na) + mem_to_f64(nb)), .None
}

@(require_results)
mem_sub :: proc(a, b: Mem) -> (Mem, Error) {
	if a.kind == .Null || b.kind == .Null {
		return mem_null(), .None
	}
	na, aok := _mem_try_numeric(a)
	nb, bok := _mem_try_numeric(b)
	if !aok || !bok {
		return mem_real(mem_to_f64(a) - mem_to_f64(b)), .None
	}
	if na.kind == .Int && nb.kind == .Int {
		res, overflowed := intrinsics.overflow_sub(na.i, nb.i)
		if overflowed {
			return mem_real(f64(na.i) - f64(nb.i)), .None
		}
		return mem_int(res), .None
	}
	return mem_real(mem_to_f64(na) - mem_to_f64(nb)), .None
}

@(require_results)
mem_mul :: proc(a, b: Mem) -> (Mem, Error) {
	if a.kind == .Null || b.kind == .Null {
		return mem_null(), .None
	}
	na, aok := _mem_try_numeric(a)
	nb, bok := _mem_try_numeric(b)
	if !aok || !bok {
		return mem_real(mem_to_f64(a) * mem_to_f64(b)), .None
	}
	if na.kind == .Int && nb.kind == .Int {
		res, overflowed := intrinsics.overflow_mul(na.i, nb.i)
		if overflowed {
			return mem_real(f64(na.i) * f64(nb.i)), .None
		}
		return mem_int(res), .None
	}
	return mem_real(mem_to_f64(na) * mem_to_f64(nb)), .None
}

@(require_results)
mem_div :: proc(a, b: Mem) -> (Mem, Error) {
	if a.kind == .Null || b.kind == .Null {
		return mem_null(), .None
	}
	na, aok := _mem_try_numeric(a)
	nb, bok := _mem_try_numeric(b)
	if !aok || !bok {
		return mem_real(0), .None
	}
	div := mem_to_f64(nb)
	if div == 0 {
		return mem_null(), .None
	}
	if na.kind == .Int && nb.kind == .Int {
		if na.i == min(i64) && nb.i == -1 {
			return mem_real(f64(na.i) / f64(nb.i)), .None
		}
		return mem_int(na.i / nb.i), .None
	}
	return mem_real(mem_to_f64(na) / div), .None
}

@(require_results)
mem_mod :: proc(a, b: Mem) -> (Mem, Error) {
	if a.kind == .Null || b.kind == .Null {
		return mem_null(), .None
	}
	na, aok := _mem_try_numeric(a)
	nb, bok := _mem_try_numeric(b)
	if !aok || !bok {
		return mem_real(0), .None
	}
	if na.kind == .Int && nb.kind == .Int {
		if nb.i == 0 {
			return mem_null(), .None
		}
		if na.i == min(i64) && nb.i == -1 {
			return mem_int(0), .None
		}
		return mem_int(na.i % nb.i), .None
	}
	d := mem_to_f64(nb)
	if d == 0 {
		return mem_null(), .None
	}
	return mem_real(math.mod(mem_to_f64(na), d)), .None
}
