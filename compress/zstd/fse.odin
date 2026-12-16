package zstd

import "base:intrinsics"

FSE_MAX_TABLE_SIZE :: 512
FSE_MAX_SYMBOLS    :: 256

FSE_Kind :: enum {
	Literals_Length,
	Offset,
	Match_Length,
}

FSE_Entry :: struct {
	symbol:   u8,
	nb_bits:  u8,
	baseline: u16,
}

FSE_Table :: struct {
	accuracy_log: u8,
	entries:      [FSE_MAX_TABLE_SIZE]FSE_Entry,
}

LL_DEFAULT_DIST :: [36]i16{
	4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
	2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
	-1, -1, -1, -1,
}

OF_DEFAULT_DIST :: [29]i16{
	1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1,
}

ML_DEFAULT_DIST :: [53]i16{
	1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
	-1, -1, -1, -1, -1,
}

@(require_results)
high_bit_u32 :: #force_inline proc(x: u32) -> int {
	if x == 0 {
		return -1
	}
	return 31 - int(intrinsics.count_leading_zeros(x))
}

@(require_results)
fse_kind_max_symbol :: proc(kind: FSE_Kind) -> int {
	switch kind {
	case .Literals_Length:
		return 35
	case .Offset:
		return 31
	case .Match_Length:
		return 52
	}
	return 0
}

@(require_results)
fse_kind_max_accuracy :: proc(kind: FSE_Kind) -> int {
	switch kind {
	case .Literals_Length:
		return 9
	case .Offset:
		return 8
	case .Match_Length:
		return 9
	}
	return 0
}

@(require_results)
fse_build_predefined :: proc(out: ^FSE_Table, kind: FSE_Kind) -> Error {
	switch kind {
	case .Literals_Length:
		norm := LL_DEFAULT_DIST
		return fse_build_table(out, norm[:], 6)
	case .Offset:
		norm := OF_DEFAULT_DIST
		return fse_build_table(out, norm[:], 5)
	case .Match_Length:
		norm := ML_DEFAULT_DIST
		return fse_build_table(out, norm[:], 6)
	}
	return .Corrupt_FSE
}

fse_build_rle :: proc(out: ^FSE_Table, symbol: u8) {
	out.accuracy_log = 0
	out.entries[0] = FSE_Entry{symbol = symbol, nb_bits = 0, baseline = 0}
}

// fse_build_table converts normalized frequencies into a decoding table.
@(require_results)
fse_build_table :: proc(out: ^FSE_Table, norm: []i16, accuracy_log: int) -> Error {
	if accuracy_log < 0 || accuracy_log > 9 || len(norm) == 0 || len(norm) > FSE_MAX_SYMBOLS {
		return .Corrupt_FSE
	}
	size := 1 << uint(accuracy_log)
	sum := 0
	for n in norm {
		if n < -1 {
			return .Corrupt_FSE
		}
		if n < 0 {
			sum += -int(n)
		} else {
			sum += int(n)
		}
	}
	if sum != size {
		return .Corrupt_FSE
	}
	if size > FSE_MAX_TABLE_SIZE {
		return .Corrupt_FSE
	}

	out.accuracy_log = u8(accuracy_log)
	symbols: [FSE_MAX_TABLE_SIZE]u8
	state_desc: [FSE_MAX_SYMBOLS]u16

	high := size
	for s in 0..<len(norm) {
		if norm[s] == -1 {
			high -= 1
			symbols[high] = u8(s)
			state_desc[s] = 1
		}
	}

	step := (size >> 1) + (size >> 3) + 3
	mask := size - 1
	pos := 0
	for s in 0..<len(norm) {
		n := int(norm[s])
		if n <= 0 {
			continue
		}
		state_desc[s] = u16(n)
		for _ in 0..<n {
			symbols[pos] = u8(s)
			for {
				pos = (pos + step) & mask
				if pos < high {
					break
				}
			}
		}
	}
	if pos != 0 {
		return .Corrupt_FSE
	}

	for i in 0..<size {
		sym := symbols[i]
		next_state := state_desc[sym]
		state_desc[sym] = next_state + 1
		nb := accuracy_log - high_bit_u32(u32(next_state))
		if nb < 0 || nb > 255 {
			return .Corrupt_FSE
		}
		base := (int(next_state) << uint(nb)) - size
		if base < 0 || base > int(max(u16)) {
			return .Corrupt_FSE
		}
		out.entries[i] = FSE_Entry{
			symbol   = sym,
			nb_bits  = u8(nb),
			baseline = u16(base),
		}
	}
	return .None
}

