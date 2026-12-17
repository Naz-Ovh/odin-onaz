// Ultra-fast JSON DOM emitter and low-level JSON string/indent writers.
// Compact output writes through a direct-pointer pre-sized buffer cursor and
// uses portable core:simd clean-chunk string escaping. Pure Odin, WASM-safe.
package onaz_json

import "base:intrinsics"
import "base:runtime"
import "core:simd"

// Escape_Entry stores one JSON escape sequence for a special byte; len == 0
// marks bytes that are copied unchanged.
@(private)
Escape_Entry :: struct {
	seq: [6]u8,
	len: u8,
}

// escape_table maps control, quote, and backslash bytes to their JSON escape
// sequences. Lowercase hex is used for \u00XX escapes.
@(private, rodata)
escape_table := [256]Escape_Entry{
	0x00 = {seq = {'\\', 'u', '0', '0', '0', '0'}, len = 6},
	0x01 = {seq = {'\\', 'u', '0', '0', '0', '1'}, len = 6},
	0x02 = {seq = {'\\', 'u', '0', '0', '0', '2'}, len = 6},
	0x03 = {seq = {'\\', 'u', '0', '0', '0', '3'}, len = 6},
	0x04 = {seq = {'\\', 'u', '0', '0', '0', '4'}, len = 6},
	0x05 = {seq = {'\\', 'u', '0', '0', '0', '5'}, len = 6},
	0x06 = {seq = {'\\', 'u', '0', '0', '0', '6'}, len = 6},
	0x07 = {seq = {'\\', 'u', '0', '0', '0', '7'}, len = 6},
	0x08 = {seq = {'\\', 'b', 0, 0, 0, 0}, len = 2},
	0x09 = {seq = {'\\', 't', 0, 0, 0, 0}, len = 2},
	0x0a = {seq = {'\\', 'n', 0, 0, 0, 0}, len = 2},
	0x0b = {seq = {'\\', 'u', '0', '0', '0', 'b'}, len = 6},
	0x0c = {seq = {'\\', 'f', 0, 0, 0, 0}, len = 2},
	0x0d = {seq = {'\\', 'r', 0, 0, 0, 0}, len = 2},
	0x0e = {seq = {'\\', 'u', '0', '0', '0', 'e'}, len = 6},
	0x0f = {seq = {'\\', 'u', '0', '0', '0', 'f'}, len = 6},
	0x10 = {seq = {'\\', 'u', '0', '0', '1', '0'}, len = 6},
	0x11 = {seq = {'\\', 'u', '0', '0', '1', '1'}, len = 6},
	0x12 = {seq = {'\\', 'u', '0', '0', '1', '2'}, len = 6},
	0x13 = {seq = {'\\', 'u', '0', '0', '1', '3'}, len = 6},
	0x14 = {seq = {'\\', 'u', '0', '0', '1', '4'}, len = 6},
	0x15 = {seq = {'\\', 'u', '0', '0', '1', '5'}, len = 6},
	0x16 = {seq = {'\\', 'u', '0', '0', '1', '6'}, len = 6},
	0x17 = {seq = {'\\', 'u', '0', '0', '1', '7'}, len = 6},
	0x18 = {seq = {'\\', 'u', '0', '0', '1', '8'}, len = 6},
	0x19 = {seq = {'\\', 'u', '0', '0', '1', '9'}, len = 6},
	0x1a = {seq = {'\\', 'u', '0', '0', '1', 'a'}, len = 6},
	0x1b = {seq = {'\\', 'u', '0', '0', '1', 'b'}, len = 6},
	0x1c = {seq = {'\\', 'u', '0', '0', '1', 'c'}, len = 6},
	0x1d = {seq = {'\\', 'u', '0', '0', '1', 'd'}, len = 6},
	0x1e = {seq = {'\\', 'u', '0', '0', '1', 'e'}, len = 6},
	0x1f = {seq = {'\\', 'u', '0', '0', '1', 'f'}, len = 6},
	0x22 = {seq = {'\\', '"', 0, 0, 0, 0}, len = 2},
	0x5c = {seq = {'\\', '\\', 0, 0, 0, 0}, len = 2},
}

