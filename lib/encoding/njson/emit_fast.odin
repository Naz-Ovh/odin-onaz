// Fast compact JSON DOM writer: one register-resident pass over Document.nodes.
package njson

import "base:intrinsics"
import "core:math/bits"

@(private, require_results)
// Bounds: out has 40 bytes, exp_raw rechecked, POW5 retry skipped; Alignment: unaligned; Lifetime: out live, tables rodata.
format_f64_after_short :: proc(out: [^]u8, raw: u64) -> (int, bool) #no_bounds_check {
	exp_raw := (raw >> 52) & 0x7ff
	if exp_raw == 0x7ff { return 0, false }
	p := 0
	if (raw >> 63) != 0 {
		out[0] = '-'
		p = 1
	}
	if (raw << 1) == 0 {
		out[p] = '0'
		out[p + 1] = '.'
		out[p + 2] = '0'
		return p + 3, true
	}
	sig_raw := raw & 0x000f_ffff_ffff_ffff
	if exp_raw != 0 {
		sig_bin := sig_raw | (u64(1) << 52)
		exp_bin := i32(exp_raw) - 1023 - 52
		if exp_bin >= -52 && exp_bin <= 0 && bits.count_trailing_zeros(sig_bin) >= u64(-exp_bin) {
			val := sig_bin >> (uint(-exp_bin) & 63)
			n := write_u64_fwd(&out[p], val)
			out[p + n] = '.'
			out[p + n + 1] = '0'
			return p + n + 2, true
		}
		sig_dec, exp_dec := f64_bin_to_dec(sig_raw, u32(exp_raw), sig_bin, exp_bin)
		sig_len := 16 + (1 if sig_dec >= 10_000_000_000_000_000 else 0)
		count := write_u64_len_16_to_17_trim(&out[p], sig_dec)
		return format_f64_digits(out, p, count, sig_len + int(exp_dec))
	}
	sig_dec, exp_dec := f64_shortest_dec(raw)
	count := write_u64_fwd(&out[p], sig_dec)
	return format_f64_digits(out, p, count, int(exp_dec) + count)
}
@(private)
// Bounds: caller leaves >=64 free after a key/top check, so n<=32 writes at most
// 32-byte copy + quote/comma inside it; longer strings check n+35 or grow safely;
// Alignment: unaligned; Lifetime: output live.
compact_emit_value_string :: #force_inline proc( dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, src: [^]u8, src_len: u64, off_payload, n_payload: u64) -> Marshal_Error #no_bounds_check {
	off := off_payload
	n64 := n_payload
	if off > src_len || n64 > src_len - off { return .Unsupported_Type }
	n := int(n64)
	data := pdata^
	pos := ppos^
	if n <= 32 {
		data[pos] = '"'
		copy_wide(data, pos + 1, src, int(off), n, int(src_len - off))
		pos += n + 1
		intrinsics.unaligned_store((^u16le)(&data[pos]), u16le(0x2c22))
		pos += 2
		ppos^ = pos
		return .None
	}
	cap_n := pcap^
	if cap_n - pos >= n + 3 + 32 {
		data[pos] = '"'
		copy_wide(data, pos + 1, src, int(off), n, int(src_len - off))
		pos += n + 1
	} else {
		c := cold_plain_string(dst, data, pos, cap_n, src, off, n64)
		if !c.ok { return .Out_Of_Memory }
		data = c.data
		pos = c.pos
		cap_n = c.cap
	}
	intrinsics.unaligned_store((^u16le)(&data[pos]), u16le(0x2c22))
	pos += 2
	pdata^ = data
	ppos^ = pos
	pcap^ = cap_n
	return .None
}

