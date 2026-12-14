// Tests for the reflection tier: Hedera-shaped nested messages checked
// against hand-computed and low-level bytes, proto3 defaults, Maybe
// presence, repeated/packed fields, enums, fixed widths, unknown-field
// skipping, and reflection-level error cases.
package protobuf

import "core:testing"

// Hedera-like shapes: AccountID{shard, realm, num} inside
// AccountAmount{accountID, amount sint64} inside a transfer body with
// repeated account amounts.
AccountID_H :: struct {
	shard: i64 `pb:"1"`,
	realm: i64 `pb:"2"`,
	num:   i64 `pb:"3"`,
}

AccountAmount_H :: struct {
	account_id: AccountID_H `pb:"1"`,
	amount:     i64         `pb:"2,sint"`,
}

CryptoTransfer_H :: struct {
	transfers: []AccountAmount_H `pb:"1"`,
}

AllKinds :: struct {
	ignored:   u64,
	u32_field: u32 `pb:"1"`,
	i32_field: i32 `pb:"2"`,
	s64_field: i64 `pb:"3,sint"`,
	b_field:   bool `pb:"4"`,
	name_field: string `pb:"5"`,
	data_field: []u8 `pb:"6"`,
	f32_field: f32 `pb:"7"`,
	f64_field: f64 `pb:"8"`,
	fx32_field: u32 `pb:"9,fixed"`,
	sf64_field: i64 `pb:"10,sfixed"`,
	fixed64_field: u64 `pb:"11,fixed64"`,
}

Presence_Msg :: struct {
	opt_num:   Maybe(i64)    `pb:"1"`,
	opt_flag:  Maybe(bool)   `pb:"2"`,
	plain:     u64           `pb:"3"`,
	opt_text:  Maybe(string) `pb:"4"`,
}

Repeated_Msg :: struct {
	nums:        []i32      `pb:"1"`,
	packed_nums: []u32      `pb:"2,packed"`,
	names:       []string   `pb:"3"`,
	flags:       [dynamic]bool `pb:"4"`,
	scores:      []f64      `pb:"5,packed"`,
}

Color :: enum i32 {
	Red   = 0,
	Green = 2,
	Blue  = -1,
}

Enum_Msg :: struct {
	c:  Color   `pb:"1"`,
	cs: []Color `pb:"2,packed"`,
}

Outer_Msg :: struct {
	inner:  Maybe(AccountID_H) `pb:"1"`,
	direct: AccountID_H        `pb:"2"`,
	ptr:    ^AccountID_H       `pb:"3"`,
}

Order_Msg :: struct {
	b: u64 `pb:"2"`,
	a: u64 `pb:"1"`,
}

Node_Msg :: struct {
	child: ^Node_Msg `pb:"1"`,
}

