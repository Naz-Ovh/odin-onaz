package jsonrpc

import "base:intrinsics"
import "base:runtime"
import "core:simd"
import "core:strings"

// Request_Writer reserves Builder capacity and writes through its raw bytes.
Request_Writer :: struct {
	dst:  ^[dynamic]u8,
	data: [^]u8,
	pos:  int,
	cap:  int,
}

// request_writer_init opens a writer at the Builder's current length.
request_writer_init :: #force_inline proc(w: ^Request_Writer, b: ^strings.Builder) {
	w.dst = &b.buf
	w.pos = len(b.buf)
	w.data = raw_data(b.buf)
	w.cap = cap(b.buf)
}

// request_writer_grow makes room for need bytes past pos with the growth
// rule of append: twice the capacity plus the new bytes, at least 8.
@(require_results)
request_writer_grow :: proc(w: ^Request_Writer, need: int) -> bool {
	if need < 0 || need > max(int) - w.pos {
		return false
	}
	new_cap := w.pos + need
	extra := max(need, 8)
	if w.cap <= (max(int) - extra) / 2 {
		new_cap = 2 * w.cap + extra
	}
	if err := non_zero_reserve(w.dst, new_cap); err != .None {
		return false
	}
	w.data = raw_data(w.dst^)
	w.cap = cap(w.dst^)
	return true
}

// request_writer_ensure reports whether need bytes fit past pos.
request_writer_ensure :: #force_inline proc(w: ^Request_Writer, need: int) -> bool {
	if need <= w.cap - w.pos {
		return true
	}
	return request_writer_grow(w, need)
}

// request_writer_flush commits pos as the Builder's new length.
request_writer_flush :: #force_inline proc(w: ^Request_Writer) {
	// #no_bounds_check proof: writes are guarded by ensure so 0 <= pos <= cap,
	// and this only updates the dynamic array length header.
	(^runtime.Raw_Dynamic_Array)(w.dst).len = w.pos
}

// request_writer_write_bytes copies src into reserved space.
request_writer_write_bytes :: #force_inline proc(w: ^Request_Writer, src: []u8) -> bool {
	n := len(src)
	if n <= 0 {
		return true
	}
	if !request_writer_ensure(w, n) {
		return false
	}
	// #no_bounds_check proof: ensure proved pos+n <= cap, so the indexed
	// range [pos, pos+n) lies inside the Builder allocation.
	intrinsics.mem_copy(&w.data[w.pos], raw_data(src), n)
	w.pos += n
	return true
}

// request_writer_write_string copies a string into reserved space.
request_writer_write_string :: #force_inline proc(w: ^Request_Writer, s: string) -> bool {
	return request_writer_write_bytes(w, transmute([]u8)s)
}

// request_writer_write_byte appends one byte into reserved space.
request_writer_write_byte :: #force_inline proc(w: ^Request_Writer, c: u8) -> bool {
	if !request_writer_ensure(w, 1) {
		return false
	}
	// #no_bounds_check proof: ensure reserved pos+1 <= cap.
	w.data[w.pos] = c
	w.pos += 1
	return true
}

// JSON_SEP_MODE maps a last byte: 0 needs a comma, 1 suppresses it,
// 2 skips trailing whitespace before deciding.
@(private, rodata)
JSON_SEP_MODE := [256]u8{
	1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 2, 0, 0, 2, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
}

// request_writer_param_sep writes a comma unless the last non-whitespace byte
// already opens or separates a JSON array/object value.
request_writer_param_sep :: #force_inline proc(w: ^Request_Writer) -> bool {
	if w.pos <= 0 {
		return true
	}
	// #no_bounds_check proof: pos > 0 and pos <= cap, so pos-1 is in data.
	mode := JSON_SEP_MODE[w.data[w.pos - 1]]
	if mode == 2 {
		mode = 1
		for i := w.pos - 2; i >= 0; i -= 1 {
			// #no_bounds_check proof: 0 <= i < pos <= cap.
			m := JSON_SEP_MODE[w.data[i]]
			if m != 2 {
				mode = m
				break
			}
		}
	}
	if mode == 0 {
		if !request_writer_ensure(w, 1) {
			return false
		}
		// #no_bounds_check proof: ensure reserved pos+1 <= cap.
		w.data[w.pos] = ','
		w.pos += 1
	}
	return true
}

// request_writer_write_quoted_string writes s as a JSON string literal into
// the writer's reserved space.
request_writer_write_quoted_string :: #force_inline proc(w: ^Request_Writer, s: string) -> bool {
	n := len(s)
	when simd.HAS_HARDWARE_SIMD {
		if n >= 8 && n <= 15 {
			sp := raw_data(transmute([]u8)s)
			if json_chunk8_plain(sp, 0, n) {
				if !request_writer_ensure(w, n + 2) {
					return false
				}
				// #no_bounds_check proof: ensure proved pos+n+2 <= cap.
				w.data[w.pos] = '"'
				w.pos += 1
				json_copy_run(&w.data[w.pos], sp, n)
				w.pos += n
				w.data[w.pos] = '"'
				w.pos += 1
				return true
			}
		}
	}
	if n > max(int) - 2 || !request_writer_ensure(w, n + 2) {
		return false
	}
	start := w.pos
	// #no_bounds_check proof: ensure proved pos+n+2 <= cap before writes.
	w.data[w.pos] = '"'
	w.pos += 1
	end, ok := json_string_escape_into(w.data, w.cap - 1, w.pos, s, false)
	if !ok {
		escaped_len, len_ok := json_string_escaped_len(s)
		if !len_ok || escaped_len > max(int) - 2 {
			return false
		}
		w.pos = start
		if !request_writer_ensure(w, escaped_len + 2) {
			return false
		}
		// #no_bounds_check proof: re-ensure proved pos+escaped_len+2 <= cap.
		w.data[w.pos] = '"'
		w.pos += 1
		end, ok = json_string_escape_into(w.data, w.cap - 1, w.pos, s, false)
		if !ok {
			return false
		}
	}
	// #no_bounds_check proof: escape_into was bounded by cap-1, so the
	// closing quote at end fits below cap.
	w.pos = end
	w.data[w.pos] = '"'
	w.pos += 1
	return true
}
