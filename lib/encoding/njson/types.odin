// Core types, 16-byte pre-order flat DOM layout, error definitions, and
// marshal/unmarshal option contracts for onaz:encoding/njson.
package njson

import "base:runtime"
import "core:strings"
import "onaz:encoding/codec"

Node_Id :: distinct u32
NO_NODE :: Node_Id(0)

DEFAULT_MAX_DEPTH :: 512
MAX_ERROR_PATH :: codec.MAX_ERROR_PATH

// Kind identifies the JSON value category of a Node or Cursor position.
Kind :: enum u8 {
	Null = 0,
	Bool,
	Int,
	Uint,
	Float,
	String,
	Array,
	Object,
}

NODE_FLAG_ESCAPED :: u8(0x01)

// Node is a compact 16-byte flat DOM entry stored in pre-order inside Document.nodes.
// tag layout:
//   bits  0..7 : Kind
//   bits  8..15: flags (NODE_FLAG_*)
//   bits 16..31: reserved (0)
//   bits 32..63: u32 length (byte len for String; element count for Array; pair count for Object)
// payload layout:
//   Bool         -> 0 or 1
//   Int          -> transmute(u64)i64
//   Uint         -> u64
//   Float        -> transmute(u64)f64
//   String       -> u64(byte_offset) into doc.src (or doc.unescaped if NODE_FLAG_ESCAPED)
//   Array/Object -> u64(next_id): Node_Id immediately following this container's subtree
Node :: struct {
	tag:     u64,
	payload: u64,
}
#assert(size_of(Node) == 16)

@(require_results)
node_make_tag :: #force_inline proc "contextless" (kind: Kind, flags: u8 = 0, length: u32 = 0) -> u64 {
	return u64(kind) | (u64(flags) << 8) | (u64(length) << 32)
}

@(require_results)
node_tag_kind :: #force_inline proc "contextless" (tag: u64) -> Kind {
	return Kind(tag & 0xFF)
}

@(require_results)
node_tag_flags :: #force_inline proc "contextless" (tag: u64) -> u8 {
	return u8((tag >> 8) & 0xFF)
}

@(require_results)
node_tag_len :: #force_inline proc "contextless" (tag: u64) -> u32 {
	return u32(tag >> 32)
}

// Document owns the flat pre-order node tape and arena buffer for unescaped strings.
// Unescaped strings borrow zero-copy slices from src, so src must outlive Document.
Document :: struct {
	nodes:     [dynamic]Node,
	unescaped: [dynamic]u8,
	src:       string,
	root:      Node_Id,
	allocator: runtime.Allocator,
}

// Error_Code classifies JSON parsing, scanning, and cursor failures.
Error_Code :: enum u8 {
	None = 0,
	No_Mem,
	Syntax,
	Eof,
	Escape,
	Utf8,
	Number,
	Depth,
	Trailing,
	Limit,
	Type_Mismatch,
	Io,
}

// Error records a parse or cursor failure with byte offset and 1-based line/col.
Error :: struct {
	code:   Error_Code,
	offset: u32,
	line:   u32,
	col:    u32,
	msg:    string,
}

// Parse_Opts configures parsing limits and optional extensions.
Parse_Opts :: struct {
	max_depth:            u32,
	max_size:             u32,
	allow_trailing_comma: bool,
	allow_comments:       bool,
}

OPTS_DEFAULT :: Parse_Opts{
	max_depth = DEFAULT_MAX_DEPTH,
}

// Cursor is a zero-allocation on-demand JSON reader over a borrowed byte slice.
Cursor :: struct {
	src:       []u8,
	pos:       int,
	depth:     u32,
	max_depth: u32,
}

// Emit_Opts configures JSON serialization formatting.
Emit_Opts :: struct {
	indent:      int,
	escape_html: bool,
}

EMIT_DEFAULT :: Emit_Opts{}

// Custom_Marshaler writes a custom JSON value directly into b.
Custom_Marshaler :: #type proc(b: ^strings.Builder, v: any, opts: ^Marshal_Options) -> Marshal_Error

// Custom_Marshal_Entry pairs a typeid with a custom JSON marshaler callback.
Custom_Marshal_Entry :: struct {
	id: typeid,
	fn: Custom_Marshaler,
}

// Marshal_Options configures JSON struct marshaling formatting.
Marshal_Options :: struct {
	use_enum_names:    bool,
	sort_maps_by_key:  bool,
	omit_empty_all:    bool,
	indent:            int,
	escape_html:       bool,
	custom_marshalers: []Custom_Marshal_Entry,
	cache:             ^Schema_Cache,
}

MARSHAL_DEFAULT :: Marshal_Options{
	use_enum_names = true,
}

// Marshal_Error classifies JSON marshaling failures.
Marshal_Error :: enum u8 {
	None = 0,
	Unsupported_Type,
	Invalid_Key,
	Invalid_Float,
	Out_Of_Memory,
}

// Custom_Unmarshaler decodes the JSON value at c directly into dst using alloc.
Custom_Unmarshaler :: #type proc(
	c: ^Cursor,
	dst: any,
	alloc: runtime.Allocator,
) -> Unmarshal_Error

// Custom_Unmarshal_Entry pairs a typeid with a custom JSON unmarshaler callback.
Custom_Unmarshal_Entry :: struct {
	id: typeid,
	fn: Custom_Unmarshaler,
}

// Unmarshal_Options configures JSON struct unmarshaling behavior.
Unmarshal_Options :: struct {
	disallow_unknown_fields: bool,
	max_depth:               u32,
	custom_unmarshalers:     []Custom_Unmarshal_Entry,
	cache:                   ^Schema_Cache,
}

UNMARSHAL_DEFAULT :: Unmarshal_Options{}

// Unmarshal_Error_Kind classifies JSON unmarshaling failures.
Unmarshal_Error_Kind :: codec.Unmarshal_Error_Kind

// Unmarshal_Error describes a JSON unmarshaling failure with line/col and path.
Unmarshal_Error :: codec.Unmarshal_Error

// unmarshal_error_path returns the formatted field path (e.g. "entries[1].port").
@(require_results)
unmarshal_error_path :: proc(err: ^Unmarshal_Error) -> string {
	return codec.unmarshal_error_path(err)
}

// compute_line_col computes 1-based line and column for a byte offset on error paths.
@(private, require_results)
compute_line_col :: proc(src: []u8, offset: int) -> (line: u32, col: u32) {
	lim := offset
	if lim > len(src) {
		lim = len(src)
	}
	if lim < 0 {
		lim = 0
	}
	l := u32(1)
	c := u32(1)
	for i in 0 ..< lim {
		if src[i] == '\n' {
			l += 1
			c = 1
		} else {
			c += 1
		}
	}
	return l, c
}

// make_error constructs an Error with 1-based line and column for src[offset].
@(private, require_results)
make_error :: proc(src: []u8, offset: int, code: Error_Code, msg: string) -> Error {
	line, col := compute_line_col(src, offset)
	off := u32(offset) if offset >= 0 else 0
	return Error{
		code   = code,
		offset = off,
		line   = line,
		col    = col,
		msg    = msg,
	}
}
