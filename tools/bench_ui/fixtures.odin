// Prebuilt deterministic strings and callbacks shared by benchmark cases.
package main

import "base:runtime"
import "core:fmt"

LIST_ROWS :: 10_000
SCROLL_ROWS :: 200
COMBO_ITEMS :: 128
TEXT_LINES :: 200

// String_Table stores fixed-stride formatted strings in one flat byte buffer.
String_Table :: struct {
	raw:    []u8,
	items:  []string,
	stride: int,
}

string_table_init :: proc(t: ^String_Table, count, stride: int, alloc: runtime.Allocator) {
	t.stride = stride
	t.raw = make([]u8, count * stride, alloc)
	t.items = make([]string, count, alloc)
}

string_table_destroy :: proc(t: ^String_Table, alloc: runtime.Allocator) {
	if t.raw != nil { delete(t.raw, alloc) }
	if t.items != nil { delete(t.items, alloc) }
	t^ = {}
}

@(require_results)
string_table_set :: proc(t: ^String_Table, i: int, format: string, args: ..any) -> bool {
	if i < 0 || i >= len(t.items) {
		return false
	}
	start := i * t.stride
	s := fmt.bprintf(t.raw[start:start + t.stride], format, ..args)
	if len(s) >= t.stride {
		return false
	}
	t.items[i] = s
	return true
}


// Fixtures are prepared once before any timing; callbacks only borrow them.
Fixtures :: struct {
	list_rows:        String_Table,
	labels_200:       String_Table,
	button_labels_200: String_Table,
	combo_items:      String_Table,
	text_lines:       String_Table,
}

@(require_results)
fixtures_init :: proc(f: ^Fixtures, alloc: runtime.Allocator) -> bool {
	f^ = {}
	string_table_init(&f.list_rows, LIST_ROWS, 64, alloc)
	string_table_init(&f.labels_200, SCROLL_ROWS, 64, alloc)
	string_table_init(&f.button_labels_200, SCROLL_ROWS, 32, alloc)
	string_table_init(&f.combo_items, COMBO_ITEMS, 32, alloc)
	string_table_init(&f.text_lines, TEXT_LINES, 96, alloc)
	ok := true
	ok = ok && f.list_rows.raw != nil && f.list_rows.items != nil
	ok = ok && f.labels_200.raw != nil && f.labels_200.items != nil
	ok = ok && f.button_labels_200.raw != nil && f.button_labels_200.items != nil
	ok = ok && f.combo_items.raw != nil && f.combo_items.items != nil
	ok = ok && f.text_lines.raw != nil && f.text_lines.items != nil
	if !ok {
		fixtures_destroy(f, alloc)
		return false
	}
	for i in 0 ..< LIST_ROWS {
		ok = ok && string_table_set(&f.list_rows, i, "Row %d  some-file-name-%d.tar.gz  downloaded", i, i * 7)
	}
	for i in 0 ..< SCROLL_ROWS {
		ok = ok && string_table_set(&f.labels_200, i, "Row %d  some-file-name-%d.tar.gz  downloaded", i, i * 7)
		ok = ok && string_table_set(&f.button_labels_200, i, "Action %d", i)
	}
	for i in 0 ..< COMBO_ITEMS {
		ok = ok && string_table_set(&f.combo_items, i, "Item %d", i)
	}
	for i in 0 ..< TEXT_LINES {
		ok = ok && string_table_set(&f.text_lines, i, "Text line %d: the quick brown fox jumps over the lazy dog", i)
	}
	return ok
}

fixtures_destroy :: proc(f: ^Fixtures, alloc: runtime.Allocator) {
	string_table_destroy(&f.text_lines, alloc)
	string_table_destroy(&f.combo_items, alloc)
	string_table_destroy(&f.button_labels_200, alloc)
	string_table_destroy(&f.labels_200, alloc)
	string_table_destroy(&f.list_rows, alloc)
	f^ = {}
}

// table_row_fn returns a prebuilt row string; the list/combo callback shape.
table_row_fn :: proc(user: rawptr, row: int, buf: []u8) -> string {
	_ = buf
	rows := cast(^[]string)user
	if rows == nil || row < 0 || row >= len(rows^) {
		return ""
	}
	return rows^[row]
}
