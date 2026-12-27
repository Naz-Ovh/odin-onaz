// Test helper: random JSON values shaped by the rules, for the acceptance tests.
package schema_export

import "core:mem"
import "core:strconv"
import v "onaz:valo"

Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.state = x
	return x * 0x2545F4914F6CDD1D
}

rng_below :: proc(r: ^Rng, n: int) -> int {
	return int(rng_next(r) >> 33) % n
}

// chance is true about once in `n` calls.
chance :: proc(r: ^Rng, n: int) -> bool {
	return rng_below(r, n) == 0
}

add :: proc(b: ^[dynamic]u8, text: string) {
	append(b, text)
}

add_json_string :: proc(b: ^[dynamic]u8, text: string) {
	append(b, '"')
	for c in transmute([]u8)text {
		switch c {
		case '"':
			add(b, `\"`)
		case '\\':
			add(b, `\\`)
		case '\n':
			add(b, `\n`)
		case:
			append(b, c)
		}
	}
	append(b, '"')
}

// TEXT_POOL holds strings that pass or nearly pass the text rules.
@(rodata)
TEXT_POOL := [?]string {
	"", " ", "a", "ab", "abc", "Ab", "AB", "  ab  ", " a ", "a-b", "a--b", "-a", "a-", "abc-def-1",
	"1.0.0", "1.2.3-alpha.1+build.5", "01.2.3", "1.2", "1.2.3-", "1.2.3-01", "1.2.3+x.y", "0.0.0-0A",
	"deadbeef", "DEADBEEF", "DeadBeef", "12345678", "abcdefgh", "ABCDEFGH", "abcdefgz", "123456789",
	"user@example.com", "a@b.co", "A@B.CO", "a@b", "http://example.com/x?y=1", "https://[::1]:80/", "HTTP://X.COM",
	"550e8400-e29b-41d4-a716-446655440000", "550E8400-E29B-41D4-A716-446655440000", "192.168.0.1", "::1", "1::2",
	"2020-02-29", "2021-02-29", "2020-01-01T10:00:00Z", "2020-01-01t10:00:00z", "2020-01-01 10:00:00+01:00",
	"abxyz", "ab q.q yz", "abq.qyz", "abqxqyz", "ab", "yz", "q.q", "é", "éé", "日本語", "😀😀", "aé日😀", "ééééé",
	"x", "y", "yes", "no", "red", "green", "blue", "Red", "RED",
}

@(rodata)
ALPHABET := [?]string{"a", "b", "Z", "7", " ", "-", ".", "é", "日", "😀", "@", "q", "y", "z", "A", "f"}

@(rodata)
NUMBER_POOL := [?]string {
	"0", "-0", "0.0", "1", "-1", "2", "5", "6", "10", "11", "100", "120", "1.5", "-1.5", "2.5", "10.5", "10.4999", "0.5",
	"1e2", "1E0", "6.0", "-0.0", "3.0", "-50.5", "-50.4", "-100", "-100.5", "127", "128", "-128", "-129", "255", "256",
	"65535", "65536", "2147483647", "2147483648", "-2147483648", "-2147483649", "4294967295", "4294967296",
	"9223372036854775807", "9223372036854775808", "-9223372036854775808", "-9223372036854775809",
	"1152921504606846976", "1152921504606846975", "18446744073709551610", "18446744073709551615", "18446744073709551616",
	"1e999", "12345678901234567890123",
}

@(rodata)
JUNK_POOL := [?]string{"null", "true", "false", "1", "-2.5", `"x"`, "[]", "{}", `[1]`, `{"a":1}`}

gen_text :: proc(r: ^Rng, b: ^[dynamic]u8) {
	if chance(r, 2) {
		add_json_string(b, TEXT_POOL[rng_below(r, len(TEXT_POOL))])
		return
	}
	text: [dynamic]u8
	defer delete(text)
	for _ in 0 ..< rng_below(r, 15) {
		add(&text, ALPHABET[rng_below(r, len(ALPHABET))])
	}
	add_json_string(b, string(text[:]))
}

add_int :: proc(b: ^[dynamic]u8, value: i64) {
	buf: [24]u8
	text, _ := strconv.write_int(buf[:], value, 10)
	add(b, text)
}

// add_quarter writes a number made of quarters, such as -2.75, which a float holds exactly.
add_quarter :: proc(b: ^[dynamic]u8, quarters: int) {
	fractions := [4]string{"", ".25", ".5", ".75"}
	if quarters < 0 {
		add(b, "-")
	}
	mag := abs(quarters)
	add_int(b, i64(mag / 4))
	add(b, fractions[mag % 4])
}

