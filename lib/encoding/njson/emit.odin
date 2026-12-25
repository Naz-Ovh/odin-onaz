// Ultra-fast JSON DOM emitter and low-level string/indent writers for compact and pretty modes.
package njson
import "base:intrinsics"
import "base:runtime"
import "core:simd"
@(private)
Escape_Entry :: struct { seq: [6]u8, len: u8, }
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
@(private)
Buf_Writer :: struct { dst:  ^[dynamic]u8, data: [^]u8, pos:  int, cap:  int, }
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
	if new_cap < need { new_cap = need }
	if new_cap < 64 { new_cap = 64 }
	if err := non_zero_reserve(w.dst, new_cap); err != .None { return false }
	w.data = raw_data(w.dst^)
	w.cap = cap(w.dst^)
	return true
}
@(private, require_results)
writer_ensure :: #force_inline proc(w: ^Buf_Writer, extra: int) -> bool {
	if extra <= w.cap - w.pos { return true }
	return writer_grow(w, w.pos + extra)
}
@(private, require_results)
writer_flush :: proc(w: ^Buf_Writer) -> bool {
	if err := non_zero_resize(w.dst, w.pos); err != .None { return false }
	return true
}
@(private, require_results)
writer_put_byte :: #force_inline proc(w: ^Buf_Writer, c: u8) -> bool {
	if !writer_ensure(w, 1) { return false }
	w.data[w.pos] = c
	w.pos += 1
	return true
}
@(private, require_results)
writer_put_u32le :: #force_inline proc(w: ^Buf_Writer, v: u32le) -> bool {
	if !writer_ensure(w, 4) { return false }
	intrinsics.unaligned_store((^u32le)(&w.data[w.pos]), v)
	w.pos += 4
	return true
}
@(private, require_results)
is_html_special :: #force_inline proc "contextless" (c: u8) -> bool { return c == '<' || c == '>' || c == '&' }
@(private, require_results)
json_escape16_mask :: #force_inline proc "contextless" (v: simd.u8x16, escape_html: bool) -> simd.u8x16 {
	V :: simd.u8x16
	m := simd.lanes_lt(v, V(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
	if escape_html { m |= simd.lanes_eq(v, V('<')) | simd.lanes_eq(v, V('>')) | simd.lanes_eq(v, V('&')) }
	return m
}
@(private, require_results)
json_escape32_mask :: #force_inline proc "contextless" (v: simd.u8x32, escape_html: bool) -> simd.u8x32 {
	V :: simd.u8x32
	m := simd.lanes_lt(v, V(0x20)) | simd.lanes_eq(v, V('"')) | simd.lanes_eq(v, V('\\'))
	if escape_html { m |= simd.lanes_eq(v, V('<')) | simd.lanes_eq(v, V('>')) | simd.lanes_eq(v, V('&')) }
	return m
}
@(private, require_results)
writer_put_escape :: #force_inline proc(w: ^Buf_Writer, c: u8, escape_html: bool) -> bool {
	if !writer_ensure(w, 6) { return false }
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
@(private, require_results)
// Bounds: writer_ensure n+2 and bytes len n; Alignment: byte/mem_copy; Lifetime: w and bytes live for call, no alias write.
writer_write_raw_string :: proc(w: ^Buf_Writer, bytes: []u8) -> bool #no_bounds_check {
	n := len(bytes)
	if !writer_ensure(w, n + 2) { return false }
	w.data[w.pos] = '"'
	if n > 0 { intrinsics.mem_copy(&w.data[w.pos + 1], raw_data(bytes), n) }
	w.data[w.pos + 1 + n] = '"'
	w.pos += n + 2
	return true
}
@(private, require_results)
// Bounds: SIMD loads guarded by i+16/32<=n, idx<chunk, ensures before writes, tail i<n; Alignment: unaligned loads/stores; Lifetime: s and w live, copy_exact stays in range.
writer_append_json_string :: #force_no_inline proc(w: ^Buf_Writer, s: []u8, escape_html: bool) -> bool #no_bounds_check {
	n := len(s)
	if !writer_put_byte(w, '"') { return false }
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		if n >= 32 {
			base32 := uintptr(raw_data(s))
			for i + 32 <= n {
				v := intrinsics.unaligned_load((^simd.u8x32)(base32 + uintptr(i)))
				bits := transmute(u32)intrinsics.simd_extract_msbs(json_escape32_mask(v, escape_html))
				if bits == 0 {
					if !writer_ensure(w, 32) { return false }
					intrinsics.unaligned_store((^simd.u8x32)(&w.data[w.pos]), v)
					w.pos += 32
					i += 32
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > 0 {
					if !writer_ensure(w, idx + 6) { return false }
					copy_exact_bytes(w.data, w.pos, raw_data(s), i, idx)
					w.pos += idx
				}
				if !writer_put_escape(w, s[i + idx], escape_html) { return false }
				i += idx + 1
			}
		}
		if i + 16 <= n {
			base := uintptr(raw_data(s))
			for i + 16 <= n {
				v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
				bits := transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v, escape_html))
				if bits == 0 {
					if !writer_ensure(w, 16) { return false }
					intrinsics.unaligned_store((^simd.u8x16)(&w.data[w.pos]), v)
					w.pos += 16
					i += 16
					continue
				}
				idx := int(intrinsics.count_trailing_zeros(bits))
				if idx > 0 {
					if !writer_ensure(w, idx + 6) { return false }
					copy_exact_bytes(w.data, w.pos, raw_data(s), i, idx)
					w.pos += idx
				}
				c := s[i + idx]
				if !writer_put_escape(w, c, escape_html) { return false }
				i += idx + 1
			}
		}
	}
	for i < n {
		c := s[i]
		if c < 0x20 || c == '"' || c == '\\' || (escape_html && is_html_special(c)) {
			if !writer_put_escape(w, c, escape_html) { return false }
		} else {
			if !writer_put_byte(w, c) { return false }
		}
		i += 1
	}
	return writer_put_byte(w, '"')
}
@(private, require_results)
append_json_string :: proc(dst: ^[dynamic]u8, s: string, escape_html := false) -> bool {
	w: Buf_Writer
	writer_init(&w, dst)
	if !writer_append_json_string(&w, transmute([]u8)s, escape_html) { return false }
	return writer_flush(&w)
}
@(private, require_results)
writer_indent :: proc(w: ^Buf_Writer, depth, indent: int) -> bool {
	spaces := 0
	if depth > 0 && indent > 0 { spaces = depth * indent }
	if !writer_ensure(w, 1 + spaces) { return false }
	w.data[w.pos] = '\n'
	w.pos += 1
	for i in 0 ..< spaces { w.data[w.pos + i] = ' ' }
	w.pos += spaces
	return true
}
@(private, require_results)
append_indent :: proc(dst: ^[dynamic]u8, depth, indent: int) -> bool {
	w: Buf_Writer
	writer_init(&w, dst)
	if !writer_indent(&w, depth, indent) { return false }
	return writer_flush(&w)
}
@(private, require_results)
// Bounds: ensure 20 then format_u64_dec start in 0..19 so copy lies in pos..pos+20; Alignment: byte/overlapping copy; Lifetime: w valid for call.
emit_u64 :: proc(w: ^Buf_Writer, v: u64) -> bool #no_bounds_check {
	if !writer_ensure(w, 20) { return false }
	start := format_u64_dec(w.data[w.pos:w.pos + 20], v)
	n := 20 - start
	if start > 0 { intrinsics.mem_copy(&w.data[w.pos], &w.data[w.pos + start], n) }
	w.pos += n
	return true
}
@(private, require_results)
// Bounds: ensure 21; negative magnitude 19 digits max in sign+20 span; Alignment: byte/overlapping copy; Lifetime: w valid for call.
emit_i64 :: proc(w: ^Buf_Writer, v: i64) -> bool #no_bounds_check {
	if v >= 0 { return emit_u64(w, u64(v)) }
	if !writer_ensure(w, 21) { return false }
	mag := u64(-(v + 1)) + 1
	start := format_u64_dec(w.data[w.pos + 1:w.pos + 21], mag)
	n := 20 - start
	intrinsics.mem_copy(&w.data[w.pos + 1], &w.data[w.pos + 1 + start], n)
	w.data[w.pos] = '-'
	w.pos += n + 1
	return true
}
// Bounds: writer_ensure(w, 40) covers format_f64_buf's maximum output (24).
@(private, require_results)
emit_float :: proc(w: ^Buf_Writer, bits: u64) -> Marshal_Error {
	if !writer_ensure(w, 40) { return .Out_Of_Memory }
	n, ok := format_f64_buf(w.data[w.pos:w.pos + 40], bits)
	if !ok { return .Invalid_Float }
	w.pos += n
	return .None
}
@(private, require_results)
emit_string_node :: proc(w: ^Buf_Writer, doc: ^Document, node: Node, escape_html: bool) -> Marshal_Error {
	length := int(node_tag_len(node.tag))
	off := int(node.payload)
	if (node_tag_flags(node.tag) & NODE_FLAG_ESCAPED) == 0 {
		src := transmute([]u8)doc.src
		if off < 0 || length < 0 || off > len(src) - length { return .Unsupported_Type }
		bytes := src[off:off + length]
		if escape_html {
			if !writer_append_json_string(w, bytes, true) { return .Out_Of_Memory }
		} else {
			if !writer_write_raw_string(w, bytes) { return .Out_Of_Memory }
		}
		return .None
	}
	if off < 0 || length < 0 || off > len(doc.unescaped) - length { return .Unsupported_Type }
	bytes := doc.unescaped[off:off + length]
	if !writer_append_json_string(w, bytes, escape_html) { return .Out_Of_Memory }
	return .None
}
@(private)
Emit_Frame :: struct { end_id:       Node_Id, kind:         Kind, expect_value: bool, emitted:      bool, }
FRAME_LOCAL_CAP :: 64
@(private)
Frame_Stack :: struct { local:   [FRAME_LOCAL_CAP]Emit_Frame, frames:  [^]Emit_Frame, count:   int, cap:     int, heap:    [dynamic]Emit_Frame, spilled: bool, }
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
		if err := non_zero_resize(&s.heap, new_cap); err != .None { return false }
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
frame_stack_top :: #force_inline proc(s: ^Frame_Stack) -> ^Emit_Frame { return &s.frames[s.count - 1] }
@(private, require_results)
emit_close_frames :: proc(w: ^Buf_Writer, opts: Emit_Opts, frames: ^Frame_Stack, id: Node_Id) -> Marshal_Error {
	pretty := opts.indent > 0
	for frames.count > 0 {
		top := frames.frames[frames.count - 1]
		if top.end_id != id { break }
		if pretty {
			if !writer_indent(w, frames.count - 1, opts.indent) { return .Out_Of_Memory }
		}
		close_ch := u8(']') if top.kind == .Array else u8('}')
		if !writer_put_byte(w, close_ch) { return .Out_Of_Memory }
		frames.count -= 1
	}
	return .None
}
@(private, require_results)
emit_prepare_node :: proc(w: ^Buf_Writer, opts: Emit_Opts, frames: ^Frame_Stack) -> (key_expected: bool, err: Marshal_Error) {
	if frames.count == 0 { return false, .None }
	pretty := opts.indent > 0
	parent := frame_stack_top(frames)
	if parent.kind == .Object {
		if !parent.expect_value {
			if parent.emitted {
				if !writer_put_byte(w, ',') { return false, .Out_Of_Memory }
			}
			parent.emitted = true
			if pretty {
				if !writer_indent(w, frames.count, opts.indent) { return false, .Out_Of_Memory }
			}
			parent.expect_value = true
			return true, .None
		}
		if !writer_put_byte(w, ':') { return false, .Out_Of_Memory }
		if pretty {
			if !writer_put_byte(w, ' ') { return false, .Out_Of_Memory }
		}
		parent.expect_value = false
		return false, .None
	}
	if parent.emitted {
		if !writer_put_byte(w, ',') { return false, .Out_Of_Memory }
	}
	parent.emitted = true
	if pretty {
		if !writer_indent(w, frames.count, opts.indent) { return false, .Out_Of_Memory }
	}
	return false, .None
}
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
			if !writer_ensure(w, 5) { return .Out_Of_Memory }
			intrinsics.unaligned_store((^u32le)(&w.data[w.pos]), u32le(0x736c6166)) // "fals"
			w.data[w.pos + 4] = 'e'
			w.pos += 5
		}
	case .Int:
		if !emit_i64(w, i64(node.payload)) { return .Out_Of_Memory }
	case .Uint:
		if !emit_u64(w, node.payload) { return .Out_Of_Memory }
	case .Float:
		if err := emit_float(w, node.payload); err != .None { return err }
	case .String:
		if err := emit_string_node(w, doc, node, opts.escape_html); err != .None { return err }
	case .Array, .Object:
		open_ch := u8('[') if kind == .Array else u8('{')
		if !writer_put_byte(w, open_ch) { return .Out_Of_Memory }
		count := node_tag_len(node.tag)
		if count == 0 {
			close_ch := u8(']') if kind == .Array else u8('}')
			if !writer_put_byte(w, close_ch) { return .Out_Of_Memory }
		} else {
			frame := Emit_Frame{
				end_id = Node_Id(node.payload),
				kind   = kind,
			}
			if !frame_stack_push(frames, frame) { return .Out_Of_Memory }
		}
	case:
		return .Unsupported_Type
	}
	return .None
}
@(private, require_results)
emit_walk :: proc(w: ^Buf_Writer, doc: ^Document, opts: Emit_Opts, frames: ^Frame_Stack) -> Marshal_Error {
	if doc.root == NO_NODE || int(doc.root) >= len(doc.nodes) { return .Unsupported_Type }
	id := doc.root
	started := false
	for {
		if err := emit_close_frames(w, opts, frames, id); err != .None { return err }
		if frames.count == 0 && started { break }
		if int(id) >= len(doc.nodes) { return .Unsupported_Type }
		node := doc.nodes[int(id)]
		kind := node_tag_kind(node.tag)
		key_expected, perr := emit_prepare_node(w, opts, frames)
		if perr != .None { return perr }
		if key_expected && kind != .String { return .Unsupported_Type }
		if err := emit_node(w, doc, node, kind, opts, frames); err != .None { return err }
		started = true
		id = Node_Id(u32(id) + 1)
	}
	return .None
}
@(private, require_results)
compact_grow :: #force_no_inline proc(dst: ^[dynamic]u8, pos, cur_cap, need: int) -> ([^]u8, int, bool) {
	if pos < 0 || cur_cap < 0 || need < 0 || need > max(int) - pos { return nil, cur_cap, false }
	target := pos + need
	new_cap := max(int)
	if cur_cap <= max(int) / 2 { new_cap = cur_cap * 2 }
	if new_cap < target { new_cap = target }
	if new_cap < 64 { new_cap = 64 }
	if err := non_zero_reserve(dst, new_cap); err != .None { return nil, cur_cap, false }
	return raw_data(dst^), cap(dst^), true
}
@(private, require_results)
compact_ensure :: #force_inline proc(dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, need: int) -> bool {
	if pcap^ - ppos^ >= need { return true }
	nd, nc, ok := compact_grow(dst, ppos^, pcap^, need)
	if !ok { return false }
	pdata^ = nd
	pcap^ = nc
	return true
}
@(private)
// Bounds: caller proves src[soff..soff+n] and dst[doff..doff+n) valid; branches only access [0,n); Alignment: unaligned; Lifetime: buffers live and non-overlapping.
copy_exact_bytes :: #force_no_inline proc "contextless" (dst: [^]u8, doff: int, src: [^]u8, soff: int, n: int) #no_bounds_check {
	if n == 0 { return }
	if n >= 32 {
		when simd.HAS_HARDWARE_SIMD {
			i := 0
			for i + 64 <= n {
				v0 := intrinsics.unaligned_load((^simd.u8x32)(&src[soff + i]))
				v1 := intrinsics.unaligned_load((^simd.u8x32)(&src[soff + i + 32]))
				intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + i]), v0)
				intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + i + 32]), v1)
				i += 64
			}
			if i + 32 <= n {
				v := intrinsics.unaligned_load((^simd.u8x32)(&src[soff + i]))
				intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + i]), v)
				i += 32
			}
			if i < n {
				vt := intrinsics.unaligned_load((^simd.u8x32)(&src[soff + n - 32]))
				intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + n - 32]), vt)
			}
			return
		}
	}
	if n >= 16 {
		a := intrinsics.unaligned_load((^u128)(&src[soff]))
		b := intrinsics.unaligned_load((^u128)(&src[soff + n - 16]))
		intrinsics.unaligned_store((^u128)(&dst[doff]), a)
		intrinsics.unaligned_store((^u128)(&dst[doff + n - 16]), b)
		return
	}
	if n >= 8 {
		a := intrinsics.unaligned_load((^u64le)(&src[soff]))
		b := intrinsics.unaligned_load((^u64le)(&src[soff + n - 8]))
		intrinsics.unaligned_store((^u64le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u64le)(&dst[doff + n - 8]), b)
		return
	}
	if n >= 4 {
		a := intrinsics.unaligned_load((^u32le)(&src[soff]))
		b := intrinsics.unaligned_load((^u32le)(&src[soff + n - 4]))
		intrinsics.unaligned_store((^u32le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u32le)(&dst[doff + n - 4]), b)
		return
	}
	if n >= 2 {
		a := intrinsics.unaligned_load((^u16le)(&src[soff]))
		b := intrinsics.unaligned_load((^u16le)(&src[soff + n - 2]))
		intrinsics.unaligned_store((^u16le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u16le)(&dst[doff + n - 2]), b)
		return
	}
	dst[doff] = src[soff]
}
@(private)
// Bounds: caller proves doff+n writable and soff+avail readable; avail>=8/16 guards scratch loads; fallback exact; Alignment: unaligned; Lifetime: buffers live, non-overlapping.
copy_raw_bytes :: #force_inline proc "contextless" ( dst: [^]u8, doff: int, src: [^]u8, soff: int, n: int, avail: int) #no_bounds_check {
	if n <= 8 {
		if avail >= 8 {
			v := intrinsics.unaligned_load((^u64le)(&src[soff]))
			intrinsics.unaligned_store((^u64le)(&dst[doff]), v)
			return
		}
	} else if n <= 16 {
		when simd.HAS_HARDWARE_SIMD {
			if avail >= 16 {
				v := intrinsics.unaligned_load((^simd.u8x16)(&src[soff]))
				intrinsics.unaligned_store((^simd.u8x16)(&dst[doff]), v)
				return
			}
		}
	}
	copy_exact_bytes(dst, doff, src, soff, n)
}
@(private, require_results)
// Bounds: caller ensured worst-case key bytes; escaped branch also ensures 65 bytes before colon so 64 scalar bytes remain; off/length checked <=src_len; Alignment: unaligned stores; Lifetime: doc/output live for call.
compact_key :: #force_inline proc( dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, doc: ^Document, tag: u64, payload: u64) -> Marshal_Error #no_bounds_check {
	length := int(tag >> 32)
	off := payload
	if ((tag >> 8) & 0xff) == 0 {
		src_len := len(doc.src)
		if off > u64(src_len) || u64(length) > u64(src_len) - off { return .Unsupported_Type }
		data := pdata^
		pos := ppos^
		data[pos] = '"'
		src := transmute([]u8)doc.src
		copy_raw_bytes(data, pos + 1, raw_data(src), int(off), length, src_len - int(off))
		pos += length + 1
		data[pos] = '"'
		data[pos + 1] = ':'
		ppos^ = pos + 2
		return .None
	}
	unesc := doc.unescaped[:]
	unesc_len := len(unesc)
	if off > u64(unesc_len) || u64(length) > u64(unesc_len) - off { return .Unsupported_Type }
	w := Buf_Writer{dst = dst, data = pdata^, pos = ppos^, cap = pcap^}
	if !writer_append_json_string(&w, unesc[int(off):int(off) + length], false) { return .Out_Of_Memory }
	if w.cap - w.pos < 65 {
		nd, nc, ok := compact_grow(dst, w.pos, w.cap, 65)
		if !ok { return .Out_Of_Memory }
		w.data = nd
		w.cap = nc
	}
	w.data[w.pos] = ':'
	w.pos += 1
	pdata^ = w.data
	ppos^ = w.pos
	pcap^ = w.cap
	return .None
}
@(private, require_results)
// Bounds: caller ensured length+18 (covers wide small-string stores); off/length checked against src or unesc; Alignment: unaligned stores; Lifetime: doc/output live for call.
compact_string :: #force_inline proc( dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, doc: ^Document, tag: u64, payload: u64) -> Marshal_Error #no_bounds_check {
	length := int(tag >> 32)
	off := payload
	if ((tag >> 8) & 0xff) == 0 {
		src_len := len(doc.src)
		if off > u64(src_len) || u64(length) > u64(src_len) - off { return .Unsupported_Type }
		need := length + 18
		if pcap^ - ppos^ < need && !compact_ensure(dst, pdata, ppos, pcap, need) { return .Out_Of_Memory }
		data := pdata^
		pos := ppos^
		data[pos] = '"'
		src := transmute([]u8)doc.src
		copy_raw_bytes(data, pos + 1, raw_data(src), int(off), length, src_len - int(off))
		pos += length + 1
		data[pos] = '"'
		ppos^ = pos + 1
		return .None
	}
	unesc := doc.unescaped[:]
	unesc_len := len(unesc)
	if off > u64(unesc_len) || u64(length) > u64(unesc_len) - off { return .Unsupported_Type }
	return compact_escape_string(dst, unesc[int(off):int(off) + length], pdata, ppos, pcap)
}
CF_OBJ :: u64(1) << 32
CF_EMITTED :: u64(1) << 33
CF_END :: u64(0xFFFF_FFFF)
@(private, require_results)
// Bounds: caller ensured 64 bytes or string helper ensured; node payload validated; Alignment: unaligned constant stores; Lifetime: doc/node/output live for call.
compact_scalar :: #force_inline proc( dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, doc: ^Document, node: Node, tag: u64) -> Marshal_Error #no_bounds_check {
	switch Kind(tag & 0xff) {
	case .Null:
		intrinsics.unaligned_store((^u32le)(&pdata^[ppos^]), u32le(0x6c6c756e))
		ppos^ += 4
	case .Bool:
		data := pdata^
		pos := ppos^
		if node.payload != 0 {
			intrinsics.unaligned_store((^u32le)(&data[pos]), u32le(0x65757274))
			pos += 4
		} else {
			intrinsics.unaligned_store((^u32le)(&data[pos]), u32le(0x736c6166))
			data[pos + 4] = 'e'
			pos += 5
		}
		ppos^ = pos
	case .Int:
		data := pdata^
		pos := ppos^
		v := i64(node.payload)
		if v < 0 {
			data[pos] = '-'
			pos += 1
			mag := u64(-(v + 1)) + 1
			pos += write_u64_fwd(&data[pos], mag)
		} else { pos += write_u64_fwd(&data[pos], u64(v)) }
		ppos^ = pos
	case .Uint: ppos^ += write_u64_fwd(&pdata^[ppos^], node.payload)
	case .Float:
		n, ok := format_f64_short(&pdata^[ppos^], node.payload)
		if !ok {
			n, ok = format_f64_ptr(&pdata^[ppos^], node.payload)
			if !ok { return .Invalid_Float }
		}
		ppos^ += n
	case .String: return compact_string(dst, pdata, ppos, pcap, doc, tag, node.payload)
	case .Array, .Object: return .Unsupported_Type
	}
	return .None
}
@(private, require_results)
// Bounds: reserve plus compact_ensure at node/key/close keeps pos+need<=cap; ids validated against n_nodes/end; Alignment: unaligned byte stores; Lifetime: data refreshed on grow, frames/heap live.
emit_compact :: proc(doc: ^Document, dst: ^[dynamic]u8) -> (Marshal_Error, bool) #no_bounds_check {
	nodes := raw_data(doc.nodes)
	n_nodes := u64(len(doc.nodes))
	root := doc.root
	if root == NO_NODE || u64(root) >= n_nodes { return .Unsupported_Type, false }
	data := raw_data(dst^)
	pos := len(dst^)
	cap_n := cap(dst^)
	frames: [16]u64 = ---
	fdata: [^]u64 = &frames[0]
	fdepth := 16
	heap: [dynamic]u64
	heap.allocator = dst.allocator
	if heap.allocator.procedure == nil { heap.allocator = context.allocator }
	defer delete(heap)
	depth := 0
	id := root
	for {
		if depth > 0 && (fdata[depth - 1] & CF_END) == u64(id) {
			old := depth
			for depth > 0 && (fdata[depth - 1] & CF_END) == u64(id) { depth -= 1 }
			if !compact_ensure(dst, &data, &pos, &cap_n, old - depth + 64) { return .Out_Of_Memory, false }
			for k := old - 1; k >= depth; k -= 1 {
				data[pos] = '}' if (fdata[k] & CF_OBJ) != 0 else ']'
				pos += 1
			}
		}
		if depth == 0 && id != root { break }
		if u64(id) >= n_nodes { return .Unsupported_Type, false }
		node := nodes[int(id)]
		tag := node.tag
		kind := Kind(tag & 0xff)
		parent := fdata[depth - 1] if depth > 0 else u64(0)
		if depth > 0 && parent & CF_OBJ != 0 {
			if kind != .String { return .Unsupported_Type, false }
			klen := int(tag >> 32)
			// comma + key + colon + 64 scalar bytes; escaped keys grow inside compact_key.
			if !compact_ensure(dst, &data, &pos, &cap_n, klen + 68) { return .Out_Of_Memory, false }
			if parent & CF_EMITTED != 0 {
				data[pos] = ','
				pos += 1
			}
			fdata[depth - 1] = parent | CF_EMITTED
			if e := compact_key(dst, &data, &pos, &cap_n, doc, tag, node.payload); e != .None { return e, false }
			id = Node_Id(u32(id) + 1)
			if u64(id) >= n_nodes { return .Unsupported_Type, false }
			node = nodes[int(id)]
			tag = node.tag
			kind = Kind(tag & 0xff)
		} else {
			// Keep 64 bytes free after an optional separating comma for compact_scalar.
			if !compact_ensure(dst, &data, &pos, &cap_n, 65) { return .Out_Of_Memory, false }
			if depth > 0 {
				if parent & CF_EMITTED != 0 {
					data[pos] = ','
					pos += 1
				} else { fdata[depth - 1] = parent | CF_EMITTED }
			}
		}
		if kind == .Array || kind == .Object {
			is_obj := kind == .Object
			data[pos] = '{' if is_obj else '['
			pos += 1
			if u32(tag >> 32) == 0 {
				data[pos] = '}' if is_obj else ']'
				pos += 1
			} else {
				end_raw := node.payload
				if end_raw <= u64(id) || end_raw > n_nodes { return .Unsupported_Type, false }
				if depth == fdepth {
					nd, ok := compact_spill_frames(&frames, &heap, depth)
					if !ok { return .Out_Of_Memory, false }
					fdata = nd
					fdepth *= 2
				}
				fdata[depth] = (end_raw & CF_END) | (CF_OBJ if is_obj else 0)
				depth += 1
			}
		} else if e := compact_scalar(dst, &data, &pos, &cap_n, doc, node, tag); e != .None { return e, false }
		id = Node_Id(u32(id) + 1)
	}
	if err := non_zero_resize(dst, pos); err != .None { return .Out_Of_Memory, false }
	return .None, false
}
@(require_results)
emit_to_buffer :: proc(doc: ^Document, dst: ^[dynamic]u8, opts := EMIT_DEFAULT) -> Marshal_Error {
	if doc == nil || dst == nil { return .Unsupported_Type }
	is_compact := opts.indent <= 0 && !opts.escape_html
	reserve_hint := len(doc.src) + 64
	if len(doc.src) == 0 { reserve_hint = len(doc.nodes) * 16 + 64 }
	if reserve_hint > 0 {
		target := len(dst^) + reserve_hint
		if target > cap(dst^) {
			if err := non_zero_reserve(dst, target); err != .None { return .Out_Of_Memory }
		}
	}
	if is_compact {
		err, fallback := emit_compact(doc, dst)
		if !fallback { return err }
	}
	w: Buf_Writer
	writer_init(&w, dst)
	allocator := dst.allocator
	if allocator.procedure == nil { allocator = context.allocator }
	frames: Frame_Stack
	frame_stack_init(&frames, allocator)
	defer delete(frames.heap)
	err := emit_walk(&w, doc, opts, &frames)
	if err != .None { return err }
	if !writer_flush(&w) { return .Out_Of_Memory }
	return .None
}
@(require_results)
emit :: proc(doc: ^Document, opts := EMIT_DEFAULT, allocator := context.allocator) -> (string, Marshal_Error) {
	out, err := emit_bytes(doc, opts, allocator)
	if err != .None { return "", err }
	return string(out), .None
}
@(require_results)
emit_bytes :: proc(doc: ^Document, opts := EMIT_DEFAULT, allocator := context.allocator) -> ([]u8, Marshal_Error) {
	if doc == nil { return nil, .Unsupported_Type }
	if opts.indent <= 0 && !opts.escape_html {
		alloc := allocator
		if alloc.procedure == nil { alloc = context.allocator }
		reserve_hint := len(doc.src) + 64
		if len(doc.src) == 0 { reserve_hint = len(doc.nodes) * 16 + 64 }
		allocated, aerr := alloc.procedure(alloc.data, .Alloc, reserve_hint, align_of(u8), nil, 0)
		if aerr != .None { return nil, .Out_Of_Memory }
		buf: [dynamic]u8
		raw := (^runtime.Raw_Dynamic_Array)(&buf)
		raw.data = raw_data(allocated)
		raw.len = 0
		raw.cap = len(allocated)
		raw.allocator = alloc
		err, fallback := emit_compact(doc, &buf)
		if fallback { err = emit_to_buffer(doc, &buf, opts) }
		if err != .None {
			delete(buf)
			return nil, err
		}
		return buf[:], .None
	}
	buf: [dynamic]u8
	buf.allocator = allocator
	err := emit_to_buffer(doc, &buf, opts)
	if err != .None {
		delete(buf)
		return nil, err
	}
	return buf[:], .None
}
