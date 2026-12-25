// Shared zero-allocation field-path tracking and unmarshaling error payload
// for onaz format codecs (TOML, YAML).
package codec

import "core:fmt"

MAX_ERROR_PATH :: 64

// Unmarshal_Error_Kind classifies decoding failures shared by format codecs.
Unmarshal_Error_Kind :: enum u8 {
	None = 0,
	Parse_Error,
	Io_Error,
	Invalid_Target,
	Type_Mismatch,
	Integer_Overflow,
	Unknown_Field,
	Unsupported_Type,
	Out_Of_Memory,
	Duplicate_Key,
}

// Unmarshal_Error describes a decoding failure with source position and field
// path. The path is stored inline so error construction performs no heap work.
Unmarshal_Error :: struct {
	kind:     Unmarshal_Error_Kind,
	line:     int,
	column:   int,
	message:  string,
	path_buf: [128]u8,
	path_len: u8,
}

// unmarshal_error_path returns the formatted field path (e.g. "mirrors[1].weight").
@(require_results)
unmarshal_error_path :: proc(err: ^Unmarshal_Error) -> string {
	if err == nil || err.path_len == 0 {
		return ""
	}
	return string(err.path_buf[:err.path_len])
}

// Path_Seg is one field key or sequence index in an active decoding path.
Path_Seg :: struct {
	key:      string,
	is_index: bool,
	index:    int,
}

// Path_Stack tracks the active field path during decoding without allocating.
Path_Stack :: struct {
	segs:  [MAX_ERROR_PATH]Path_Seg,
	depth: int,
}

path_push_key :: #force_inline proc(ps: ^Path_Stack, key: string) {
	if ps.depth < MAX_ERROR_PATH {
		ps.segs[ps.depth] = Path_Seg{key = key}
	}
	ps.depth += 1
}

path_push_index :: #force_inline proc(ps: ^Path_Stack, idx: int) {
	if ps.depth < MAX_ERROR_PATH {
		ps.segs[ps.depth] = Path_Seg{is_index = true, index = idx}
	}
	ps.depth += 1
}

path_pop :: #force_inline proc(ps: ^Path_Stack) {
	if ps.depth > 0 {
		ps.depth -= 1
	}
}

@(private)
mar_append_path_str :: proc(buf: []u8, pos: ^int, cap: int, s: string) {
	take := min(len(s), cap - pos^)
	if take > 0 {
		copy(buf[pos^:pos^ + take], s[:take])
		pos^ += take
	}
}

// format_error_path renders the active stack into err.path_buf, optionally
// appending an extra trailing key segment (for example an unknown map key).
format_error_path :: proc(ps: ^Path_Stack, err: ^Unmarshal_Error, extra_key := "") {
	n := 0
	cap := len(err.path_buf)
	count := min(ps.depth, MAX_ERROR_PATH)
	for i in 0 ..< count {
		seg := ps.segs[i]
		if seg.is_index {
			idx_buf: [24]u8
			idx_s := fmt.bprintf(idx_buf[:], "[%d]", seg.index)
			mar_append_path_str(err.path_buf[:], &n, cap, idx_s)
		} else {
			if n > 0 {
				mar_append_path_str(err.path_buf[:], &n, cap, ".")
			}
			mar_append_path_str(err.path_buf[:], &n, cap, seg.key)
		}
	}
	if len(extra_key) > 0 {
		if n > 0 {
			mar_append_path_str(err.path_buf[:], &n, cap, ".")
		}
		mar_append_path_str(err.path_buf[:], &n, cap, extra_key)
	}
	err.path_len = u8(n)
}
