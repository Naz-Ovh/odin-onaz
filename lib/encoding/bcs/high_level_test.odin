// High-level reflection marshal/unmarshal tests: diem/bcs spec struct and enum
// examples, Option, u128/u256, nested round trip through both tiers, a
// Sui ObjectRef-like TransactionData fragment, rollback, and depth limits.
package bcs

import "core:testing"

@(private)
Spec_My_Struct :: struct {
	boolean: bool,
	bytes:   []u8,
	label:   string,
}

@(private)
Spec_Wrapper :: struct {
	inner: Spec_My_Struct,
	name:  string,
}

@(private)
Spec_Enum :: union {
	u16,
	u8,
	string,
}

@(private)
Nested_Inner :: struct {
	flag:  bool,
	id:    u32,
	label: string,
}

@(private)
Nested_Choice :: union {
	u16,
	string,
}

@(private)
Nested_Value :: struct {
	inner:  Nested_Inner,
	values: []u16,
	fixed:  [3]u8,
	opt:    Maybe(u64),
	choice: Nested_Choice,
}

@(private)
Sui_Object_Ref :: struct {
	object_id: [32]u8,
	version:   u64,
	digest:    [32]u8,
}

@(private)
Sui_Tx_Fragment :: struct {
	sender:     [32]u8,
	gas_object: Sui_Object_Ref,
	gas_budget: u64,
}

@(private)
Nest_Node :: struct {
	children: []Nest_Node,
}

@(private)
Union_Box :: struct {
	value: union {
		u8,
		u16,
	},
}

@(private)
Bool_Box :: struct {
	flag: bool,
}

@(test)
test_high_level_spec_struct_and_enum :: proc(t: ^testing.T) {
	s := Spec_My_Struct{boolean = true, bytes = []u8{0xC0, 0xDE}, label = "a"}
	expecting := []u8{1, 2, 0xC0, 0xDE, 1, 'a'}
	s_bytes, serr := marshal(s)
	check_no_err(t, serr)
	defer delete(s_bytes)
	check_bytes(t, s_bytes, expecting)

	w := Spec_Wrapper{inner = s, name = "b"}
	want_wrapper := []u8{1, 2, 0xC0, 0xDE, 1, 'a', 1, 'b'}
	w_bytes, werr := marshal(w)
	check_no_err(t, werr)
	defer delete(w_bytes)
	check_bytes(t, w_bytes, want_wrapper)

	dst: Spec_Wrapper
	uerr := unmarshal(w_bytes, &dst)
	check_no_err(t, uerr)
	testing.expect_value(t, dst.inner.boolean, true)
	check_bytes(t, dst.inner.bytes, []u8{0xC0, 0xDE})
	testing.expect_value(t, dst.inner.label, "a")
	testing.expect_value(t, dst.name, "b")
	delete(dst.inner.bytes)
	delete(dst.inner.label)
	delete(dst.name)

	v0: Spec_Enum = u16(8000)
	v1: Spec_Enum = u8(255)
	v2: Spec_Enum = string("e")
	b0, e0 := marshal(v0)
	check_no_err(t, e0)
	defer delete(b0)
	check_bytes(t, b0, []u8{0, 0x40, 0x1F})
	b1, e1 := marshal(v1)
	check_no_err(t, e1)
	defer delete(b1)
	check_bytes(t, b1, []u8{1, 0xFF})
	b2, e2 := marshal(v2)
	check_no_err(t, e2)
	defer delete(b2)
	check_bytes(t, b2, []u8{2, 1, 'e'})

	got0: Spec_Enum
	check_no_err(t, unmarshal(b0, &got0))
	switch x in got0 {
	case u16:
		testing.expect_value(t, x, u16(8000))
	case u8, string:
		testing.expect(t, false, "unexpected union variant")
	}
	got2: Spec_Enum
	check_no_err(t, unmarshal(b2, &got2))
	switch x in got2 {
	case string:
		testing.expect_value(t, x, "e")
		delete(x)
	case u16, u8:
		testing.expect(t, false, "unexpected union variant")
	}
}