gen_number :: proc(r: ^Rng, b: ^[dynamic]u8, kind: v.Target_Kind) {
	switch rng_below(r, 6) {
	case 0, 1:
		add(b, NUMBER_POOL[rng_below(r, len(NUMBER_POOL))])
	case 2, 3:
		add_int(b, i64(rng_below(r, 601) - 300))
	case 4:
		add_quarter(b, rng_below(r, 801) - 400)
	case:
		// A whole number next to the limits of the width.
		info := int_info_init(kind)
		pick := [?]i128{info.width_lo, info.width_lo + 1, info.width_hi, info.width_hi - 1, info.width_hi + 1, info.width_lo - 1}
		add_i128(b, pick[rng_below(r, len(pick))])
	}
}

add_i128 :: proc(b: ^[dynamic]u8, value: i128) {
	if value < 0 {
		add(b, "-")
	}
	digits: [40]u8
	n := len(digits)
	mag := u128(value) if value >= 0 else u128(-value)
	for {
		n -= 1
		digits[n] = u8('0' + mag % 10)
		mag /= 10
		if mag == 0 {
			break
		}
	}
	add(b, string(digits[n:]))
}

gen_junk :: proc(r: ^Rng, b: ^[dynamic]u8) {
	add(b, JUNK_POOL[rng_below(r, len(JUNK_POOL))])
}

gen_scalar :: proc(r: ^Rng, b: ^[dynamic]u8, class: Scalar_Class, kind: v.Target_Kind) {
	switch class {
	case .String:
		gen_text(r, b)
	case .Bool:
		add(b, "true" if chance(r, 2) else "false")
	case .Signed, .Unsigned, .Float:
		gen_number(r, b, kind)
	case .None:
		gen_junk(r, b)
	}
}

// elem_of returns the class and kind of the elements of a primitive array field.
elem_of :: proc(f: ^v.Field) -> (Scalar_Class, v.Target_Kind) {
	if f.kind != .Array_Of_Pure {
		kind := array_elem_kind(f.kind)
		return scalar_class(kind), kind
	}
	switch _ in f.spec {
	case v.Str_Array_Spec:
		return .String, .String
	case v.Int_Array_Spec:
		return .Signed, .I64
	case v.Uint_Array_Spec:
		return .Unsigned, .U64
	case v.Float_Array_Spec:
		return .Float, .F64
	case v.Bool_Array_Spec:
		return .Bool, .Bool
	case v.Str_Spec, v.Int_Spec, v.Uint_Spec, v.Float_Spec, v.Bool_Spec, v.Object_Spec, v.Array_Of_Spec:
	}
	return .None, .None
}

// gen_value writes a random JSON value for the field: mostly the right shape, sometimes not.
gen_value :: proc(r: ^Rng, b: ^[dynamic]u8, f: ^v.Field) {
	if chance(r, 12) {
		gen_junk(r, b)
		return
	}
	class := scalar_class(f.kind)
	switch {
	case class != .None:
		gen_scalar(r, b, class, f.kind)
	case f.kind == .Object:
		spec, _ := &f.spec.(v.Object_Spec)
		gen_object(r, b, spec.children)
	case f.kind == .Array_Of_Slice || f.kind == .Array_Of_Dyn:
		gen_items(r, b, &f.spec.(v.Array_Of_Spec))
	case:
		elem_class, elem_kind := elem_of(f)
		count := rng_below(r, 6)
		if is_fixed_array(f.kind) {
			count = f.fixed_len + (rng_below(r, 3) - 1 if chance(r, 4) else 0)
		}
		add(b, "[")
		for i in 0 ..< count {
			if i > 0 {
				add(b, ",")
			}
			if chance(r, 14) {
				gen_junk(r, b)
			} else {
				gen_scalar(r, b, elem_class, elem_kind)
			}
		}
		add(b, "]")
	}
}

// gen_object writes an object with a random part of the fields and sometimes an unknown name.
gen_object :: proc(r: ^Rng, b: ^[dynamic]u8, fields: []v.Field) {
	add(b, "{")
	first := true
	for &child in fields {
		if chance(r, 6) {
			continue
		}
		if !first {
			add(b, ",")
		}
		first = false
		add_json_string(b, child.name)
		add(b, ":")
		gen_value(r, b, &child)
	}
	if chance(r, 8) {
		if !first {
			add(b, ",")
		}
		add(b, `"unknown":1`)
	}
	add(b, "}")
}

// gen_items writes an array of objects for an `array_of` field.
gen_items :: proc(r: ^Rng, b: ^[dynamic]u8, spec: ^v.Array_Of_Spec) {
	item, aerr := mem.alloc_bytes(max(spec.elem_size, 1), spec.elem_align)
	defer {
		_ = mem.free_bytes(item)
	}
	buf := make([]v.Field, ITEM_FIELDS)
	defer delete(buf)
	children: []v.Field
	if aerr == nil {
		children = spec.bind_trampoline(raw_data(item), spec.bind_fn, buf)
	}
	add(b, "[")
	for i in 0 ..< rng_below(r, 4) {
		if i > 0 {
			add(b, ",")
		}
		if chance(r, 14) {
			gen_junk(r, b)
		} else {
			gen_object(r, b, children)
		}
	}
	add(b, "]")
}