// Buf_Writer is a flat direct-pointer cursor over a dynamic byte buffer.
// pos always lies in [0, cap]; writer_ensure guarantees space before writes.
@(private)
Buf_Writer :: struct {
	dst:  ^[dynamic]u8,
	data: [^]u8,
	pos:  int,
	cap:  int,
}

@(private)
writer_init :: proc(w: ^Buf_Writer, dst: ^[dynamic]u8) {
	w.dst = dst
	w.pos = len(dst^)
	w.data = raw_data(dst^)
	w.cap = cap(dst^)
}

@(private, require_results)
writer_grow :: proc(w: ^Buf_Writer, need: int) -> bool {
	new_cap := w.cap * 2
	if new_cap < need {
		new_cap = need
	}
	if new_cap < 64 {
		new_cap = 64
	}
	if err := non_zero_reserve(w.dst, new_cap); err != .None {
		return false
	}
	w.data = raw_data(w.dst^)
	w.cap = cap(w.dst^)
	return true
}

// writer_ensure guarantees w.pos + extra <= w.cap on success, so subsequent
// writes into w.data[w.pos:] stay inside the allocation without bounds checks.
@(private, require_results)
writer_ensure :: #force_inline proc(w: ^Buf_Writer, extra: int) -> bool {
	if extra <= w.cap - w.pos {
		return true
	}
	return writer_grow(w, w.pos + extra)
}

@(private, require_results)
writer_flush :: proc(w: ^Buf_Writer) -> bool {
	if err := non_zero_resize(w.dst, w.pos); err != .None {
		return false
	}
	return true
}

@(private, require_results)
writer_put_byte :: #force_inline proc(w: ^Buf_Writer, c: u8) -> bool {
	if !writer_ensure(w, 1) {
		return false
	}
	w.data[w.pos] = c
	w.pos += 1
	return true
}

@(private, require_results)
writer_put_u32le :: #force_inline proc(w: ^Buf_Writer, v: u32le) -> bool {
	if !writer_ensure(w, 4) {
		return false
	}
	intrinsics.unaligned_store((^u32le)(&w.data[w.pos]), v)
	w.pos += 4
	return true
}

@(private, require_results)
is_html_special :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == '<' || c == '>' || c == '&'
}

// json_escape16_mask sets the MSB of every lane that needs escaping. Bytes
// >= 0x80 are compared unsigned and never match, so UTF-8 passes through.
@(private, require_results)
json_escape16_mask :: #force_inline proc "contextless" (v: simd.u8x16, escape_html: bool) -> simd.u8x16 {
	V :: simd.u8x16
	m := simd.lanes_lt(v, V(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
	if escape_html {
		m |= simd.lanes_eq(v, V('<')) | simd.lanes_eq(v, V('>')) | simd.lanes_eq(v, V('&'))
	}
	return m
}

// writer_put_escape writes the escape sequence for one special byte c. The
// caller has ensured capacity; this proc also ensures 6 bytes so the 4+2
// unaligned store is always in bounds even when only 1 or 2 bytes are kept.
@(private, require_results)
writer_put_escape :: proc(w: ^Buf_Writer, c: u8, escape_html: bool) -> bool {
	if !writer_ensure(w, 6) {
		return false
	}
	seq: [6]u8
	length: int
	if escape_html && c == '<' {
		seq = {'\\', 'u', '0', '0', '3', 'c'}
		length = 6
	} else if escape_html && c == '>' {
		seq = {'\\', 'u', '0', '0', '3', 'e'}
		length = 6
	} else if escape_html && c == '&' {
		seq = {'\\', 'u', '0', '0', '2', '6'}
		length = 6
	} else {
		entry := escape_table[c]
		if entry.len == 0 {
			seq[0] = c
			length = 1
		} else {
			seq = entry.seq
			length = int(entry.len)
		}
	}
	// Bounds: writer_ensure above proves w.pos + 6 <= w.cap, and seq is a
	// 6-byte local array; the stores are unaligned and stay in capacity.
	intrinsics.unaligned_store(
		(^u32le)(&w.data[w.pos]),
		intrinsics.unaligned_load((^u32le)(&seq[0])),
	)
	intrinsics.unaligned_store(
		(^u16le)(&w.data[w.pos + 4]),
		intrinsics.unaligned_load((^u16le)(&seq[4])),
	)
	w.pos += length
	return true
}

// writer_write_raw_string emits a pre-validated JSON-clean string without
// scanning it: quote + bytes + quote.
// Bounds: writer_ensure(w, n + 2) proves all writes lie in [pos, pos+n+2) of
// w.data; bytes has len n and its raw_data is valid for n bytes. Alignment:
// byte accesses need no alignment and mem_copy handles both pointers. Lifetime:
// bytes and w remain alive for the call and the buffer is not mutated by copy.
@(private, require_results)
writer_write_raw_string :: proc(w: ^Buf_Writer, bytes: []u8) -> bool #no_bounds_check {
	n := len(bytes)
	if !writer_ensure(w, n + 2) {
		return false
	}
	w.data[w.pos] = '"'
	if n > 0 {
		intrinsics.mem_copy(&w.data[w.pos + 1], raw_data(bytes), n)
	}
	w.data[w.pos + 1 + n] = '"'
	w.pos += n + 2
	return true
}

