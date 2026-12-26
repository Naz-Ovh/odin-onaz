package zstd

import "base:intrinsics"

@(require_results)
load_u32_buf :: #force_inline proc(buf: []u8, idx: int) -> u32 #no_bounds_check {
	// Callers guarantee 0 <= idx and idx + 4 <= len(buf); the unaligned load
	// reads exactly those four in-bounds bytes.
	when ODIN_ENDIAN == .Little {
		return intrinsics.unaligned_load((^u32)(raw_data(buf[idx:])))
	}
	return u32(buf[idx]) | u32(buf[idx + 1]) << 8 | u32(buf[idx + 2]) << 16 | u32(buf[idx + 3]) << 24
}

@(require_results)
load_u64_buf :: #force_inline proc(buf: []u8, idx: int) -> u64 #no_bounds_check {
	// Callers guarantee 0 <= idx and idx + 8 <= len(buf); the unaligned load
	// reads exactly those eight in-bounds bytes.
	when ODIN_ENDIAN == .Little {
		return intrinsics.unaligned_load((^u64)(raw_data(buf[idx:])))
	}
	return u64(load_u32_buf(buf, idx)) | u64(load_u32_buf(buf, idx + 4)) << 32
}

@(require_results)
hash4_at :: #force_inline proc(buf: []u8, idx: int) -> int {
	v := load_u32_buf(buf, idx)
	return int((v * 2654435761) >> uint(32 - ENCODER_HASH4_LOG))
}

@(require_results)
hash8_at :: #force_inline proc(buf: []u8, idx: int) -> int {
	v := load_u64_buf(buf, idx)
	mixed := v * 11400714819323198485
	return int(mixed >> uint(64 - ENCODER_HASH8_LOG))
}

// extend_match counts equal bytes from two positions up to limit.
@(require_results)
extend_match :: #force_inline proc(buf: []u8, a, b, limit: int) -> int {
	pos := 0
	when ODIN_ENDIAN == .Little {
		for a + pos + 8 <= limit {
			va := load_u64_buf(buf, a + pos)
			vb := load_u64_buf(buf, b + pos)
			diff := va ~ vb
			if diff != 0 {
				return pos + int(intrinsics.count_trailing_zeros(diff) >> 3)
			}
			pos += 8
		}
	}
	for a + pos < limit && buf[a + pos] == buf[b + pos] {
		pos += 1
	}
	return pos
}

@(require_results)
encode_offset_value :: proc(rep: ^[3]u32, offset: u32, lit_len: u32) -> u32 {
	r0, r1, r2 := rep[0], rep[1], rep[2]
	if lit_len > 0 {
		if offset == r0 {
			return 1
		}
		if offset == r1 {
			rep[0] = r1
			rep[1] = r0
			rep[2] = r2
			return 2
		}
		if offset == r2 {
			rep[0] = r2
			rep[1] = r0
			rep[2] = r1
			return 3
		}
		rep[0] = offset
		rep[1] = r0
		rep[2] = r1
		return offset + 3
	}
	if offset == r1 {
		rep[0] = r1
		rep[1] = r0
		rep[2] = r2
		return 1
	}
	if offset == r2 {
		rep[0] = r2
		rep[1] = r0
		rep[2] = r1
		return 2
	}
	if r0 > 1 && offset == r0 - 1 {
		rep[0] = offset
		rep[1] = r0
		rep[2] = r1
		return 3
	}
	rep[0] = offset
	rep[1] = r0
	rep[2] = r1
	return offset + 3
}

@(require_results)
match_level_shift :: proc(level: int) -> uint {
	switch level {
	case 1:
		return 6
	case 2:
		return 7
	case 3:
		return 6
	case 4:
		return 6
	}
	return 8
}

try_hash_match :: #force_inline proc(
	buf: []u8,
	buf_base: u64,
	abs_ip: u64,
	ip, end_idx: int,
	ip_u32: u32,
	cand_abs: u64,
	window_u: u64,
	best_len: int,
	best_off: u32,
) -> (int, u32) {
	if cand_abs < buf_base || cand_abs >= abs_ip {
		return best_len, best_off
	}
	off64 := abs_ip - cand_abs
	if off64 > window_u {
		return best_len, best_off
	}
	cand_idx := int(cand_abs - buf_base)
	if load_u32_buf(buf, cand_idx) != ip_u32 {
		return best_len, best_off
	}
	mlen := 4 + extend_match(buf, ip + 4, cand_idx + 4, end_idx)
	if mlen > best_len {
		return mlen, u32(off64)
	}
	return best_len, best_off
}