@(test)
test_high_level_options_and_strings :: proc(t: ^testing.T) {
	some: Maybe(u8) = u8(8)
	some_bytes, serr := marshal(some)
	check_no_err(t, serr)
	defer delete(some_bytes)
	check_bytes(t, some_bytes, []u8{1, 8})

	none: Maybe(u8) = nil
	none_bytes, nerr := marshal(none)
	check_no_err(t, nerr)
	defer delete(none_bytes)
	check_bytes(t, none_bytes, []u8{0})

	got_some: Maybe(u8)
	check_no_err(t, unmarshal(some_bytes, &got_some))
	v, ok := got_some.?
	testing.expect(t, ok && v == 8)
	got_none: Maybe(u8)
	check_no_err(t, unmarshal(none_bytes, &got_none))
	_, none_ok := got_none.?
	testing.expect(t, !none_ok)

	opt_str: Maybe(string) = string("hi")
	opt_str_bytes, oerr := marshal(opt_str)
	check_no_err(t, oerr)
	defer delete(opt_str_bytes)
	check_bytes(t, opt_str_bytes, []u8{1, 2, 'h', 'i'})
	got_opt_str: Maybe(string)
	check_no_err(t, unmarshal(opt_str_bytes, &got_opt_str))
	if s, has := got_opt_str.?; has {
		testing.expect_value(t, s, "hi")
		delete(s)
	} else {
		testing.expect(t, false, "expected present option")
	}

	utf8_str := "çå∞≠¢õß∂ƒ∫"
	str_bytes, terr := marshal(utf8_str)
	check_no_err(t, terr)
	defer delete(str_bytes)
	check_bytes(t, str_bytes, []u8{
		24, 0xc3, 0xa7, 0xc3, 0xa5, 0xe2, 0x88, 0x9e, 0xe2, 0x89, 0xa0, 0xc2,
		0xa2, 0xc3, 0xb5, 0xc3, 0x9f, 0xe2, 0x88, 0x82, 0xc6, 0x92, 0xe2, 0x88, 0xab,
	})
	got_str: string
	check_no_err(t, unmarshal(str_bytes, &got_str))
	testing.expect_value(t, got_str, utf8_str)
	delete(got_str)
}

@(test)
test_high_level_u128_u256 :: proc(t: ^testing.T) {
	v128: u128 = 0x0102030405060708090A0B0C0D0E0F10
	b128, err128 := marshal(v128)
	check_no_err(t, err128)
	defer delete(b128)
	want128 := []u8{
		0x10, 0x0F, 0x0E, 0x0D, 0x0C, 0x0B, 0x0A, 0x09,
		0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01,
	}
	check_bytes(t, b128, want128)
	got128: u128
	check_no_err(t, unmarshal(b128, &got128))
	testing.expect_value(t, got128, v128)

	limbs := U256{
		0x0807060504030201,
		0x1817161514131211,
		0x2827262524232221,
		0x3837363534333231,
	}
	b256, err256 := marshal(limbs)
	check_no_err(t, err256)
	defer delete(b256)
	want256: [32]u8
	for li in 0 ..< 4 {
		for bi in 0 ..< 8 {
			want256[li * 8 + bi] = u8(li * 16 + bi + 1)
		}
	}
	check_bytes(t, b256, want256[:])
	got256: U256
	check_no_err(t, unmarshal(b256, &got256))
	testing.expect_value(t, got256, limbs)
}