// writer_append_json_string emits quote + escaped(s) + quote into w.
// Bounds: the SIMD loop only loads when i+16 <= n (raw base + uintptr(i) is in
// bounds for 16 bytes). ctz(bits) yields idx in 0..15, so s[i+idx] and the
// idx-byte prefix copy lie within [i, i+16) <= n. Every output write is
// preceded by writer_ensure for the needed bytes; w.data is refreshed by
// writer_ensure on reallocation. The scalar tail checks i < n. Alignment:
// unaligned_load/unaligned_store accept arbitrary byte alignment. Lifetime:
// input bytes and w.dst stay alive for the call and do not alias.
@(private, require_results)
writer_append_json_string :: proc(w: ^Buf_Writer, s: []u8, escape_html: bool) -> bool #no_bounds_check {
	n := len(s)
	if !writer_put_byte(w, '"') {
		return false
	}
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		if n >= 16 {
			base := uintptr(raw_data(s))
			for i + 16 <= n {
				v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
				bits := transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v, escape_html))
				if bits == 0 {
					if !writer_ensure(w, 16) {
						return false
					}
					intrinsics.unaligned_store((^simd.u8x16)(&w.data[w.pos]), v)
					w.pos += 16
					i += 16
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > 0 {
					if !writer_ensure(w, idx + 6) {
						return false
					}
					intrinsics.mem_copy(&w.data[w.pos], &s[i], idx)
					w.pos += idx
				}
				c := s[i + idx]
				if !writer_put_escape(w, c, escape_html) {
					return false
				}
				i += idx + 1
			}
		}
	}
	for i < n {
		c := s[i]
		if c < 0x20 || c == '"' || c == '\\' || (escape_html && is_html_special(c)) {
			if !writer_put_escape(w, c, escape_html) {
				return false
			}
		} else {
			if !writer_put_byte(w, c) {
				return false
			}
		}
		i += 1
	}
	return writer_put_byte(w, '"')
}

// append_json_string appends a quoted, JSON-escaped copy of s into dst.
@(private, require_results)
append_json_string :: proc(dst: ^[dynamic]u8, s: string, escape_html := false) -> bool {
	w: Buf_Writer
	writer_init(&w, dst)
	if !writer_append_json_string(&w, transmute([]u8)s, escape_html) {
		return false
	}
	return writer_flush(&w)
}

// writer_indent writes newline followed by depth*indent spaces.
@(private, require_results)
writer_indent :: proc(w: ^Buf_Writer, depth, indent: int) -> bool {
	spaces := 0
	if depth > 0 && indent > 0 {
		spaces = depth * indent
	}
	if !writer_ensure(w, 1 + spaces) {
		return false
	}
	w.data[w.pos] = '\n'
	w.pos += 1
	for i in 0 ..< spaces {
		w.data[w.pos + i] = ' '
	}
	w.pos += spaces
	return true
}

// append_indent appends a newline followed by depth*indent spaces into dst.
@(private, require_results)
append_indent :: proc(dst: ^[dynamic]u8, depth, indent: int) -> bool {
	w: Buf_Writer
	writer_init(&w, dst)
	if !writer_indent(&w, depth, indent) {
		return false
	}
	return writer_flush(&w)
}