@(test)
test_hedera_like_message :: proc(t: ^testing.T) {
	body := CryptoTransfer_H{
		transfers = []AccountAmount_H{
			{account_id = AccountID_H{shard = 0, realm = 0, num = 2}, amount = -100},
			{account_id = AccountID_H{shard = 5, realm = 6, num = 7}, amount = 100},
		},
	}
	want := []u8{
		0x0a, 0x07, 0x0a, 0x02, 0x18, 0x02, 0x10, 0xc7, 0x01,
		0x0a, 0x0b, 0x0a, 0x06, 0x08, 0x05, 0x10, 0x06, 0x18, 0x07, 0x10, 0xc8, 0x01,
	}
	// High level.
	high, herr := marshal(body)
	t_check_no_err(t, herr)
	defer delete(high)
	t_check_bytes(t, high, want)
	// Low level, built by hand with nested message_begin/end and
	// proto3 default omission (shard/realm 0 are skipped).
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	for tr in body.transfers {
		mark, berr := message_begin(&e, 1)
		t_check_no_err(t, berr)
		inner_mark, ierr := message_begin(&e, 1)
		t_check_no_err(t, ierr)
		t_check_no_err(t, put_int64_field(&e, 1, tr.account_id.shard))
		t_check_no_err(t, put_int64_field(&e, 2, tr.account_id.realm))
		t_check_no_err(t, put_int64_field(&e, 3, tr.account_id.num))
		t_check_no_err(t, message_end(&e, inner_mark))
		t_check_no_err(t, put_sint64_field(&e, 2, tr.amount))
		t_check_no_err(t, message_end(&e, mark))
	}
	t_check_bytes(t, encoder_bytes(&e), want)
	t_check_bytes(t, high, encoder_bytes(&e))
	// Round-trip the hand bytes through the high tier.
	back: CryptoTransfer_H
	t_check_no_err(t, unmarshal(want, &back))
	defer delete(back.transfers)
	testing.expect_value(t, len(back.transfers), 2)
	testing.expect_value(t, back.transfers[0].account_id.num, i64(2))
	testing.expect_value(t, back.transfers[0].account_id.shard, i64(0))
	testing.expect_value(t, back.transfers[0].amount, i64(-100))
	testing.expect_value(t, back.transfers[1].account_id.shard, i64(5))
	testing.expect_value(t, back.transfers[1].account_id.realm, i64(6))
	testing.expect_value(t, back.transfers[1].account_id.num, i64(7))
	testing.expect_value(t, back.transfers[1].amount, i64(100))
}

@(test)
test_all_kinds_round_trip :: proc(t: ^testing.T) {
	src := AllKinds{
		u32_field = 300,
		i32_field = -1,
		s64_field = -100,
		b_field = true,
		name_field = "onaz",
		data_field = []u8{0xde, 0xad},
		f32_field = 1.5,
		f64_field = -2.25,
		fx32_field = 0x01020304,
		sf64_field = -9,
		fixed64_field = 0x0102030405060708,
		ignored = 12345,
	}
	enc, merr := marshal(src)
	t_check_no_err(t, merr)
	defer delete(enc)
	dst: AllKinds
	t_check_no_err(t, unmarshal(enc, &dst))
	defer delete(dst.data_field)
	defer delete(dst.name_field)
	testing.expect_value(t, dst.u32_field, u32(300))
	testing.expect_value(t, dst.i32_field, i32(-1))
	testing.expect_value(t, dst.s64_field, i64(-100))
	testing.expect(t, dst.b_field)
	testing.expect_value(t, dst.name_field, "onaz")
	t_check_bytes(t, dst.data_field, []u8{0xde, 0xad})
	testing.expectf(t, dst.f32_field == 1.5, "f32 mismatch: %v", dst.f32_field)
	testing.expectf(t, dst.f64_field == -2.25, "f64 mismatch: %v", dst.f64_field)
	testing.expect_value(t, dst.fx32_field, u32(0x01020304))
	testing.expect_value(t, dst.sf64_field, i64(-9))
	testing.expect_value(t, dst.fixed64_field, u64(0x0102030405060708))
	testing.expect_value(t, dst.ignored, u64(0))
	// Zero value marshals to zero bytes (proto3 defaults everywhere);
	// the untagged field never participates either way.
	empty_src: AllKinds
	empty_enc, eerr := marshal(empty_src)
	t_check_no_err(t, eerr)
	defer delete(empty_enc)
	testing.expect_value(t, len(empty_enc), 0)
	zero_dst: AllKinds
	t_check_no_err(t, unmarshal(empty_enc, &zero_dst))
	testing.expect_value(t, zero_dst.u32_field, u32(0))
}

