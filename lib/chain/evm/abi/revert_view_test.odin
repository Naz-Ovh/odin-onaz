package abi

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
rv_set_error_selector :: proc(dst: []u8) {
	dst[0] = 0x08
	dst[1] = 0xc3
	dst[2] = 0x79
	dst[3] = 0xa0
}

@(private)
rv_set_panic_selector :: proc(dst: []u8) {
	dst[0] = 0x4e
	dst[1] = 0x48
	dst[2] = 0x7b
	dst[3] = 0x71
}

@(private)
rv_write_u64_word :: proc(dst: []u8, value: u64) {
	for i in 0 ..< 8 {
		dst[24 + i] = u8(value >> (56 - u8(i) * 8))
	}
}

@(private)
rv_build_error :: proc(message: string, allocator := context.allocator) -> []u8 {
	padded := ((len(message) + WORD_BYTES - 1) / WORD_BYTES) * WORD_BYTES
	out := make([]u8, 4 + 2 * WORD_BYTES + padded, allocator)
	rv_set_error_selector(out)
	rv_write_u64_word(out[4:36], WORD_BYTES)
	rv_write_u64_word(out[36:68], u64(len(message)))
	copy(out[68:], message)
	return out
}

@(private)
rv_bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_revert_view_valid_kinds_and_borrowing :: proc(t: ^testing.T) {
	empty := revert_view_parse(nil)
	testing.expect_value(t, empty.kind, Revert_View_Kind.Empty)
	testing.expect_value(t, len(empty.raw), 0)

	short := []u8{0x08, 0xc3, 0x79}
	sv := revert_view_parse(short)
	testing.expect_value(t, sv.kind, Revert_View_Kind.Short)
	testing.expect(t, rv_bytes_equal(sv.raw, short))
	_, sok := revert_view_error_message(sv)
	_, pok := revert_view_panic_code(sv)
	_, cok := revert_view_custom_selector(sv)
	testing.expect(t, !sok && !pok && !cok)

	custom := []u8{0xde, 0xad, 0xbe, 0xef, 1, 2, 3, 4}
	cv := revert_view_parse(custom)
	testing.expect_value(t, cv.kind, Revert_View_Kind.Custom)
	sel, sel_ok := revert_view_custom_selector(cv)
	testing.expect(t, sel_ok && sel == [4]u8{0xde, 0xad, 0xbe, 0xef})
	data, data_ok := revert_view_custom_data(cv)
	testing.expect(t, data_ok && rv_bytes_equal(data, custom[4:]))
	testing.expect(t, rv_bytes_equal(cv.raw, custom))
	testing.expect(t, raw_data(cv.raw) == raw_data(custom))

	err_empty := rv_build_error("")
	defer delete(err_empty)
	ev := revert_view_parse(err_empty)
	testing.expect_value(t, ev.kind, Revert_View_Kind.Error_String)
	msg, msg_ok := revert_view_error_message(ev)
	testing.expect(t, msg_ok && msg == "")
	testing.expect(t, raw_data(ev.raw) == raw_data(err_empty))

	err_msg := rv_build_error("Insufficient balance")
	defer delete(err_msg)
	mv := revert_view_parse(err_msg)
	testing.expect_value(t, mv.kind, Revert_View_Kind.Error_String)
	msg, msg_ok = revert_view_error_message(mv)
	testing.expect(t, msg_ok && msg == "Insufficient balance")
	testing.expect(t, raw_data(mv.raw) == raw_data(err_msg))
	testing.expect(t, raw_data(msg) == raw_data(err_msg[68:]))

	panic_data := make([]u8, 36)
	defer delete(panic_data)
	rv_set_panic_selector(panic_data)
	rv_write_u64_word(panic_data[4:36], 0x11)
	pv := revert_view_parse(panic_data)
	testing.expect_value(t, pv.kind, Revert_View_Kind.Panic)
	code, code_ok := revert_view_panic_code(pv)
	testing.expect(t, code_ok && code == types.u256_from_u64(0x11))
	testing.expect(t, raw_data(pv.raw) == raw_data(panic_data))

	max_panic := make([]u8, 36)
	defer delete(max_panic)
	rv_set_panic_selector(max_panic)
	for i in 4 ..< 36 {
		max_panic[i] = 0xff
	}
	mpv := revert_view_parse(max_panic)
	testing.expect_value(t, mpv.kind, Revert_View_Kind.Panic)
	code, code_ok = revert_view_panic_code(mpv)
	testing.expect(t, code_ok && types.u256_eq(code, types.U256_MAX))
}

