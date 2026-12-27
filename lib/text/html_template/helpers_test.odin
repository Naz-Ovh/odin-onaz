// Shared fixtures and assertion helpers for html_template tests.
package html_template

import "core:testing"

Test_Role :: enum {
	Guest,
	Admin,
}

Test_Addr :: struct {
	city: string,
}

Test_Item :: struct {
	name:  string,
	qty:   int,
	price: f64,
	note:  Maybe(string),
}

Test_User :: struct {
	name:        string,
	age:         int,
	active:      bool,
	score:       f64,
	small:       i32,
	big:         u64,
	role:        Test_Role,
	safe:        Safe_Html,
	addr:        Test_Addr,
	parent:      ^Test_User,
	maybe_num:   Maybe(int),
	maybe_str:   Maybe(string),
	maybe_user:  Maybe(^Test_User),
	tags:        [3]string,
	items:       []Test_Item,
	dyn:         [dynamic]Test_Item,
}

Test_Nested :: struct {
	user: Test_User,
}

Test_Table :: struct {
	title: string,
	rows:  []Test_Row,
}

Test_Row :: struct {
	name:  string,
	count: int,
	price: f64,
	note:  string,
}

Test_Simple :: struct {
	x:    string,
	y:    string,
	items: []string,
}

Test_Flag :: struct {
	truth: bool,
	safe:  Safe_Html,
}

Test_Attack :: struct {
	a:     string,
	truth: bool,
}

add_template :: proc(t: ^testing.T, s: ^Set, name, source: string) {
	err, ok := set_add(s, name, source)
	if !ok {
		testing.expectf(t, false, "set_add %q failed: %v line %d col %d %s", name, err.kind, err.line, err.column, err.detail)
	}
}

expect_render :: proc(t: ^testing.T, s: ^Set, name: string, data: ^$T, want: string) {
	v, err, ok := view_make(s, name, T)
	if !ok {
		testing.expectf(t, false, "view_make %q failed: %v line %d col %d %s", name, err.kind, err.line, err.column, err.detail)
		return
	}
	defer view_destroy(&v)
	buf: [dynamic]u8
	defer delete(buf)
	if !render(&v, data, &buf) {
		testing.expectf(t, false, "render %q returned false", name)
		return
	}
	got := string(buf[:])
	if got != want {
		testing.expectf(t, false, "%q: got %q want %q", name, got, want)
	}
}

expect_view_error :: proc(
	t: ^testing.T,
	s: ^Set,
	name: string,
	$T: typeid,
	want_kind: Error_Kind,
	want_line, want_col: int,
	want_template: string = "",
) -> Error {
	v, err, ok := view_make(s, name, T)
	if ok {
		view_destroy(&v)
		testing.expectf(t, false, "%q: expected error %v, got success", name, want_kind)
		return err
	}
	if err.kind != want_kind || err.line != want_line || err.column != want_col {
		testing.expectf(
			t,
			false,
			"%q: error got kind=%v line=%d col=%d, want kind=%v line=%d col=%d (detail %q)",
			name, err.kind, err.line, err.column, want_kind, want_line, want_col, err.detail,
		)
	}
	if len(want_template) > 0 && err.template != want_template {
		testing.expectf(t, false, "%q: error template got %q want %q", name, err.template, want_template)
	}
	return err
}

expect_set_error :: proc(
	t: ^testing.T,
	s: ^Set,
	name, source: string,
	want_kind: Error_Kind,
	want_line, want_col: int,
) -> Error {
	err, ok := set_add(s, name, source)
	if ok {
		testing.expectf(t, false, "%q: expected set_add error %v, got success", name, want_kind)
		return err
	}
	if err.kind != want_kind || err.line != want_line || err.column != want_col {
		testing.expectf(
			t,
			false,
			"%q: set_add error got kind=%v line=%d col=%d, want kind=%v line=%d col=%d (detail %q)",
			name, err.kind, err.line, err.column, want_kind, want_line, want_col, err.detail,
		)
	}
	return err
}