@(test)
test_nested_roundtrip_both_tiers :: proc(t: ^testing.T) {
	value := Nested_Value{
		inner  = Nested_Inner{flag = true, id = 7, label = "sui"},
		values = []u16{100, 200},
		fixed  = [3]u8{0xAA, 0xBB, 0xCC},
		opt    = u64(42),
		choice = Nested_Choice(u16(0x1234)),
	}
	high_bytes, herr := marshal(value)
	check_no_err(t, herr)
	defer delete(high_bytes)

	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_bool(&e, true))
	check_no_err(t, put_u32(&e, 7))
	check_no_err(t, put_string(&e, "sui"))
	check_no_err(t, put_seq_len(&e, 2))
	check_no_err(t, put_u16(&e, 100))
	check_no_err(t, put_u16(&e, 200))
	check_no_err(t, put_raw(&e, []u8{0xAA, 0xBB, 0xCC}))
	check_no_err(t, put_option_tag(&e, true))
	check_no_err(t, put_u64(&e, 42))
	check_no_err(t, put_variant(&e, 0))
	check_no_err(t, put_u16(&e, 0x1234))
	low_bytes := encoder_bytes(&e)
	check_bytes(t, high_bytes, low_bytes)

	dst: Nested_Value
	check_no_err(t, unmarshal(low_bytes, &dst))
	testing.expect_value(t, dst.inner.flag, true)
	testing.expect_value(t, dst.inner.id, u32(7))
	testing.expect_value(t, dst.inner.label, "sui")
	testing.expect_value(t, len(dst.values), 2)
	if len(dst.values) == 2 {
		testing.expect_value(t, dst.values[0], u16(100))
		testing.expect_value(t, dst.values[1], u16(200))
	}
	testing.expect_value(t, dst.fixed, [3]u8{0xAA, 0xBB, 0xCC})
	ov, has_opt := dst.opt.?
	testing.expect(t, has_opt && ov == 42)
	switch ch in dst.choice {
	case u16:
		testing.expect_value(t, ch, u16(0x1234))
	case string:
		testing.expect(t, false, "unexpected union variant")
	}
	delete(dst.inner.label)
	delete(dst.values)

	d := decoder_init(high_bytes)
	flag, err := get_bool(&d)
	check_no_err(t, err)
	testing.expect(t, flag)
	id, err2 := get_u32(&d)
	check_no_err(t, err2)
	testing.expect_value(t, id, u32(7))
	label, err3 := get_string(&d)
	check_no_err(t, err3)
	testing.expect_value(t, label, "sui")
	n, err4 := get_seq_len(&d)
	check_no_err(t, err4)
	testing.expect_value(t, n, 2)
	v0, err5 := get_u16(&d)
	check_no_err(t, err5)
	v1, err6 := get_u16(&d)
	check_no_err(t, err6)
	testing.expect_value(t, v0, u16(100))
	testing.expect_value(t, v1, u16(200))
	fixed: [3]u8
	check_no_err(t, get_fixed(&d, fixed[:]))
	testing.expect_value(t, fixed, [3]u8{0xAA, 0xBB, 0xCC})
	has, err7 := get_option_tag(&d)
	check_no_err(t, err7)
	testing.expect(t, has)
	opt, err8 := get_u64(&d)
	check_no_err(t, err8)
	testing.expect_value(t, opt, u64(42))
	idx, err9 := get_variant(&d)
	check_no_err(t, err9)
	testing.expect_value(t, idx, u32(0))
	choice, err10 := get_u16(&d)
	check_no_err(t, err10)
	testing.expect_value(t, choice, u16(0x1234))
	check_no_err(t, finish(&d))
}

@(test)
test_sui_object_ref_fragment :: proc(t: ^testing.T) {
	frag: Sui_Tx_Fragment
	for i in 0 ..< 32 {
		frag.sender[i] = u8(i)
		frag.gas_object.object_id[i] = u8(0x20 + i)
		frag.gas_object.digest[i] = u8(0x40 + i)
	}
	frag.gas_object.version = 0x1234
	frag.gas_budget = 1000

	got_bytes, err := marshal(frag)
	check_no_err(t, err)
	defer delete(got_bytes)

	// Hand-computed: 32-byte sender || 32-byte object id ||
	// u64 version LE || 32-byte digest || u64 gas budget LE.
	want: [112]u8
	for i in 0 ..< 32 {
		want[i] = u8(i)
		want[32 + i] = u8(0x20 + i)
		want[72 + i] = u8(0x40 + i)
	}
	want[64] = 0x34
	want[65] = 0x12
	want[104] = 0xE8
	want[105] = 0x03
	check_bytes(t, got_bytes, want[:])

	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_raw(&e, frag.sender[:]))
	check_no_err(t, put_raw(&e, frag.gas_object.object_id[:]))
	check_no_err(t, put_u64(&e, frag.gas_object.version))
	check_no_err(t, put_raw(&e, frag.gas_object.digest[:]))
	check_no_err(t, put_u64(&e, frag.gas_budget))
	check_bytes(t, encoder_bytes(&e), want[:])

	dst: Sui_Tx_Fragment
	check_no_err(t, unmarshal(got_bytes, &dst))
	testing.expect_value(t, dst, frag)
}