// emit_u64 writes v as decimal digits directly into the reserved output span.
// Bounds: writer_ensure(w, 20) makes the 20-byte slice valid; format_u64_dec
// returns start in 0..19, so n = 20-start bytes fit in [pos, pos+20).
// Alignment: byte accesses and overlapping mem_copy need no alignment. Lifetime:
// w.dst and w.data stay alive for the call.
@(private, require_results)
emit_u64 :: proc(w: ^Buf_Writer, v: u64) -> bool #no_bounds_check {
	if !writer_ensure(w, 20) {
		return false
	}
	start := format_u64_dec(w.data[w.pos:w.pos + 20], v)
	n := 20 - start
	if start > 0 {
		intrinsics.mem_copy(&w.data[w.pos], &w.data[w.pos + start], n)
	}
	w.pos += n
	return true
}

// emit_i64 writes v as decimal digits directly into the reserved output span.
// Bounds: writer_ensure(w, 21) makes the sign slot plus 20-digit workspace
// valid; format_u64_dec returns start in 1..19 for negative magnitudes (at
// most 19 digits), so 1+n bytes fit starting at w.pos. Alignment: byte accesses
// and overlapping mem_copy need no alignment. Lifetime: w.dst and w.data stay
// alive for the call.
@(private, require_results)
emit_i64 :: proc(w: ^Buf_Writer, v: i64) -> bool #no_bounds_check {
	if v >= 0 {
		return emit_u64(w, u64(v))
	}
	if !writer_ensure(w, 21) {
		return false
	}
	mag := u64(-(v + 1)) + 1
	start := format_u64_dec(w.data[w.pos + 1:w.pos + 21], mag)
	n := 20 - start
	intrinsics.mem_copy(&w.data[w.pos + 1], &w.data[w.pos + 1 + start], n)
	w.data[w.pos] = '-'
	w.pos += n + 1
	return true
}

// emit_float writes finite f64 bits; non-finite values return .Invalid_Float.
// Bounds: writer_ensure(w, 40) covers format_f64_buf's maximum output (24).
@(private, require_results)
emit_float :: proc(w: ^Buf_Writer, bits: u64) -> Marshal_Error {
	if !writer_ensure(w, 40) {
		return .Out_Of_Memory
	}
	n, ok := format_f64_buf(w.data[w.pos:w.pos + 40], bits)
	if !ok {
		return .Invalid_Float
	}
	w.pos += n
	return .None
}

// emit_string_node writes one DOM string node using the zero-scan clean fast
// path when the node borrows unescaped valid JSON source and HTML escaping is
// disabled; otherwise it runs the SIMD escape writer.
@(private, require_results)
emit_string_node :: proc(w: ^Buf_Writer, doc: ^Document, node: Node, escape_html: bool) -> Marshal_Error {
	length := int(node_tag_len(node.tag))
	off := int(node.payload)
	if (node_tag_flags(node.tag) & NODE_FLAG_ESCAPED) == 0 {
		src := transmute([]u8)doc.src
		if off < 0 || length < 0 || off > len(src) - length {
			return .Unsupported_Type
		}
		bytes := src[off:off + length]
		if escape_html {
			if !writer_append_json_string(w, bytes, true) {
				return .Out_Of_Memory
			}
		} else {
			if !writer_write_raw_string(w, bytes) {
				return .Out_Of_Memory
			}
		}
		return .None
	}
	if off < 0 || length < 0 || off > len(doc.unescaped) - length {
		return .Unsupported_Type
	}
	bytes := doc.unescaped[off:off + length]
	if !writer_append_json_string(w, bytes, escape_html) {
		return .Out_Of_Memory
	}
	return .None
}

@(private)
Emit_Frame :: struct {
	end_id:       Node_Id,
	kind:         Kind,
	expect_value: bool,
	emitted:      bool,
}

FRAME_LOCAL_CAP :: 64

@(private)
Frame_Stack :: struct {
	local:   [FRAME_LOCAL_CAP]Emit_Frame,
	frames:  [^]Emit_Frame,
	count:   int,
	cap:     int,
	heap:    [dynamic]Emit_Frame,
	spilled: bool,
}

