package filedialog

import "core:testing"

import dbus "onaz:platform/linux/dbus"

// dict_lookup reads one entry of a decoded a{sv} value.
dict_lookup :: proc(v: dbus.Value, key: string) -> (dbus.Value, bool) {
	entries, is_dict := v.([]dbus.Dict_Entry)
	if !is_dict {
		return nil, false
	}
	for e in entries {
		k, is_str := e.key.(string)
		if is_str && k == key {
			return e.val, true
		}
	}
	return nil, false
}

variant_bool :: proc(v: dbus.Value) -> (bool, bool) {
	vv, is_v := v.(dbus.Variant_Value)
	if !is_v || vv.val == nil {
		return false, false
	}
	b, is_b := vv.val^.(bool)
	return b, is_b
}

variant_string :: proc(v: dbus.Value) -> (string, bool) {
	vv, is_v := v.(dbus.Variant_Value)
	if !is_v || vv.val == nil {
		return "", false
	}
	s, is_s := vv.val^.(string)
	return s, is_s
}

@(test)
test_portal_encode_folder :: proc(t: ^testing.T) {
	f := Filter{label = "Archives", extensions = {"zip", ".rar"}}
	req := Request{
		kind            = .Open_Folder,
		title           = "Pick a folder",
		filters         = {f},
		allow_multiple  = true,
		start_folder    = "/home/u/dl",
		parent_portal   = "xdg_foreign:abc",
	}
	body := portal_call_body(req, context.temp_allocator)
	r := dbus.reader_make(body)
	parent := dbus.r_string(&r)
	title := dbus.r_string(&r)
	testing.expect(t, r.ok, "header strings decode")
	testing.expect(t, parent == "xdg_foreign:abc", "parent handle")
	testing.expect(t, title == "Pick a folder", "title")
	opts, ok := dbus.read_value(&r, "a{sv}", context.temp_allocator)
	testing.expect(t, ok && r.ok, "options decode")
	defer dbus.value_free(opts, context.temp_allocator)
	dir_v, found := dict_lookup(opts, "directory")
	dir_b, is_b := variant_bool(dir_v)
	testing.expect(t, found && is_b && dir_b, "directory=true")
	mul_v, found2 := dict_lookup(opts, "multiple")
	mul_b, is_b2 := variant_bool(mul_v)
	testing.expect(t, found2 && is_b2 && mul_b, "multiple=true")
	_, found4 := dict_lookup(opts, "current_folder")
	testing.expect(t, found4, "current_folder present")
	fv, found5 := dict_lookup(opts, "filters")
	testing.expect(t, found5, "filters present")
	vv, is_vv := fv.(dbus.Variant_Value)
	testing.expect(t, is_vv && vv.sig == "a(sas)", "filters signature")
}

@(test)
test_portal_encode_save :: proc(t: ^testing.T) {
	req := Request{kind = .Save_File, title = "Save as", suggested_name = "game.zip"}
	testing.expect(t, portal_method(req.kind) == "SaveFile", "save method")
	body := portal_call_body(req, context.temp_allocator)
	r := dbus.reader_make(body)
	_ = dbus.r_string(&r)
	_ = dbus.r_string(&r)
	opts, ok := dbus.read_value(&r, "a{sv}", context.temp_allocator)
	testing.expect(t, ok, "options decode")
	defer dbus.value_free(opts, context.temp_allocator)
	name_v, found := dict_lookup(opts, "current_name")
	name_s, is_s := variant_string(name_v)
	testing.expect(t, found && is_s && name_s == "game.zip", "current_name")
	_, has_dir := dict_lookup(opts, "directory")
	testing.expect(t, !has_dir, "save has no directory option")
}

@(test)
test_portal_decode_reply :: proc(t: ^testing.T) {
	w := dbus.writer_make(context.temp_allocator)
	dbus.w_object_path(&w, "/org/freedesktop/portal/request/1_2/onazfd1")
	p, ok := portal_decode_call_reply(w.buf[:])
	testing.expect(t, ok && p == "/org/freedesktop/portal/request/1_2/onazfd1", "reply handle path")
	_, bad := portal_decode_call_reply(nil)
	testing.expect(t, !bad, "empty reply rejected")
}

make_response_body :: proc(code: u32, uris: []string) -> []u8 {
	w := dbus.writer_make(context.temp_allocator)
	dbus.w_u32(&w, code)
	len_pos, start := dbus.w_array_begin(&w, 8)
	dbus.w_align(&w, 8)
	dbus.w_string(&w, "uris")
	dbus.w_variant(&w, "as")
	inner_pos, inner_start := dbus.w_array_begin(&w, 4)
	for u in uris {
		dbus.w_string(&w, u)
	}
	dbus.w_array_end(&w, inner_pos, inner_start)
	dbus.w_array_end(&w, len_pos, start)
	return w.buf[:]
}

@(test)
test_portal_decode_response :: proc(t: ^testing.T) {
	body := make_response_body(0, {"file:///tmp/a%20b.txt", "file:///tmp/c.txt"})
	status, paths, ok := portal_decode_response(body, context.temp_allocator)
	testing.expect(t, ok && status == .Picked, "picked status")
	testing.expect(t, len(paths) == 2 && paths[0] == "/tmp/a b.txt" && paths[1] == "/tmp/c.txt", "decoded paths")
	cancel_body := make_response_body(1, {})
	st2, paths2, ok2 := portal_decode_response(cancel_body, context.temp_allocator)
	testing.expect(t, ok2 && st2 == .Cancelled && len(paths2) == 0, "cancelled status")
	testing.expect(t, portal_status(2) == .Cancelled, "ended maps to cancelled")
	testing.expect(t, portal_status(9) == .Failed, "unknown maps to failed")
	_, _, bad := portal_decode_response({1, 2}, context.temp_allocator)
	testing.expect(t, !bad, "truncated body rejected")
}