// fse_read_table_description parses a normalized distribution header.
@(require_results)
fse_read_table_description :: proc(
	out: ^FSE_Table,
	src: []u8,
	max_symbol: int,
	max_accuracy_log: int,
) -> (consumed: int, err: Error) {
	if max_symbol < 0 || max_symbol > 255 || max_accuracy_log > 9 {
		return 0, .Corrupt_FSE
	}
	fb := fbits_init(src)
	acc_log := int(fbits_read(&fb, 4)) + 5
	if fb.err || acc_log > max_accuracy_log {
		return 0, .Corrupt_FSE
	}

	remaining := 1 << uint(acc_log)
	freqs: [FSE_MAX_SYMBOLS]i16
	symb := 0
	for remaining > 0 {
		if symb > max_symbol {
			return 0, .Corrupt_FSE
		}
		bits := high_bit_u32(u32(remaining + 1)) + 1
		raw := fbits_read(&fb, bits)
		if fb.err {
			return 0, .Corrupt_FSE
		}
		lower_mask := (u16(1) << uint(bits - 1)) - 1
		threshold := (u16(1) << uint(bits)) - 1 - u16(remaining + 1)
		v := u16(raw & 0xffff)
		if (v & lower_mask) < threshold {
			fbits_rewind(&fb, 1)
			v &= lower_mask
		} else if v > lower_mask {
			v -= threshold
		}
		if fb.err {
			return 0, .Corrupt_FSE
		}

		proba := int(v) - 1
		if proba < -1 {
			return 0, .Corrupt_FSE
		}
		freqs[symb] = i16(proba)
		symb += 1
		if proba < 0 {
			remaining -= 1
		} else {
			remaining -= proba
		}
		if remaining < 0 {
			return 0, .Corrupt_FSE
		}

		if proba == 0 {
			for {
				repeat := int(fbits_read(&fb, 2))
				if fb.err {
					return 0, .Corrupt_FSE
				}
				for _ in 0..<repeat {
					if symb > max_symbol {
						return 0, .Corrupt_FSE
					}
					freqs[symb] = 0
					symb += 1
				}
				if repeat == 3 {
					continue
				}
				break
			}
		}
	}
	fbits_align(&fb)
	if fb.err {
		return 0, .Corrupt_FSE
	}
	consumed = fbits_bytes(&fb)
	if consumed > len(src) || symb == 0 || symb > max_symbol + 1 {
		return 0, .Corrupt_FSE
	}
	build_err := fse_build_table(out, freqs[:symb], acc_log)
	if build_err != .None {
		return 0, build_err
	}
	return consumed, .None
}

@(require_results)
fse_init_state :: proc(table: ^FSE_Table, br: ^Backward_Bits) -> u16 {
	return u16(bbr_read_bits(br, int(table.accuracy_log)))
}

@(require_results)
fse_peek_symbol :: #force_inline proc(table: ^FSE_Table, state: u16) -> u8 {
	return table.entries[state].symbol
}

fse_update_state :: #force_inline proc(table: ^FSE_Table, br: ^Backward_Bits, state: ^u16) {
	entry := table.entries[state^]
	rest := bbr_read_bits(br, int(entry.nb_bits))
	state^ = entry.baseline + u16(rest)
}

// fse_decode_symbol returns the current symbol and advances the state.
@(require_results)
fse_decode_symbol :: proc(table: ^FSE_Table, br: ^Backward_Bits, state: ^u16) -> u8 {
	entry := table.entries[state^]
	rest := bbr_read_bits(br, int(entry.nb_bits))
	state^ = entry.baseline + u16(rest)
	return entry.symbol
}

// fse_decode_interleaved2 decodes the two-state FSE stream used for Huffman weights.
@(require_results)
fse_decode_interleaved2 :: proc(table: ^FSE_Table, src: []u8, out: []u8) -> (count: int, err: Error) {
	br, ok := bbr_init(src)
	if !ok {
		return 0, .Corrupt_FSE
	}
	state1 := fse_init_state(table, &br)
	state2 := fse_init_state(table, &br)
	limit := len(out)
	for {
		if count >= limit {
			return count, .Corrupt_FSE
		}
		entry1 := table.entries[state1]
		out[count] = entry1.symbol
		count += 1
		state1 = entry1.baseline + u16(bbr_read_bits(&br, int(entry1.nb_bits)))
		if br.bit_pos < 0 {
			if count >= limit {
				return count, .Corrupt_FSE
			}
			out[count] = table.entries[state2].symbol
			count += 1
			break
		}

		if count >= limit {
			return count, .Corrupt_FSE
		}
		entry2 := table.entries[state2]
		out[count] = entry2.symbol
		count += 1
		state2 = entry2.baseline + u16(bbr_read_bits(&br, int(entry2.nb_bits)))
		if br.bit_pos < 0 {
			if count >= limit {
				return count, .Corrupt_FSE
			}
			out[count] = table.entries[state1].symbol
			count += 1
			break
		}
	}
	return count, .None
}
