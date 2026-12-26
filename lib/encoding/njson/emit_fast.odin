// Fast compact JSON DOM writer: one register-resident pass over Document.nodes.
package njson

import "base:intrinsics"
import "core:math/bits"
import "core:simd"

@(private)
Compact_Cold :: struct { data: [^]u8, pos, cap: int, ok: bool }

@(private)
// Bounds: callers prove avail >= n and dst has max(n,32) writable bytes at doff;
// long copies stay inside n bytes; Alignment: unaligned; Lifetime: live, non-overlapping.
copy_wide :: #force_inline proc "contextless" (dst: [^]u8, doff: int, src: [^]u8, soff: int, n, avail: int) #no_bounds_check {
	when simd.HAS_HARDWARE_SIMD {
		if n <= 32 {
			if avail >= 32 {
				intrinsics.unaligned_store((^simd.u8x32)(&dst[doff]), intrinsics.unaligned_load((^simd.u8x32)(&src[soff])))
				return
			}
			copy_small(dst, doff, src, soff, n)
			return
		}
		i := 0
		for i + 32 <= n {
			intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + i]), intrinsics.unaligned_load((^simd.u8x32)(&src[soff + i])))
			i += 32
		}
		intrinsics.unaligned_store((^simd.u8x32)(&dst[doff + n - 32]), intrinsics.unaligned_load((^simd.u8x32)(&src[soff + n - 32])))
		return
	} else {
		if n <= 8 && avail >= 8 {
			intrinsics.unaligned_store((^u64le)(&dst[doff]), intrinsics.unaligned_load((^u64le)(&src[soff])))
			return
		}
	}
	if n <= 32 {
		copy_small(dst, doff, src, soff, n)
		return
	}
	copy_exact_bytes(dst, doff, src, soff, n)
}

@(private, require_results)
// Bounds: 6 free bytes per store, escape_table[c] exists for c<0x20, '"' and '\\'; Alignment: unaligned; Lifetime: data live, table rodata.
escape_store :: #force_inline proc "contextless" (data: [^]u8, pos: int, c: u8) -> int #no_bounds_check {
	entry := escape_table[c]
	intrinsics.unaligned_store((^u32le)(&data[pos]), intrinsics.unaligned_load((^u32le)(&entry.seq[0])))
	intrinsics.unaligned_store((^u16le)(&data[pos + 4]), intrinsics.unaligned_load((^u16le)(&entry.seq[4])))
	return pos + int(entry.len)
}

@(private)
// Bounds: dst[doff..doff+n) and src[soff..soff+n) with 0<=n<=31, branches touch exactly n; Alignment: unaligned; Lifetime: non-overlapping.
copy_small :: #force_inline proc "contextless" (dst: [^]u8, doff: int, src: [^]u8, soff: int, n: int) #no_bounds_check {
	if n >= 16 {
		a := intrinsics.unaligned_load((^u128)(&src[soff]))
		b := intrinsics.unaligned_load((^u128)(&src[soff + n - 16]))
		intrinsics.unaligned_store((^u128)(&dst[doff]), a)
		intrinsics.unaligned_store((^u128)(&dst[doff + n - 16]), b)
	} else if n >= 8 {
		a := intrinsics.unaligned_load((^u64le)(&src[soff]))
		b := intrinsics.unaligned_load((^u64le)(&src[soff + n - 8]))
		intrinsics.unaligned_store((^u64le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u64le)(&dst[doff + n - 8]), b)
	} else if n >= 4 {
		a := intrinsics.unaligned_load((^u32le)(&src[soff]))
		b := intrinsics.unaligned_load((^u32le)(&src[soff + n - 4]))
		intrinsics.unaligned_store((^u32le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u32le)(&dst[doff + n - 4]), b)
	} else if n >= 2 {
		a := intrinsics.unaligned_load((^u16le)(&src[soff]))
		b := intrinsics.unaligned_load((^u16le)(&src[soff + n - 2]))
		intrinsics.unaligned_store((^u16le)(&dst[doff]), a)
		intrinsics.unaligned_store((^u16le)(&dst[doff + n - 2]), b)
	} else if n == 1 {
		dst[doff] = src[soff]
	}
}
@(private, require_results)
// Bounds: every store checks cap-pos, SIMD loads guard i+32<=n, grow returns fresh data/cap; Alignment: unaligned; Lifetime: s immutable, dst owns data.
cold_compact_escape :: #force_no_inline proc(dst: ^[dynamic]u8, in_data: [^]u8, in_pos, in_cap: int, s: []u8, extra: int) -> Compact_Cold #no_bounds_check {
	data := in_data
	pos := in_pos
	cap_n := in_cap
	n := len(s)
	sp := raw_data(s)
	i := 0
	if cap_n - pos < 1 {
		c := cold_compact_grow(dst, pos, cap_n, 64)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	data[pos] = '"'
	pos += 1
	when simd.HAS_HARDWARE_SIMD {
		for i + 32 <= n {
			v := intrinsics.unaligned_load((^simd.u8x32)(&sp[i]))
			bits := transmute(u32)intrinsics.simd_extract_msbs(json_escape32_mask(v, false))
			if bits == 0 {
				if cap_n - pos < 32 {
					c := cold_compact_grow(dst, pos, cap_n, 64)
					if !c.ok { return {} }
					data = c.data
					cap_n = c.cap
				}
				intrinsics.unaligned_store((^simd.u8x32)(&data[pos]), v)
				pos += 32
				i += 32
				continue
			}
			idx := int(intrinsics.count_trailing_zeros(bits))
			if idx > 0 {
				if cap_n - pos < idx + 6 {
					c := cold_compact_grow(dst, pos, cap_n, idx + 6)
					if !c.ok { return {} }
					data = c.data
					cap_n = c.cap
				}
				copy_small(data, pos, sp, i, idx)
				pos += idx
			}
			if cap_n - pos < 6 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			pos = escape_store(data, pos, sp[i + idx])
			i += idx + 1
		}
	}
	return cold_compact_escape_tail(dst, data, pos, cap_n, sp, i, n, extra)
}