@(private)
// Bounds: plain key reserves n+67 (key+colon+32 over-store+64 scalar), escaped key grows inside cold_compact_escape then ensures 65; Alignment: unaligned.
compact_emit_object_key :: #force_inline proc( dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, src: [^]u8, src_len: u64, doc: ^Document, node: Node) -> Marshal_Error #no_bounds_check {
	tag := node.tag
	n := node.tag >> 32
	off := node.payload
	data := pdata^
	pos := ppos^
	cap_n := pcap^
	if tag & 0xff00 == 0 {
		if off > src_len || n > src_len - off { return .Unsupported_Type }
		need := int(n) + 67
		if cap_n - pos < need {
			c := cold_compact_grow(dst, pos, cap_n, need)
			if !c.ok { return .Out_Of_Memory }
			data = c.data
			cap_n = c.cap
		}
		data[pos] = '"'
		copy_wide(data, pos + 1, src, int(off), int(n), int(src_len - off))
		pos += int(n) + 1
		intrinsics.unaligned_store((^u16le)(&data[pos]), u16le(0x3a22))
		pos += 2
		pdata^ = data
		ppos^ = pos
		pcap^ = cap_n
		return .None
	}
	une := raw_data(doc.unescaped)
	une_len := u64(len(doc.unescaped))
	if off > une_len || n > une_len - off { return .Unsupported_Type }
	c := cold_compact_escape(dst, data, pos, cap_n, une[int(off):][:int(n)], 65)
	if !c.ok { return .Out_Of_Memory }
	data = c.data
	pos = c.pos
	cap_n = c.cap
	data[pos] = ':'
	pos += 1
	pdata^ = data
	ppos^ = pos
	pcap^ = cap_n
	return .None
}

@(private)
// Bounds: 64 free bytes cover 8-byte null/bool stores and the 40-byte float window; Alignment: unaligned; Lifetime: output live.
compact_emit_scalar :: #force_inline proc( dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, src: [^]u8, src_len: u64, doc: ^Document, node: Node, kind: Kind) -> Marshal_Error #no_bounds_check {
	data := pdata^
	pos := ppos^
	switch kind {
	case .String:
		return compact_emit_string(dst, pdata, ppos, pcap, src, src_len, doc, node)
	case .Int:
		v := i64(node.payload)
		if v < 0 {
			data[pos] = '-'
			pos += 1
			mag := u64(-(v + 1)) + 1
			pos += write_u64_fwd(&data[pos], mag)
		} else {
			pos += write_u64_fwd(&data[pos], u64(v))
		}
		data[pos] = ','
		pos += 1
		ppos^ = pos
	case .Uint:
		pos += write_u64_fwd(&data[pos], node.payload)
		data[pos] = ','
		pos += 1
		ppos^ = pos
	case .Float:
		n, ok := format_f64_short(&data[pos], node.payload)
		if !ok {
			n, ok = format_f64_after_short(&data[pos], node.payload)
			if !ok { return .Invalid_Float }
		}
		pos += n
		data[pos] = ','
		pos += 1
		ppos^ = pos
	case .Null:
		intrinsics.unaligned_store((^u64le)(&data[pos]), u64le(0x2c6c6c756e))
		ppos^ = pos + 5
	case .Bool:
		if node.payload != 0 {
			intrinsics.unaligned_store((^u64le)(&data[pos]), u64le(0x2c65757274))
			ppos^ = pos + 5
		} else {
			intrinsics.unaligned_store((^u64le)(&data[pos]), u64le(0x2c65736c6166))
			ppos^ = pos + 6
		}
	case .Array, .Object:
		return .Unsupported_Type
	case:
		// Old compact_scalar emitted nothing for an invalid Kind; a lone comma keeps
		// the trailing-comma invariant and reproduces that output after stripping.
		data[pos] = ','
		ppos^ = pos + 1
	}
	return .None
}

@(private)
// Bounds: plain string validates src, escaped copies unescaped after bounds check; Alignment: unaligned; Lifetime: doc/output live.
compact_emit_string :: #force_inline proc( dst: ^[dynamic]u8, pdata: ^[^]u8, ppos: ^int, pcap: ^int, src: [^]u8, src_len: u64, doc: ^Document, node: Node) -> Marshal_Error #no_bounds_check {
	tag := node.tag
	n := tag >> 32
	off := node.payload
	if tag & 0xff00 == 0 {
		return compact_emit_value_string(dst, pdata, ppos, pcap, src, src_len, off, n)
	}
	une := raw_data(doc.unescaped)
	une_len := u64(len(doc.unescaped))
	if off > une_len || n > une_len - off { return .Unsupported_Type }
	c := cold_compact_escape(dst, pdata^, ppos^, pcap^, une[int(off):][:int(n)], 2)
	if !c.ok { return .Out_Of_Memory }
	data := c.data
	pos := c.pos
	data[pos] = ','
	pos += 1
	pdata^ = data
	ppos^ = pos
	pcap^ = c.cap
	return .None
}

