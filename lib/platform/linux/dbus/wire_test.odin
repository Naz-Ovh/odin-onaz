// Ported from crates/fdm-tray/src/dbus_wire_tests.rs.
package dbus

import "core:testing"

@(test)
test_round_trips_method_call :: proc(t: ^testing.T) {
	body := writer_make(context.temp_allocator)
	w_string(&body, "org.kde.StatusNotifierWatcher")
	w_i32(&body, -7)
	packet := encode_message(
		Header{
			msg_type = MSG_METHOD_CALL, serial = 42,
			path = "/org/freedesktop/DBus", interface = "org.freedesktop.DBus",
			member = "NameHasOwner", destination = "org.freedesktop.DBus",
			signature = "si",
		},
		writer_bytes(&body), context.temp_allocator,
	)
	testing.expect_value(t, len(packet) % 8, len(writer_bytes(&body)) % 8)
	msg, consumed, status := decode_message(packet)
	testing.expect_value(t, status, Decode_Status.Ok)
	testing.expect_value(t, consumed, len(packet))
	testing.expect_value(t, msg.msg_type, u8(MSG_METHOD_CALL))
	testing.expect_value(t, msg.serial, u32(42))
	testing.expect_value(t, msg.path.?, "/org/freedesktop/DBus")
	testing.expect_value(t, msg.interface.?, "org.freedesktop.DBus")
	testing.expect_value(t, msg.member.?, "NameHasOwner")
	testing.expect_value(t, msg.signature, "si")
	r := reader_make(msg.body)
	testing.expect_value(t, r_string(&r), "org.kde.StatusNotifierWatcher")
	testing.expect_value(t, r_i32(&r), i32(-7))
	testing.expect(t, r.ok, "body fully read")
}

@(test)
test_variant_skip_and_empty_array :: proc(t: ^testing.T) {
	w := writer_make(context.temp_allocator)
	w_i32(&w, 5)
	w_string(&w, "clicked")
	w_variant(&w, "s")
	w_string(&w, "payload")
	w_u32(&w, 99)
	w_array(&w, 8, proc(w_: ^Writer) {})
	bytes := writer_bytes(&w)
	r := reader_make(bytes)
	testing.expect_value(t, r_i32(&r), i32(5))
	testing.expect_value(t, r_string(&r), "clicked")
	testing.expect(t, skip_variant(&r), "variant skipped")
	testing.expect_value(t, r_u32(&r), u32(99))
	testing.expect(t, r.ok, "reader healthy after skip")
}

@(test)
test_array_alignment_prefix :: proc(t: ^testing.T) {
	w := writer_make(context.temp_allocator)
	w_array(&w, 8, proc(arr: ^Writer) {
		sides := [2]int{22, 32}
		for side in sides {
			w_align(arr, 8)
			w_i32(arr, i32(side))
			w_i32(arr, i32(side))
			px := make([]u8, side * side * 4, context.temp_allocator)
			for &b in px {
				b = 0xff
			}
			w_bytes_array(arr, px)
		}
	})
	bytes := writer_bytes(&w)
	testing.expect(t, len(bytes) > 8, "array written")
	prefix := read_u32le(bytes[:4])
	testing.expect_value(t, int(prefix), len(bytes) - 8)
}

@(test)
test_decode_incomplete_and_invalid :: proc(t: ^testing.T) {
	_, _, st0 := decode_message([]u8{1, 2, 3})
	testing.expect_value(t, st0, Decode_Status.Incomplete)
	bad := []u8{'B', 1, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0}
	_, _, st1 := decode_message(bad)
	testing.expect_value(t, st1, Decode_Status.Invalid)
}

@(test)
test_portal_like_signal_roundtrip :: proc(t: ^testing.T) {
	body := writer_make(context.temp_allocator)
	w_string(&body, "org.freedesktop.appearance")
	w_string(&body, "color-scheme")
	w_variant(&body, "u")
	w_u32(&body, 2)
	packet := encode_message(
		Header{
			msg_type = MSG_SIGNAL, serial = 9,
			path = "/org/freedesktop/portal/settings",
			interface = "org.freedesktop.portal.Settings",
			member = "SettingChanged",
			signature = "ssv",
		},
		writer_bytes(&body), context.temp_allocator,
	)
	msg, _, status := decode_message(packet)
	testing.expect_value(t, status, Decode_Status.Ok)
	testing.expect_value(t, msg.member.?, "SettingChanged")
	r := reader_make(msg.body)
	testing.expect_value(t, r_string(&r), "org.freedesktop.appearance")
	testing.expect_value(t, r_string(&r), "color-scheme")
	testing.expect_value(t, r_signature(&r), "u")
	testing.expect_value(t, r_u32(&r), u32(2))
}
@(test)
test_skip_unbalanced_struct_rejected :: proc(t: ^testing.T) {
	empty: [4]u8
	r := reader_make(empty[:])
	testing.expect(t, !skip_complete_type(&r, "("), "lone '(' signature rejected, not panic")
	r2 := reader_make(empty[:])
	testing.expect(t, !skip_complete_type(&r2, "{"), "lone '{' signature rejected, not panic")
}

@(test)
test_skip_deeply_nested_variant_rejected :: proc(t: ^testing.T) {
	buf := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 200 {
		append(&buf, 1, 'v', 0)
	}
	append(&buf, 1, 'y', 0, 0x42)
	r := reader_make(buf[:])
	testing.expect(t, !skip_variant(&r), "200-deep nested variants rejected")
}

@(test)
test_array_ownership_heap_allocator :: proc(t: ^testing.T) {
	w := writer_make(context.temp_allocator)
	w_array(&w, 4, proc(w_: ^Writer) {
		w_i32(w_, 11)
		w_i32(w_, -22)
		w_i32(w_, 33)
	})
	r := reader_make(writer_bytes(&w))
	arr := r_i32_array(&r, context.allocator)
	testing.expect(t, r.ok && len(arr) == 3, "i32 array read")
	if len(arr) == 3 {
		testing.expect_value(t, arr[0], i32(11))
		testing.expect_value(t, arr[1], i32(-22))
		testing.expect_value(t, arr[2], i32(33))
	}
	delete(arr, context.allocator)

	ws := writer_make(context.temp_allocator)
	w_array(&ws, 4, proc(w_: ^Writer) {
		w_string(w_, "alpha")
		w_string(w_, "beta")
	})
	rs := reader_make(writer_bytes(&ws))
	strs := r_string_array(&rs, context.allocator)
	testing.expect(t, rs.ok && len(strs) == 2, "string array read")
	if len(strs) == 2 {
		testing.expect_value(t, strs[0], "alpha")
		testing.expect_value(t, strs[1], "beta")
	}
	delete(strs, context.allocator)
}

@(test)
test_array_truncated_frees_partial :: proc(t: ^testing.T) {
	// Array claims 6 bytes: one full i32 plus a torn second element.
	w := writer_make(context.temp_allocator)
	w_u32(&w, 6)
	w_i32(&w, 1)
	w_u8(&w, 0xaa)
	w_u8(&w, 0xbb)
	r := reader_make(writer_bytes(&w))
	arr := r_i32_array(&r, context.allocator)
	testing.expect(t, !r.ok && arr == nil, "torn array rejected and freed")
}

@(test)
test_encode_message_ownership :: proc(t: ^testing.T) {
	packet := encode_message(
		Header{msg_type = MSG_METHOD_CALL, serial = 3, path = "/x", member = "M"},
		nil, context.allocator,
	)
	testing.expect(t, len(packet) > 16, "message encoded")
	delete(packet, context.allocator)
}