@(test)
test_revert_view_malformed_standard_encodings :: proc(t: ^testing.T) {
	known_error := []u8{0x08, 0xc3, 0x79, 0xa0}
	known_five := []u8{0x08, 0xc3, 0x79, 0xa0, 0}
	known_35 := make([]u8, 35)
	defer delete(known_35)
	rv_set_error_selector(known_35)
	testing.expect_value(t, revert_view_parse(known_error).kind, Revert_View_Kind.Malformed)
	testing.expect_value(t, revert_view_parse(known_five).kind, Revert_View_Kind.Malformed)
	testing.expect_value(t, revert_view_parse(known_35).kind, Revert_View_Kind.Malformed)

	base := rv_build_error("hi")
	defer delete(base)
	bad_offset := make([]u8, len(base))
	defer delete(bad_offset)
	copy(bad_offset, base)
	rv_write_u64_word(bad_offset[4:36], 64)
	testing.expect_value(t, revert_view_parse(bad_offset).kind, Revert_View_Kind.Malformed)
	rv_write_u64_word(bad_offset[4:36], 33)
	testing.expect_value(t, revert_view_parse(bad_offset).kind, Revert_View_Kind.Malformed)
	bad_offset[4] = 1
	testing.expect_value(t, revert_view_parse(bad_offset).kind, Revert_View_Kind.Malformed)

	bad_length := make([]u8, len(base))
	defer delete(bad_length)
	copy(bad_length, base)
	rv_write_u64_word(bad_length[36:68], 33)
	testing.expect_value(t, revert_view_parse(bad_length).kind, Revert_View_Kind.Malformed)
	rv_write_u64_word(bad_length[36:68], 0xffff_ffff_ffff_ffff)
	testing.expect_value(t, revert_view_parse(bad_length).kind, Revert_View_Kind.Malformed)
	bad_length[36] = 1
	testing.expect_value(t, revert_view_parse(bad_length).kind, Revert_View_Kind.Malformed)

	bad_padding := make([]u8, len(base))
	defer delete(bad_padding)
	copy(bad_padding, base)
	bad_padding[len(base) - 1] = 1
	testing.expect_value(t, revert_view_parse(bad_padding).kind, Revert_View_Kind.Malformed)

	short_padding := make([]u8, len(base) - 1)
	defer delete(short_padding)
	copy(short_padding, base[:len(base)-1])
	testing.expect_value(t, revert_view_parse(short_padding).kind, Revert_View_Kind.Malformed)

	extra := make([]u8, len(base) + 1)
	defer delete(extra)
	copy(extra, base)
	testing.expect_value(t, revert_view_parse(extra).kind, Revert_View_Kind.Malformed)

	panic_short := make([]u8, 35)
	defer delete(panic_short)
	rv_set_panic_selector(panic_short)
	short_pv := revert_view_parse(panic_short)
	testing.expect_value(t, short_pv.kind, Revert_View_Kind.Malformed)
	testing.expect_value(t, len(short_pv.raw), 35)
	_, pan_ok := revert_view_panic_code(short_pv)
	testing.expect(t, !pan_ok)

	panic_extra := make([]u8, 37)
	defer delete(panic_extra)
	rv_set_panic_selector(panic_extra)
	testing.expect_value(t, revert_view_parse(panic_extra).kind, Revert_View_Kind.Malformed)
}