@(private)
frame_stack_init :: proc(s: ^Frame_Stack, allocator: runtime.Allocator) {
	s.frames = raw_data(s.local[:])
	s.count = 0
	s.cap = FRAME_LOCAL_CAP
	s.heap.allocator = allocator
	s.spilled = false
}

@(private, require_results)
frame_stack_push :: proc(s: ^Frame_Stack, frame: Emit_Frame) -> bool {
	if s.count == s.cap {
		new_cap := s.cap * 2
		if err := non_zero_resize(&s.heap, new_cap); err != .None {
			return false
		}
		if !s.spilled {
			copy(s.heap[:s.count], s.local[:s.count])
			s.spilled = true
		}
		s.frames = raw_data(s.heap)
		s.cap = new_cap
	}
	s.frames[s.count] = frame
	s.count += 1
	return true
}

@(private, require_results)
frame_stack_top :: #force_inline proc(s: ^Frame_Stack) -> ^Emit_Frame {
	return &s.frames[s.count - 1]
}

// emit_close_frames emits closing brackets (with pretty indentation) for all
// containers whose subtree ends at id, innermost first.
@(private, require_results)
emit_close_frames :: proc(w: ^Buf_Writer, opts: Emit_Opts, frames: ^Frame_Stack, id: Node_Id) -> Marshal_Error {
	pretty := opts.indent > 0
	for frames.count > 0 {
		top := frames.frames[frames.count - 1]
		if top.end_id != id {
			break
		}
		if pretty {
			if !writer_indent(w, frames.count - 1, opts.indent) {
				return .Out_Of_Memory
			}
		}
		close_ch := u8(']') if top.kind == .Array else u8('}')
		if !writer_put_byte(w, close_ch) {
			return .Out_Of_Memory
		}
		frames.count -= 1
	}
	return .None
}

@(private, require_results)
emit_prepare_node :: proc(w: ^Buf_Writer, opts: Emit_Opts, frames: ^Frame_Stack) -> (key_expected: bool, err: Marshal_Error) {
	if frames.count == 0 {
		return false, .None
	}
	pretty := opts.indent > 0
	parent := frame_stack_top(frames)
	if parent.kind == .Object {
		if !parent.expect_value {
			if parent.emitted {
				if !writer_put_byte(w, ',') {
					return false, .Out_Of_Memory
				}
			}
			parent.emitted = true
			if pretty {
				if !writer_indent(w, frames.count, opts.indent) {
					return false, .Out_Of_Memory
				}
			}
			parent.expect_value = true
			return true, .None
		}
		if !writer_put_byte(w, ':') {
			return false, .Out_Of_Memory
		}
		if pretty {
			if !writer_put_byte(w, ' ') {
				return false, .Out_Of_Memory
			}
		}
		parent.expect_value = false
		return false, .None
	}
	if parent.emitted {
		if !writer_put_byte(w, ',') {
			return false, .Out_Of_Memory
		}
	}
	parent.emitted = true
	if pretty {
		if !writer_indent(w, frames.count, opts.indent) {
			return false, .Out_Of_Memory
		}
	}
	return false, .None
}

// emit_node writes one scalar or opens one container, pushing a traversal
// frame for non-empty arrays and objects.
@(private, require_results)
emit_node :: proc(w: ^Buf_Writer, doc: ^Document, node: Node, kind: Kind, opts: Emit_Opts, frames: ^Frame_Stack) -> Marshal_Error {
	switch kind {
	case .Null:
		if !writer_put_u32le(w, u32le(0x6c6c756e)) { // "null"
			return .Out_Of_Memory
		}
	case .Bool:
		if node.payload != 0 {
			if !writer_put_u32le(w, u32le(0x65757274)) { // "true"
				return .Out_Of_Memory
			}
		} else {
			if !writer_ensure(w, 5) {
				return .Out_Of_Memory
			}
			intrinsics.unaligned_store((^u32le)(&w.data[w.pos]), u32le(0x736c6166)) // "fals"
			w.data[w.pos + 4] = 'e'
			w.pos += 5
		}
	case .Int:
		if !emit_i64(w, i64(node.payload)) {
			return .Out_Of_Memory
		}
	case .Uint:
		if !emit_u64(w, node.payload) {
			return .Out_Of_Memory
		}
	case .Float:
		if err := emit_float(w, node.payload); err != .None {
			return err
		}
	case .String:
		if err := emit_string_node(w, doc, node, opts.escape_html); err != .None {
			return err
		}
	case .Array, .Object:
		open_ch := u8('[') if kind == .Array else u8('{')
		if !writer_put_byte(w, open_ch) {
			return .Out_Of_Memory
		}
		count := node_tag_len(node.tag)
		if count == 0 {
			close_ch := u8(']') if kind == .Array else u8('}')
			if !writer_put_byte(w, close_ch) {
				return .Out_Of_Memory
			}
		} else {
			frame := Emit_Frame{
				end_id = Node_Id(node.payload),
				kind   = kind,
			}
			if !frame_stack_push(frames, frame) {
				return .Out_Of_Memory
			}
		}
	case:
		return .Unsupported_Type
	}
	return .None
}