@(test)
test_maybe_presence :: proc(t: ^testing.T) {
	// Present-but-zero Maybe values encode; absent ones do not; a
	// plain zero is omitted.
	src := Presence_Msg{opt_num = i64(0), opt_flag = false, plain = 0}
	enc, merr := marshal(src)
	t_check_no_err(t, merr)
	defer delete(enc)
	t_check_bytes(t, enc, []u8{0x08, 0x00, 0x10, 0x00})
	back: Presence_Msg
	t_check_no_err(t, unmarshal(enc, &back))
	testing.expect(t, back.opt_num != nil)
	if v, is_num := back.opt_num.(i64); is_num {
		testing.expect_value(t, v, i64(0))
	}
	testing.expect(t, back.opt_flag != nil)
	if f, is_flag := back.opt_flag.(bool); is_flag {
		testing.expect(t, !f)
	}
	testing.expect_value(t, back.plain, u64(0))
	testing.expect(t, back.opt_text == nil)
	// All-absent marshals empty.
	none_src: Presence_Msg
	none_enc, nerr := marshal(none_src)
	t_check_no_err(t, nerr)
	defer delete(none_enc)
	testing.expect_value(t, len(none_enc), 0)
	// Maybe(string) present with a value round-trips and frees.
	with_text := Presence_Msg{opt_text = "hi"}
	text_enc, terr := marshal(with_text)
	t_check_no_err(t, terr)
	defer delete(text_enc)
	text_back: Presence_Msg
	t_check_no_err(t, unmarshal(text_enc, &text_back))
	testing.expect(t, text_back.opt_text != nil)
	if s, is_text := text_back.opt_text.(string); is_text {
		testing.expect_value(t, s, "hi")
		delete(s)
	}
}

@(test)
test_repeated_and_packed :: proc(t: ^testing.T) {
	src_flags := make([dynamic]bool, 0, 3)
	append(&src_flags, true, false, true)
	defer delete(src_flags)
	src := Repeated_Msg{
		nums = []i32{1, -2, 300},
		packed_nums = []u32{3, 270, 86942},
		names = []string{"", "x"},
		flags = src_flags,
		scores = []f64{1.5, -0.5},
	}
	enc, merr := marshal(src)
	t_check_no_err(t, merr)
	defer delete(enc)
	t_check_no_err(t, validate(enc))
	dst: Repeated_Msg
	t_check_no_err(t, unmarshal(enc, &dst))
	defer delete(dst.nums)
	defer delete(dst.packed_nums)
	defer delete(dst.names)
	defer delete(dst.scores)
	defer delete(dst.flags)
	for s in dst.names {
		delete(s)
	}
	testing.expect_value(t, len(dst.nums), 3)
	testing.expect_value(t, dst.nums[0], i32(1))
	testing.expect_value(t, dst.nums[1], i32(-2))
	testing.expect_value(t, dst.nums[2], i32(300))
	testing.expect_value(t, len(dst.packed_nums), 3)
	testing.expect_value(t, dst.packed_nums[2], u32(86942))
	testing.expect_value(t, len(dst.names), 2)
	testing.expect_value(t, dst.names[0], "")
	testing.expect_value(t, dst.names[1], "x")
	testing.expect_value(t, len(dst.flags), 3)
	testing.expect(t, dst.flags[0] && !dst.flags[1] && dst.flags[2])
	testing.expect_value(t, len(dst.scores), 2)
	testing.expectf(t, dst.scores[0] == 1.5 && dst.scores[1] == -0.5, "scores mismatch: %v", dst.scores)
	// The decoder accepts unpacked encodings for a packed-tagged field
	// and packed encodings for an unpacked-tagged field.
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	t_check_no_err(t, put_uint32(&e, 2, 7))
	t_check_no_err(t, put_uint32(&e, 2, 8))
	t_check_no_err(t, put_packed_int32(&e, 1, []i32{9, 10}))
	mixed: Repeated_Msg
	t_check_no_err(t, unmarshal(encoder_bytes(&e), &mixed))
	defer delete(mixed.nums)
	defer delete(mixed.packed_nums)
	testing.expect_value(t, len(mixed.packed_nums), 2)
	testing.expect_value(t, mixed.packed_nums[0], u32(7))
	testing.expect_value(t, mixed.packed_nums[1], u32(8))
	testing.expect_value(t, len(mixed.nums), 2)
	testing.expect_value(t, mixed.nums[0], i32(9))
	testing.expect_value(t, mixed.nums[1], i32(10))
}

