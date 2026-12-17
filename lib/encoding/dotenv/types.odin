// Core types and defaults for the sans-I/O .env parser.
package dotenv

import "base:runtime"
import "core:strings"

// Error_Kind identifies why a .env parse or expansion failed.
Error_Kind :: enum u8 {
	None = 0,
	Io_Error,
	Alloc_Error,
	Too_Large,
	Too_Many_Entries,
	Duplicate_Key,
	Invalid_Key,
	Missing_Equals,
	Invalid_Value,
	Unterminated_Quote,
	Invalid_Escape,
	Invalid_Unicode_Escape,
	Invalid_Expansion,
	Unterminated_Expansion,
	Missing_Variable,
	Expansion_Depth,
	Expansion_Cycle,
	Export_Not_Allowed,
}

// Value_Error reports why a typed lookup could not convert a value.
Value_Error :: enum u8 {
	None = 0,
	Missing,
	Invalid,
	Overflow,
}

// Load_Error reports the outcome of the OS file loader.
Load_Error :: enum u8 {
	None = 0,
	Io_Error,
	Syntax_Error,
	Env_Error,
	Alloc_Error,
}

// Parse_Error records a 1-based source position and diagnostic.
Parse_Error :: struct {
	kind:    Error_Kind,
	line:    int,
	column:  int,
	key:     string,
	message: string,
}

// Options configures parsing limits and expansion behavior.
Options :: struct {
	expand:             bool,
	allow_export:       bool,
	reject_duplicates:  bool,
	max_bytes:          int,
	max_entries:        int,
	max_expand_depth:   int,
}

DEFAULT_OPTIONS :: Options{
	expand            = true,
	allow_export      = true,
	reject_duplicates = false,
	max_bytes         = 1024 * 1024,
	max_entries       = 4096,
	max_expand_depth  = 32,
}

// Lookup_Proc resolves an unresolved variable name from an external source.
Lookup_Proc :: #type proc(user_data: rawptr, key: string) -> (value: string, ok: bool)

// Entry is one parsed key/value assignment in insertion order.
Entry :: struct {
	key:   string,
	value: string,
	line:  int,
}

// Document owns parsed entries, their strings, and its lookup index.
Document :: struct {
	entries:   [dynamic]Entry,
	index:     map[string]int,
	allocator: runtime.Allocator,
	err_key:   string,
}

// document_destroy frees every string, slice, map, and error key owned by doc.
document_destroy :: proc(doc: ^Document) {
	if doc == nil {
		return
	}
	alloc := doc.allocator
	if alloc.procedure == nil {
		doc^ = {}
		return
	}
	delete(doc.index)
	for entry in doc.entries {
		delete(entry.key, alloc)
		delete(entry.value, alloc)
	}
	delete(doc.entries)
	if len(doc.err_key) > 0 {
		delete(doc.err_key, alloc)
	}
	doc^ = {}
}

@(private)
is_key_start :: proc(c: u8) -> bool {
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_'
}

@(private)
is_key_cont :: proc(c: u8) -> bool {
	return is_key_start(c) || (c >= '0' && c <= '9')
}

@(private)
is_hspace :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t'
}

@(private)
bom_length :: proc(src: string) -> int {
	if len(src) >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF {
		return 3
	}
	return 0
}

@(private)
source_line_col :: proc(line_starts: []int, offset: int) -> (line, column: int) {
	if len(line_starts) == 0 {
		return 1, 1
	}
	lo := 0
	hi := len(line_starts)
	for lo + 1 < hi {
		mid := (lo + hi) / 2
		if line_starts[mid] <= offset {
			lo = mid
		} else {
			hi = mid
		}
	}
	return lo + 1, offset - line_starts[lo] + 1
}

@(private)
fail_at :: proc(kind: Error_Kind, offset: int, line_starts: []int, key := "", message := "") -> Parse_Error {
	line, column := source_line_col(line_starts, offset)
	return Parse_Error{kind = kind, line = line, column = column, key = key, message = message}
}

@(private)
finalize_error :: proc(doc: ^Document, err: ^Parse_Error) {
	if err.kind == .None {
		return
	}
	if len(err.key) > 0 && doc.allocator.procedure != nil {
		if len(doc.err_key) > 0 {
			delete(doc.err_key, doc.allocator)
		}
		cloned, cerr := strings.clone(err.key, doc.allocator)
		if cerr == nil {
			doc.err_key = cloned
			err.key = cloned
			return
		}
		doc.err_key = ""
	}
	err.key = ""
}

@(private)
document_init :: proc(doc: ^Document, allocator: runtime.Allocator) {
	doc.allocator = allocator
	doc.entries = make([dynamic]Entry, 0, 0, allocator)
	doc.index = make(map[string]int, 0, allocator)
}