@(private, require_results)
// Bounds: every store checks cap-pos, SIMD loads guard i+16<=n, scalar i<n, grow validates; Alignment: unaligned; Lifetime: sp owns n bytes.
cold_compact_escape_tail :: #force_no_inline proc(dst: ^[dynamic]u8, in_data: [^]u8, in_pos, in_cap: int, sp: [^]u8, i_in, n: int, extra: int) -> Compact_Cold #no_bounds_check {
	data := in_data
	pos := in_pos
	cap_n := in_cap
	i := i_in
	for i + 16 <= n {
		v := intrinsics.unaligned_load((^simd.u8x16)(&sp[i]))
		bits := transmute(u16)intrinsics.simd_extract_msbs(json_escape16_mask(v, false))
		if bits == 0 {
			if cap_n - pos < 16 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			intrinsics.unaligned_store((^simd.u8x16)(&data[pos]), v)
			pos += 16
			i += 16
			continue
		}
		idx := int(intrinsics.count_trailing_zeros(bits))
		if idx > 0 {
			if cap_n - pos < idx + 6 {
				c := cold_compact_grow(dst, pos, cap_n, idx + 6)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			copy_small(data, pos, sp, i, idx)
			pos += idx
		}
		if cap_n - pos < 6 {
			c := cold_compact_grow(dst, pos, cap_n, 64)
			if !c.ok { return {} }
			data = c.data
			cap_n = c.cap
		}
		pos = escape_store(data, pos, sp[i + idx])
		i += idx + 1
	}
	for i < n {
		ch := sp[i]
		if ch < 0x20 || ch == '"' || ch == '\\' {
			if cap_n - pos < 6 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			pos = escape_store(data, pos, ch)
		} else {
			if cap_n - pos < 1 {
				c := cold_compact_grow(dst, pos, cap_n, 64)
				if !c.ok { return {} }
				data = c.data
				cap_n = c.cap
			}
			data[pos] = ch
			pos += 1
		}
		i += 1
	}
	if cap_n - pos < 1 {
		c := cold_compact_grow(dst, pos, cap_n, 64)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	data[pos] = '"'
	pos += 1
	if extra > 0 && cap_n - pos < extra {
		c := cold_compact_grow(dst, pos, cap_n, extra)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	return {data, pos, cap_n, true}
}

@(private, require_results)
// Bounds: compact_grow checks pos/cap/need overflow; Alignment: byte; Lifetime: dst owns block until growth.
cold_compact_grow :: #force_no_inline proc(dst: ^[dynamic]u8, pos, cap_n, need: int) -> Compact_Cold {
	nd, nc, ok := compact_grow(dst, pos, cap_n, need)
	return {nd, pos, nc, ok}
}

@(private, require_results)
// Bounds: pos/cap/need>=0 and need<=max(int)-pos; reserves max(64, pos+need, cap*2); Alignment: byte; Lifetime: dst keeps block.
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
// Bounds: copies depth<=16 initialized local slots on first spill, heap sized >=2*depth; Alignment: u64; Lifetime: returned heap raw_data.
compact_spill_frames :: proc(local: ^[16]u64, heap: ^[dynamic]u64, depth: int) -> ([^]u64, bool) {
	was_empty := len(heap^) == 0
	new_cap := len(heap^) * 2
	if new_cap < depth * 2 { new_cap = depth * 2 }
	if err := non_zero_resize(heap, new_cap); err != .None { return nil, false }
	if was_empty {
		for k in 0 ..< depth { heap[k] = local[k] }
	}
	return raw_data(heap^), true
}

@(private, require_results)
// Bounds: caller checked off/n<=src_len; grows to pos+n+3 or copies exact n, leaving quote+comma; Alignment: unaligned; Lifetime: dst/output live.
cold_plain_string :: #force_no_inline proc(dst: ^[dynamic]u8, in_data: [^]u8, in_pos, in_cap: int, src: [^]u8, off, n: u64) -> Compact_Cold #no_bounds_check {
	data := in_data
	pos := in_pos
	cap_n := in_cap
	need := int(n) + 3
	if cap_n - pos < need {
		c := cold_compact_grow(dst, pos, cap_n, need)
		if !c.ok { return {} }
		data = c.data
		cap_n = c.cap
	}
	data[pos] = '"'
	copy_exact_bytes(data, pos + 1, src, int(off), int(n))
	return {data, pos + int(n) + 1, cap_n, true}
}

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