@(require_results)
find_best_match :: #force_inline proc(
	e: ^Encoder,
	buf: []u8,
	buf_base: u64,
	ip: int,
	abs_ip: u64,
	end_idx: int,
	cand4_abs: u64,
	cand8_abs: u64,
) -> (int, u32) {
	window_u := u64(e.window_size)
	best_len := 0
	best_off := u32(0)
	ip_u32 := load_u32_buf(buf, ip)
	for r in 0..<3 {
		off := e.rep[r]
		if off == 0 || u64(off) > window_u || u64(off) > abs_ip {
			continue
		}
		cand_abs := abs_ip - u64(off)
		if cand_abs < buf_base {
			continue
		}
		cand_idx := int(cand_abs - buf_base)
		if load_u32_buf(buf, cand_idx) != ip_u32 {
			continue
		}
		mlen := 4 + extend_match(buf, ip + 4, cand_idx + 4, end_idx)
		if mlen > best_len {
			best_len = mlen
			best_off = off
		}
	}
	best_len, best_off = try_hash_match(
		buf, buf_base, abs_ip, ip, end_idx, ip_u32, cand8_abs, window_u, best_len, best_off,
	)
	if cand4_abs != cand8_abs {
		best_len, best_off = try_hash_match(
			buf, buf_base, abs_ip, ip, end_idx, ip_u32, cand4_abs, window_u, best_len, best_off,
		)
	}
	return best_len, best_off
}

match_block :: #force_inline proc(
	e: ^Encoder,
	buf: []u8,
	buf_base: u64,
	block_start: u64,
	block_end: u64,
) {
	if e.hash4_drop == 0 && e.hash8_drop == 0 {
		match_block_tables(e, buf, buf_base, block_start, block_end, false)
	} else {
		match_block_sized(e, buf, buf_base, block_start, block_end)
	}
}

// match_block_sized stays out of line so the full-table loop is compiled as before.
@(private)
match_block_sized :: #force_no_inline proc(
	e: ^Encoder,
	buf: []u8,
	buf_base: u64,
	block_start: u64,
	block_end: u64,
) {
	match_block_tables(e, buf, buf_base, block_start, block_end, true)
}

// match_block_tables is built twice so full-size tables keep constant shifts in the loop.
@(private)
match_block_tables :: #force_inline proc(
	e: ^Encoder,
	buf: []u8,
	buf_base: u64,
	block_start: u64,
	block_end: u64,
	$SIZED: bool,
) {
	start_idx := int(block_start - buf_base)
	end_idx := int(block_end - buf_base)
	ip := start_idx
	anchor := start_idx
	lit_total := 0
	seq_n := 0
	shift := match_level_shift(e.level)
	literals := e.literals
	seqs := e.seqs

	for ip + 4 <= end_idx {
		abs_ip := buf_base + u64(ip)
		h4 := hash4_at(buf, ip)
		when SIZED {
			h4 >>= e.hash4_drop
		}
		cand4_abs := u64(0)
		if e.hash4[h4] != 0 {
			cand4_abs = e.hash4[h4] - 1
		}
		e.hash4[h4] = abs_ip + 1

		cand8_abs := u64(0)
		if e.dfast && ip + 8 <= end_idx {
			h8 := hash8_at(buf, ip)
			when SIZED {
				h8 >>= e.hash8_drop
			}
			if e.hash8[h8] != 0 {
				cand8_abs = e.hash8[h8] - 1
			}
			e.hash8[h8] = abs_ip + 1
		}

		best_len, best_off := find_best_match(
			e, buf, buf_base, ip, abs_ip, end_idx, cand4_abs, cand8_abs,
		)
		if e.level >= 4 && best_len >= 4 && best_len <= 8 && ip + 5 <= end_idx {
			nh4 := hash4_at(buf, ip + 1)
			when SIZED {
				nh4 >>= e.hash4_drop
			}
			next_c4 := u64(0)
			if e.hash4[nh4] != 0 {
				next_c4 = e.hash4[nh4] - 1
			}
			next_c8 := u64(0)
			if e.dfast && ip + 9 <= end_idx {
				nh8 := hash8_at(buf, ip + 1)
				when SIZED {
					nh8 >>= e.hash8_drop
				}
				if e.hash8[nh8] != 0 {
					next_c8 = e.hash8[nh8] - 1
				}
			}
			nlen, _ := find_best_match(
				e, buf, buf_base, ip + 1, abs_ip + 1, end_idx, next_c4, next_c8,
			)
			if nlen > best_len + 1 {
				ip += 1
				continue
			}
		}
		if best_len >= 4 {
			lit_len := ip - anchor
			if lit_len > 0 {
				copy(literals[lit_total:lit_total + lit_len], buf[anchor:ip])
				lit_total += lit_len
			}
			offset_value := encode_offset_value(&e.rep, best_off, u32(lit_len))
			if seq_n < len(seqs) {
				seqs[seq_n] = Sequence{
					lit_len      = u32(lit_len),
					match_len    = u32(best_len),
					offset_value = offset_value,
				}
				seq_n += 1
			}
			ip += best_len
			anchor = ip
		} else {
			step := 1 + ((ip - anchor) >> shift)
			if step < 1 {
				step = 1
			}
			ip += step
		}
	}
	if anchor < end_idx {
		tail := end_idx - anchor
		copy(literals[lit_total:lit_total + tail], buf[anchor:end_idx])
		lit_total += tail
	}
	e.literals_len = lit_total
	e.seqs_len = seq_n
}