@(private)
// Bounds: ids/ends checked against n_nodes, 64 bytes reserved per value, frames hold validated cursors; Alignment: unaligned; Lifetime: doc/output/heap live.
emit_compact :: proc(doc: ^Document, dst: ^[dynamic]u8) -> (Marshal_Error, bool) #no_bounds_check {
	nodes := raw_data(doc.nodes)
	n_nodes := u64(len(doc.nodes))
	root := u64(doc.root)
	if root == 0 || root >= n_nodes { return .Unsupported_Type, false }
	src := raw_data(doc.src)
	src_len := u64(len(doc.src))
	data := raw_data(dst^)
	pos := len(dst^)
	cap_n := cap(dst^)
	OBJ :: u64(1) << 32
	END :: u64(0xFFFF_FFFF)
	frames: [16]u64 = ---
	fdata: [^]u64 = &frames[0]
	fcap := 16
	heap: [dynamic]u64
	heap.allocator = dst.allocator if dst.allocator.procedure != nil else context.allocator
	defer delete(heap)
	depth := 0
	cur := END
	id := root
	for {
		if id >= n_nodes { return .Unsupported_Type, false }
		node := nodes[id]
		if cur & OBJ != 0 {
			if node.tag & 0xff != u64(Kind.String) { return .Unsupported_Type, false }
			if e := compact_emit_object_key(dst, &data, &pos, &cap_n, src, src_len, doc, node); e != .None { return e, false }
			id += 1
			if id >= n_nodes { return .Unsupported_Type, false }
			node = nodes[id]
		} else if cap_n - pos < 64 {
			c := cold_compact_grow(dst, pos, cap_n, 64)
			if !c.ok { return .Out_Of_Memory, false }
			data = c.data
			cap_n = c.cap
		}
		id += 1
		kind := Kind(node.tag & 0xff)
		if kind == .Array || kind == .Object {
			is_obj := kind == .Object
			o := u64(1) if is_obj else u64(0)
			data[pos] = u8('{') if is_obj else u8('[')
			pos += 1
			if node.tag >> 32 == 0 {
				data[pos] = u8('}') if is_obj else u8(']')
				data[pos + 1] = ','
				pos += 2
			} else {
				end := node.payload
				if end <= id || end > n_nodes {
					if end != id { return .Unsupported_Type, false }
					// Malformed count>0 with end on the next id matched the old loop's
					// immediate close; an empty pair plus comma keeps the same bytes.
					data[pos] = u8('}') if is_obj else u8(']')
					data[pos + 1] = ','
					pos += 2
				} else {
					if depth == fcap {
						nd, ok := compact_spill_frames(&frames, &heap, depth)
						if !ok { return .Out_Of_Memory, false }
						fdata = nd
						fcap *= 2
					}
					fdata[depth] = cur
					depth += 1
					cur = end | (o << 32)
					continue
				}
			}
		} else if e := compact_emit_scalar(dst, &data, &pos, &cap_n, src, src_len, doc, node, kind); e != .None {
			return e, false
		}
		for depth > 0 && (cur & END) == id {
			if cap_n - pos < 1 {
				c := cold_compact_grow(dst, pos, cap_n, 1)
				if !c.ok { return .Out_Of_Memory, false }
				data = c.data
				cap_n = c.cap
			}
			data[pos - 1] = u8('}') if (cur & OBJ) != 0 else u8(']')
			data[pos] = ','
			pos += 1
			depth -= 1
			cur = fdata[depth]
		}
		if depth == 0 { break }
	}
	pos -= 1
	if err := non_zero_resize(dst, pos); err != .None { return .Out_Of_Memory, false }
	return .None, false
}