@(test)
test_high_level_negative_cases_and_rollback :: proc(t: ^testing.T) {
	bad_bool := []u8{0x02}
	bb: bool
	check_err(t, unmarshal(bad_bool, &bb), .Invalid_Boolean)

	box: Bool_Box
	check_err(t, unmarshal(bad_bool, &box), .Invalid_Boolean)

	trailing := []u8{0x01, 0x02}
	one: u8
	check_err(t, unmarshal(trailing, &one), .Trailing_Bytes)
	testing.expect_value(t, one, u8(0))

	bad_utf8 := []u8{1, 0xFF}
	bad_str: string
	check_err(t, unmarshal(bad_utf8, &bad_str), .Invalid_UTF8)

	bad_opt := []u8{2}
	bad_maybe: Maybe(u8)
	check_err(t, unmarshal(bad_opt, &bad_maybe), .Invalid_Option_Tag)

	bad_variant := []u8{5}
	bad_union: Spec_Enum
	check_err(t, unmarshal(bad_variant, &bad_union), .Invalid_Variant)

	nil_union: Spec_Enum
	_, nil_err := marshal(nil_union)
	check_err(t, nil_err, .Missing_Value)

	bad_float := f64(1.0)
	_, ferr := marshal(bad_float)
	check_err(t, ferr, .Unsupported_Type)

	// Vec<string> with one valid string then invalid UTF-8: the first
	// allocation and the slice must be rolled back, leaving dst zeroed.
	e: Encoder
	check_no_err(t, encoder_init(&e))
	defer encoder_destroy(&e)
	check_no_err(t, put_seq_len(&e, 2))
	check_no_err(t, put_string(&e, "a"))
	check_no_err(t, put_raw(&e, []u8{1, 0xFF}))
	strings_dst: []string
	check_err(t, unmarshal(encoder_bytes(&e), &strings_dst), .Invalid_UTF8)
	testing.expect_value(t, len(strings_dst), 0)
	testing.expect(t, raw_data(strings_dst) == nil)
}

@(private)
build_nest :: proc(depth: int) -> Nest_Node {
	if depth <= 1 {
		return Nest_Node{}
	}
	children := make([]Nest_Node, 1)
	children[0] = build_nest(depth - 1)
	return Nest_Node{children = children}
}

@(private)
destroy_nest :: proc(node: ^Nest_Node) {
	for i in 0 ..< len(node.children) {
		destroy_nest(&node.children[i])
	}
	if node.children != nil {
		delete(node.children)
	}
	node^ = {}
}

@(test)
test_high_level_depth_limit :: proc(t: ^testing.T) {
	ok_chain := build_nest(MAX_DEPTH)
	defer destroy_nest(&ok_chain)
	ok_bytes, ok_err := marshal(ok_chain)
	check_no_err(t, ok_err)
	defer delete(ok_bytes)
	testing.expect_value(t, len(ok_bytes), MAX_DEPTH)
	ok_dst: Nest_Node
	defer destroy_nest(&ok_dst)
	check_no_err(t, unmarshal(ok_bytes, &ok_dst))
	testing.expect(t, ok_dst.children != nil)

	too_deep := build_nest(MAX_DEPTH + 1)
	defer destroy_nest(&too_deep)
	_, deep_err := marshal(too_deep)
	check_err(t, deep_err, .Max_Depth_Exceeded)

	// 500 one-child structs followed by the empty leaf: 501 containers.
	deep_data := make([]u8, MAX_DEPTH + 1)
	defer delete(deep_data)
	for i in 0 ..< MAX_DEPTH {
		deep_data[i] = 1
	}
	deep_data[MAX_DEPTH] = 0
	deep_dst: Nest_Node
	check_err(t, unmarshal(deep_data, &deep_dst), .Max_Depth_Exceeded)
	testing.expect(t, deep_dst.children == nil)
}