@(require_results)
emit_raw_block :: proc(out_buf: []u8, raw: []u8, is_last: bool) -> int {
	bh := u32(len(raw)) << 3 | (1 if is_last else 0)
	out_buf[0] = u8(bh)
	out_buf[1] = u8(bh >> 8)
	out_buf[2] = u8(bh >> 16)
	copy(out_buf[3:3 + len(raw)], raw)
	return 3 + len(raw)
}

@(require_results)
encode_block :: proc(
	e: ^Encoder,
	buf: []u8,
	buf_base: u64,
	block_start: u64,
	block_end: u64,
	is_last: bool,
) -> (int, Error) {
	n := int(block_end - block_start)
	raw := buf[int(block_start - buf_base):int(block_end - buf_base)]
	if n == 0 {
		bh := u32(0)<<3 | (1 if is_last else 0)
		e.out_buf[0] = u8(bh)
		e.out_buf[1] = u8(bh >> 8)
		e.out_buf[2] = u8(bh >> 16)
		return 3, .None
	}
	same := true
	first := raw[0]
	for i in 1..<n {
		if raw[i] != first {
			same = false
			break
		}
	}
	if same {
		bh := u32(n) << 3 | (1 << 1) | (1 if is_last else 0)
		e.out_buf[0] = u8(bh)
		e.out_buf[1] = u8(bh >> 8)
		e.out_buf[2] = u8(bh >> 16)
		e.out_buf[3] = first
		return 4, .None
	}

	e.literals_len = 0
	e.seqs_len = 0
	saved_rep := e.rep
	saved_huf := e.huf_prev
	match_block(e, buf, buf_base, block_start, block_end)

	lit_written, lit_ok := encode_literals(e, e.out_buf[3:])
	if !lit_ok || lit_written >= n {
		e.rep = saved_rep
		e.huf_prev = saved_huf
		return emit_raw_block(e.out_buf, raw, is_last), .None
	}
	seq_written, seq_ok := encode_sequences(
		e,
		e.seqs[:e.seqs_len],
		e.out_buf[3 + lit_written:],
		n - lit_written,
	)
	if !seq_ok || lit_written + seq_written >= n {
		e.rep = saved_rep
		e.huf_prev = saved_huf
		return emit_raw_block(e.out_buf, raw, is_last), .None
	}
	body := lit_written + seq_written
	bh := u32(body) << 3 | (2 << 1) | (1 if is_last else 0)
	e.out_buf[0] = u8(bh)
	e.out_buf[1] = u8(bh >> 8)
	e.out_buf[2] = u8(bh >> 16)
	return 3 + body, .None
}