@(test)
test_enum_and_fixed_packed :: proc(t: ^testing.T) {
	src := Enum_Msg{c = .Blue, cs = []Color{.Red, .Green, Color(7)}}
	enc, merr := marshal(src)
	t_check_no_err(t, merr)
	defer delete(enc)
	dst: Enum_Msg
	t_check_no_err(t, unmarshal(enc, &dst))
	defer delete(dst.cs)
	testing.expect_value(t, dst.c, Color.Blue)
	testing.expect_value(t, len(dst.cs), 3)
	testing.expect_value(t, dst.cs[0], Color.Red)
	testing.expect_value(t, dst.cs[1], Color.Green)
	testing.expect_value(t, i32(dst.cs[2]), i32(7))
	// Zero enum is the proto3 default and is omitted.
	zero_src: Enum_Msg
	zero_enc, zerr := marshal(zero_src)
	t_check_no_err(t, zerr)
	defer delete(zero_enc)
	testing.expect_value(t, len(zero_enc), 0)
}

@(test)
test_message_presence_variants :: proc(t: ^testing.T) {
	// Absent Maybe and nil pointer encode nothing; a direct struct
	// field encodes even when completely zero (empty LEN payload).
	outer: Outer_Msg
	enc, merr := marshal(outer)
	t_check_no_err(t, merr)
	defer delete(enc)
	t_check_bytes(t, enc, []u8{0x12, 0x00})
	back: Outer_Msg
	t_check_no_err(t, unmarshal(enc, &back))
	testing.expect(t, back.inner == nil)
	testing.expect(t, back.ptr == nil)
	testing.expect_value(t, back.direct.num, i64(0))
	// Present Maybe to struct and present pointer struct encode.
	src := Outer_Msg{
		inner = AccountID_H{num = 9},
		direct = AccountID_H{num = 3},
	}
	enc2, merr2 := marshal(src)
	t_check_no_err(t, merr2)
	defer delete(enc2)
	back2: Outer_Msg
	t_check_no_err(t, unmarshal(enc2, &back2))
	testing.expect(t, back2.inner != nil)
	if id, is_id := back2.inner.(AccountID_H); is_id {
		testing.expect_value(t, id.num, i64(9))
	}
	testing.expect_value(t, back2.direct.num, i64(3))
	// Pointer field arriving on the wire allocates.
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	inner_mark, berr := message_begin(&e, 3)
	t_check_no_err(t, berr)
	t_check_no_err(t, put_int64_field(&e, 3, 42))
	t_check_no_err(t, message_end(&e, inner_mark))
	back3: Outer_Msg
	t_check_no_err(t, unmarshal(encoder_bytes(&e), &back3))
	testing.expect(t, back3.ptr != nil)
	if back3.ptr != nil {
		testing.expect_value(t, back3.ptr.num, i64(42))
		free(back3.ptr)
	}
}

@(test)
test_field_order_is_by_number :: proc(t: ^testing.T) {
	src := Order_Msg{b = 2, a = 1}
	enc, merr := marshal(src)
	t_check_no_err(t, merr)
	defer delete(enc)
	t_check_bytes(t, enc, []u8{0x08, 0x01, 0x10, 0x02})
}

@(test)
test_high_unknown_fields_skipped :: proc(t: ^testing.T) {
	src := Order_Msg{a = 5, b = 6}
	enc, merr := marshal(src)
	t_check_no_err(t, merr)
	defer delete(enc)
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 64))
	defer encoder_destroy(&e)
	t_check_no_err(t, encode_raw_append(&e, enc))
	t_check_no_err(t, put_string(&e, 99, "future field"))
	t_check_no_err(t, put_fixed32(&e, 100, 7))
	dst: Order_Msg
	t_check_no_err(t, unmarshal(encoder_bytes(&e), &dst))
	testing.expect_value(t, dst.a, u64(5))
	testing.expect_value(t, dst.b, u64(6))
}

