package filedialog

import "core:strings"
import "core:testing"

@(test)
test_validate_request :: proc(t: ^testing.T) {
	testing.expect(t, validate_request({kind = .Open_Folder}) == Dialog_Error.None, "folder ok")
	testing.expect(t, validate_request({kind = .Save_File, suggested_name = "a/b.txt"}) == Dialog_Error.Bad_Input, "slash in name")
	testing.expect(t, validate_request({kind = .Save_File, suggested_name = "a.txt"}) == Dialog_Error.None, "bare name ok")
	bad := Filter{label = "Bad", extensions = {"a/b"}}
	testing.expect(t, validate_request({kind = .Open_File, filters = {bad}}) == Dialog_Error.Bad_Input, "bad extension")
	good := Filter{label = "Zip", extensions = {"zip", ".rar", "*.7z"}}
	testing.expect(t, validate_request({kind = .Open_File, filters = {good}}) == Dialog_Error.None, "extension forms ok")
}

@(test)
test_normalize_extension :: proc(t: ^testing.T) {
	cases := [][2]string{{"zip", "zip"}, {".ZIP", "zip"}, {"*.Rar", "rar"}, {"*", "*"}, {"tar-gz", "tar-gz"}, {"a_b", "a_b"}}
	for c in cases {
		got, ok := normalize_extension(c[0], context.temp_allocator)
		testing.expect(t, ok && got == c[1], "normalize form")
	}
	_, ok1 := normalize_extension("", context.temp_allocator)
	testing.expect(t, !ok1, "empty rejected")
	_, ok2 := normalize_extension("*zip", context.temp_allocator)
	testing.expect(t, !ok2, "star without dot rejected")
	_, ok3 := normalize_extension("a/b", context.temp_allocator)
	testing.expect(t, !ok3, "slash rejected")
}

@(test)
test_filter_spec_text :: proc(t: ^testing.T) {
	f := Filter{label = "Archives", extensions = {"zip", ".rar"}}
	name, spec := filter_spec_text(f, context.temp_allocator)
	testing.expect(t, name == "Archives (*.zip;*.rar)", "display name")
	testing.expect(t, spec == "*.zip;*.rar", "spec")
	f2 := Filter{extensions = {"*"}}
	_, spec2 := filter_spec_text(f2, context.temp_allocator)
	testing.expect(t, spec2 == "*", "wildcard spec")
}

@(test)
test_filter_patterns :: proc(t: ^testing.T) {
	f := Filter{extensions = {"zip", "*.rar"}}
	p := filter_patterns(f, context.temp_allocator)
	testing.expect(t, len(p) == 2 && p[0] == "*.zip" && p[1] == "*.rar", "glob patterns")
}

@(test)
test_file_uri_to_path :: proc(t: ^testing.T) {
	p1, ok1 := file_uri_to_path("file:///tmp/a%20b.txt", context.temp_allocator)
	testing.expect(t, ok1 && p1 == "/tmp/a b.txt", "escaped path")
	p2, ok2 := file_uri_to_path("file://localhost/home/u/x", context.temp_allocator)
	testing.expect(t, ok2 && p2 == "/home/u/x", "localhost")
	_, ok3 := file_uri_to_path("http://x/y", context.temp_allocator)
	testing.expect(t, !ok3, "http rejected")
	_, ok4 := file_uri_to_path("file://example.com/y", context.temp_allocator)
	testing.expect(t, !ok4, "foreign host rejected")
	_, ok5 := file_uri_to_path("file:///bad%zz", context.temp_allocator)
	testing.expect(t, !ok5, "bad escape rejected")
}

@(test)
test_path_uri_roundtrip :: proc(t: ^testing.T) {
	uri := path_to_file_uri("/home/u/a b/#x.txt", context.temp_allocator)
	testing.expect(t, uri == "file:///home/u/a%20b/%23x.txt", "uri encoding")
	back, ok := file_uri_to_path(uri, context.temp_allocator)
	testing.expect(t, ok && back == "/home/u/a b/#x.txt", "roundtrip")
}

@(test)
test_utf16_units :: proc(t: ^testing.T) {
	u := utf8_to_utf16_units("aé😀z", context.temp_allocator)
	testing.expect(t, len(u) == 5 && u[1] == 0xE9, "bmp rune")
	e := utf8_to_utf16_units("😀", context.temp_allocator)
	testing.expect(t, len(e) == 2 && e[0] == 0xD83D && e[1] == 0xDE00, "surrogate pair")
}

@(test)
test_result_ownership :: proc(t: ^testing.T) {
	d: Dialogs
	testing.expect(t, dialogs_init(&d, nil) == Dialog_Error.None, "init without platform")
	defer dialogs_destroy(&d)
	testing.expect(t, dialogs_poll(&d) == 0, "empty poll")
	paths := make([]string, 1, context.allocator)
	p, _ := strings.clone("/tmp/one.txt", context.allocator)
	paths[0] = p
	err_text, _ := strings.clone("unused", context.allocator)
	// Slot 0 is free; publish through the same helper the
	// backends use, with a hand-made pending slot.
	d.slots[0] = {used = true, id = Handle(7), kind = .Open_File}
	complete_slot(&d, 0, .Failed, paths, err_text)
	st, known := dialogs_status(&d, Handle(7))
	testing.expect(t, known && st == .Failed, "status after complete")
	res, took := dialogs_take(&d, Handle(7))
	testing.expect(t, took && res.status == .Failed, "take failed result")
	testing.expect(t, len(res.paths) == 1 && res.paths[0] == "/tmp/one.txt", "path ownership kept")
	result_destroy(&res)
	_, took2 := dialogs_take(&d, Handle(7))
	testing.expect(t, !took2, "second take finds nothing")
}

@(test)
test_start_validation_and_unknown :: proc(t: ^testing.T) {
	d: Dialogs
	testing.expect(t, dialogs_init(&d, nil) == Dialog_Error.None, "init")
	defer dialogs_destroy(&d)
	_, err := dialogs_start(&d, {kind = .Save_File, suggested_name = "a/b"})
	testing.expect(t, err == Error(Dialog_Error.Bad_Input), "invalid request rejected before OS")
	_, known := dialogs_status(&d, Handle(99))
	testing.expect(t, !known, "unknown handle")
	testing.expect(t, !dialogs_cancel(&d, Handle(99)), "cancel unknown")
}