@(test)
test_revert_view_zero_and_forged_accessors :: proc(t: ^testing.T) {
	zero: Revert_View
	_, m0 := revert_view_error_message(zero)
	_, p0 := revert_view_panic_code(zero)
	_, s0 := revert_view_custom_selector(zero)
	_, d0 := revert_view_custom_data(zero)
	testing.expect(t, !m0 && !p0 && !s0 && !d0)

	err_data := rv_build_error("forged")
	defer delete(err_data)
	err_view := revert_view_parse(err_data)
	forged := err_view
	forged.validated_len = max(int)
	_, m1 := revert_view_error_message(forged)
	testing.expect(t, !m1)
	forged.validated_len = -1
	_, m2 := revert_view_error_message(forged)
	testing.expect(t, !m2)
	forged = err_view
	forged.kind = .Custom
	_, c1 := revert_view_custom_selector(forged)
	testing.expect(t, !c1)
	bad_selector := Revert_View{raw = []u8{0xde, 0xad, 0xbe, 0xef, 1, 2}, kind = .Error_String, validated_len = 1}
	_, msel := revert_view_error_message(bad_selector)
	testing.expect(t, !msel)
	forged = err_view
	forged.kind = .Panic
	forged.validated_len = 32
	_, psel := revert_view_panic_code(forged)
	testing.expect(t, !psel)

	short := []u8{1, 2, 3}
	bad_short := Revert_View{raw = short, kind = .Error_String, validated_len = max(int)}
	_, m3 := revert_view_error_message(bad_short)
	testing.expect(t, !m3)

	panic_data := make([]u8, 36)
	defer delete(panic_data)
	rv_set_panic_selector(panic_data)
	bad_panic := Revert_View{raw = panic_data, kind = .Panic, validated_len = 31}
	_, pbad := revert_view_panic_code(bad_panic)
	testing.expect(t, !pbad)
	bad_panic.validated_len = 32
	_, pg := revert_view_panic_code(bad_panic)
	testing.expect(t, pg)

	custom := []u8{0xde, 0xad, 0xbe, 0xef, 7}
	bad_custom := Revert_View{raw = custom, kind = .Custom, validated_len = max(int)}
	_, cbad := revert_view_custom_data(bad_custom)
	testing.expect(t, !cbad)
	_, sbad := revert_view_custom_selector(bad_custom)
	testing.expect(t, !sbad)
	bad_custom.validated_len = 1
	_, cgood := revert_view_custom_data(bad_custom)
	testing.expect(t, cgood)
}

@(test)
test_revert_view_no_heap_and_raw_preservation :: proc(t: ^testing.T) {
	err_data := rv_build_error("no heap")
	defer delete(err_data)
	panic_data := make([]u8, 36)
	defer delete(panic_data)
	rv_set_panic_selector(panic_data)
	custom := []u8{0xaa, 0xbb, 0xcc, 0xdd, 9, 8}
	short := []u8{1, 2}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	defer context.allocator = old
	context.allocator = mem.tracking_allocator(&track)

	v1 := revert_view_parse(err_data)
	v2 := revert_view_parse(panic_data)
	v3 := revert_view_parse(custom)
	v4 := revert_view_parse(short)
	v5 := revert_view_parse(nil)
	_, ok1 := revert_view_error_message(v1)
	_, ok2 := revert_view_panic_code(v2)
	_, ok3 := revert_view_custom_data(v3)
	testing.expect(t, v1.kind == .Error_String && v2.kind == .Panic && ok1 && ok2 && ok3)
	testing.expect(t, v3.kind == .Custom && v4.kind == .Short && v5.kind == .Empty)
	testing.expect(t, rv_bytes_equal(v1.raw, err_data) && rv_bytes_equal(v3.raw, custom))
	testing.expect_value(t, track.total_allocation_count, 0)
}