// encode_raw_append appends already-encoded bytes to e verbatim.
@(private, require_results)
encode_raw_append :: proc(e: ^Encoder, data: []u8) -> Error {
	_, aerr := append(&e.buf, ..data)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(test)
test_high_level_errors :: proc(t: ^testing.T) {
	// Non-struct marshal / non-pointer unmarshal targets.
	_, merr := marshal(42)
	t_check_err(t, merr, .Unsupported_Type)
	t_check_err(t, unmarshal([]u8{0x08, 0x01}, 42), .Unsupported_Type)
	not_ptr := Order_Msg{}
	t_check_err(t, unmarshal([]u8{0x08, 0x01}, not_ptr), .Unsupported_Type)
	// Wire-type mismatch on a known field.
	dst: Order_Msg
	t_check_err(t, unmarshal([]u8{0x0a, 0x01, 0x07}, &dst), .Wrong_Wire_Type)
	// Truncated nested payload.
	inner_dst: CryptoTransfer_H
	t_check_err(t, unmarshal([]u8{0x0a, 0x07, 0x0a, 0x02, 0x18}, &inner_dst), .Truncated)
	delete(inner_dst.transfers)
	// Overflowing fixed-width target value on decode: u32 field fed a
	// huge varint.
	dst2: AllKinds
	huge := t_encode(t, proc(e: ^Encoder) -> Error { return put_uint64(e, 1, 0x100000000) })
	defer delete(huge)
	t_check_err(t, unmarshal(huge, &dst2), .Int_Overflow)
}

Bad_Tag_Zero :: struct {
	x: u64 `pb:"0"`,
}

Bad_Tag_Opt :: struct {
	x: u64 `pb:"1,wat"`,
}

Bad_Tag_Dup :: struct {
	x: u64 `pb:"1"`,
	y: u64 `pb:"1"`,
}

Bad_Packed_String :: struct {
	names: []string `pb:"1,packed"`,
}

@(test)
test_bad_tags :: proc(t: ^testing.T) {
	_, e1 := marshal(Bad_Tag_Zero{x = 1})
	t_check_err(t, e1, .Invalid_Tag)
	_, e2 := marshal(Bad_Tag_Opt{x = 1})
	t_check_err(t, e2, .Invalid_Tag)
	_, e3 := marshal(Bad_Tag_Dup{x = 1, y = 2})
	t_check_err(t, e3, .Invalid_Tag)
	_, e4 := marshal(Bad_Packed_String{names = []string{"a"}})
	t_check_err(t, e4, .Unsupported_Type)
	dst: Bad_Tag_Zero
	t_check_err(t, unmarshal([]u8{0x08, 0x01}, &dst), .Invalid_Tag)
}

@(test)
test_recursive_depth_bomb_high_level :: proc(t: ^testing.T) {
	e: Encoder
	t_check_no_err(t, encoder_init(&e, 512))
	defer encoder_destroy(&e)
	marks: [160]int
	depth := 150
	for i in 0 ..< depth {
		mark, berr := message_begin(&e, 1)
		t_check_no_err(t, berr)
		marks[i] = mark
	}
	for i := depth - 1; i >= 0; i -= 1 {
		t_check_no_err(t, message_end(&e, marks[i]))
	}
	node: Node_Msg
	err := unmarshal(encoder_bytes(&e), &node)
	t_check_err(t, err, .Max_Depth_Exceeded)
	// Free the partially built pointer chain.
	cur := &node
	for cur.child != nil {
		next := cur.child
		free(next)
		cur = next
	}
}