// emit_walk serializes the pre-order DOM tape iteratively with an explicit
// container stack, so arbitrarily deep valid documents emit without recursion.
@(private, require_results)
emit_walk :: proc(w: ^Buf_Writer, doc: ^Document, opts: Emit_Opts, frames: ^Frame_Stack) -> Marshal_Error {
	if doc.root == NO_NODE || int(doc.root) >= len(doc.nodes) {
		return .Unsupported_Type
	}
	id := doc.root
	started := false
	for {
		if err := emit_close_frames(w, opts, frames, id); err != .None {
			return err
		}
		if frames.count == 0 && started {
			break
		}
		if int(id) >= len(doc.nodes) {
			return .Unsupported_Type
		}
		node := doc.nodes[int(id)]
		kind := node_tag_kind(node.tag)
		key_expected, perr := emit_prepare_node(w, opts, frames)
		if perr != .None {
			return perr
		}
		if key_expected && kind != .String {
			return .Unsupported_Type
		}
		if err := emit_node(w, doc, node, kind, opts, frames); err != .None {
			return err
		}
		started = true
		id = Node_Id(u32(id) + 1)
	}
	return .None
}

// emit_to_buffer appends the compact or pretty JSON serialization of doc to
// dst. On failure dst's visible length is unchanged.
@(require_results)
emit_to_buffer :: proc(doc: ^Document, dst: ^[dynamic]u8, opts := EMIT_DEFAULT) -> Marshal_Error {
	if doc == nil || dst == nil {
		return .Unsupported_Type
	}
	reserve_hint := 0
	if len(doc.src) > 0 {
		reserve_hint = len(doc.src)
	} else {
		reserve_hint = len(doc.nodes) * 12
	}
	if reserve_hint > 0 {
		target := len(dst^) + reserve_hint
		if target > cap(dst^) {
			if err := non_zero_reserve(dst, target); err != .None {
				return .Out_Of_Memory
			}
		}
	}
	w: Buf_Writer
	writer_init(&w, dst)
	allocator := dst.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	frames: Frame_Stack
	frame_stack_init(&frames, allocator)
	defer delete(frames.heap)
	err := emit_walk(&w, doc, opts, &frames)
	if err != .None {
		return err
	}
	if !writer_flush(&w) {
		return .Out_Of_Memory
	}
	return .None
}

// emit returns the JSON serialization of doc as an owned string allocated
// with allocator.
@(require_results)
emit :: proc(doc: ^Document, opts := EMIT_DEFAULT, allocator := context.allocator) -> (string, Marshal_Error) {
	out, err := emit_bytes(doc, opts, allocator)
	if err != .None {
		return "", err
	}
	return string(out), .None
}

// emit_bytes returns the JSON serialization of doc as an owned byte slice
// allocated with allocator.
@(require_results)
emit_bytes :: proc(doc: ^Document, opts := EMIT_DEFAULT, allocator := context.allocator) -> ([]u8, Marshal_Error) {
	buf: [dynamic]u8
	buf.allocator = allocator
	err := emit_to_buffer(doc, &buf, opts)
	if err != .None {
		delete(buf)
		return nil, err
	}
	return buf[:], .None
}
