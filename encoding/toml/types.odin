// Core TOML 1.1 types, error structures, character-classification tables, and
// portable core:simd stop scanner, ported from teptris (MIT License) to
// platform-independent Odin.
package toml

import "base:intrinsics"
import "core:simd"

DEFAULT_MAX_DEPTH :: 512

// Status reports the outcome of a parse, emit, builder, or edit operation.
Status :: enum u8 {
	Ok = 0,
	Err_Alloc,
	Err_Syntax,
	Err_Semantic,
	Err_Encoding,
	Err_Depth,
	Err_Arg,
	Err_State,
}

// Kind identifies the TOML value type of a Node.
Kind :: enum u8 {
	String = 0,
	Integer,
	Float,
	Boolean,
	Datetime_Offset,
	Datetime_Local,
	Date_Local,
	Time_Local,
	Array,
	Table,
}

// Node_Flag records internal table/array definition state.
Node_Flag :: enum u8 {
	Explicit,
	Implicit,
	Dotted,
	Inline,
	Aot,
}

Node_Flags :: bit_set[Node_Flag; u8]

// Datetime stores TOML date, time, local datetime, or offset datetime fields.
Datetime :: struct {
	year:           i32,
	month:          u8,
	day:            u8,
	hour:           u8,
	minute:         u8,
	second:         u8,
	nanosecond:     u32,
	offset_seconds: i32,
}

// Error records 1-based line/column, message, and byte offsets on failure.
Error :: struct {
	status:       Status,
	line:         int,
	column:       int,
	message:      string,
	start_offset: int,
	end_offset:   int,
}

// Options configures TOML parsing limits.
Options :: struct {
	max_depth: u32,
}

// Entry stores an insertion-ordered key/value pair with precomputed FNV-1a hash.
Entry :: struct {
	key:   string,
	value: ^Node,
	hash:  u64,
}

// Node represents a single parsed or constructed TOML value.
Node :: struct {
	kind:       Kind,
	flags:      Node_Flags,
	src_off:    u32,
	str:        string,
	i:          i64,
	f:          f64,
	b:          bool,
	dt:         Datetime,
	entries:    []Entry,
	table_len:  int,
	index:      []u32,
	items:      []^Node,
	array_len:  int,
}

// Document owns the bump arena and parsed TOML root table or failure error.
Document :: struct {
	arena:     Arena,
	root:      ^Node,
	err:       Error,
	max_depth: u32,
	src:       string,
}

CT_BAREKEY :: u8(0x01)
CT_WS      :: u8(0x02)
CT_DEC     :: u8(0x04)
CT_HEX     :: u8(0x08)
CT_ALPHA   :: u8(0x10)

@(private, rodata)
CHARTYPE_TABLE := [256]u8{
	'\t'       = CT_WS,
	' '        = CT_WS,
	'-'        = CT_BAREKEY,
	'0' ..= '9' = CT_BAREKEY | CT_DEC | CT_HEX,
	'A' ..= 'F' = CT_BAREKEY | CT_HEX | CT_ALPHA,
	'G' ..= 'Z' = CT_BAREKEY | CT_ALPHA,
	'_'        = CT_BAREKEY,
	'a' ..= 'f' = CT_BAREKEY | CT_HEX | CT_ALPHA,
	'g' ..= 'z' = CT_BAREKEY | CT_ALPHA,
}

@(private, require_results)
is_barekey :: proc(c: u8) -> bool {
	tbl := CHARTYPE_TABLE
	return (tbl[c] & CT_BAREKEY) != 0
}

@(private, require_results)
is_ws :: proc(c: u8) -> bool {
	tbl := CHARTYPE_TABLE
	return (tbl[c] & CT_WS) != 0
}

@(private, require_results)
is_dec :: proc(c: u8) -> bool {
	tbl := CHARTYPE_TABLE
	return (tbl[c] & CT_DEC) != 0
}

@(private, require_results)
is_hex :: proc(c: u8) -> bool {
	tbl := CHARTYPE_TABLE
	return (tbl[c] & CT_HEX) != 0
}

// status_string returns a human-readable description for a Status code.
@(require_results)
status_string :: proc(status: Status) -> string {
	switch status {
	case .Ok:
		return "ok"
	case .Err_Alloc:
		return "out of memory"
	case .Err_Syntax:
		return "syntax error"
	case .Err_Semantic:
		return "semantic error"
	case .Err_Encoding:
		return "invalid encoding"
	case .Err_Depth:
		return "nesting too deep"
	case .Err_Arg:
		return "invalid argument"
	case .Err_State:
		return "invalid state"
	}
	return "unknown status"
}

// simd_str_stop finds the first index in data matching q, e, control byte (<0x20,
// except '\t'), or 0x7F; returns len(data) when none match.
@(private, require_results)
simd_str_stop :: proc(data: []u8, q, e: u8) -> int {
	n := len(data)
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		kq := simd.u8x16(q)
		ke := simd.u8x16(e)
		tab := simd.u8x16('\t')
		lo := simd.u8x16(0x20)
		del := simd.u8x16(0x7F)
		for i + 16 <= n {
			v := simd.from_slice(simd.u8x16, data[i : i + 16])
			ctrl := simd.bit_and_not(simd.lanes_lt(v, lo), simd.lanes_eq(v, tab))
			m := simd.bit_or(ctrl, simd.lanes_eq(v, del))
			if q != 0 {
				m = simd.bit_or(m, simd.lanes_eq(v, kq))
			}
			if e != 0 {
				m = simd.bit_or(m, simd.lanes_eq(v, ke))
			}
			msbs := simd.extract_msbs(m)
			// bit_set[0..<16] has identical 2-byte layout as u16 (lane k -> bit k).
			bits := transmute(u16)msbs
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 16
		}
	}
	for i < n {
		c := data[i]
		if c == q || c == e || (c < 0x20 && c != '\t') || c == 0x7F {
			return i
		}
		i += 1
	}
	return n
}
