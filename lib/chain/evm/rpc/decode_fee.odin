package evm_rpc

import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

@(private)
Fee_Span :: struct {
	start: int,
	end:   int,
}

@(private)
Fee_History_Scan :: struct {
	oldest_block:    u64,
	base_span:       Fee_Span,
	ratio_span:      Fee_Span,
	reward_span:     Fee_Span,
	base_len:        int,
	ratio_len:       int,
	reward_outer_len: int,
	reward_row_err:  Decode_Error,
	has_reward:      bool,
	has_reward_out:  bool,
}

// fee_scan_array records the span and element count of an array value.
@(private, require_results)
fee_scan_array :: proc(p: ^Decode_Parser) -> (Fee_Span, int, Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return {}, 0, kerr
	}
	if kind != .Array {
		return {}, 0, Decode_Error.Wrong_Type
	}
	start := p.cursor.pos
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return {}, 0, decode_syntax_error(err)
	}
	first := true
	count := 0
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			return {}, 0, decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		if serr := njson.cursor_skip(&p.cursor); serr.code != .None {
			return {}, 0, decode_syntax_error(serr)
		}
		count += 1
	}
	return Fee_Span{start = start, end = p.cursor.pos}, count, nil
}

// fee_scan_reward scans the optional reward matrix in order and defers row
// shape errors until the outer length check has run like the DOM decoder.
@(private, require_results)
fee_scan_reward :: proc(p: ^Decode_Parser, width: int) -> (Fee_Span, int, Decode_Error, bool) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return {}, 0, kerr, false
	}
	if kind == .Null {
		return {}, 0, decode_take_null(p), false
	}
	if kind != .Array {
		return {}, 0, Decode_Error.Wrong_Type, false
	}
	start := p.cursor.pos
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return {}, 0, decode_syntax_error(err), false
	}
	first := true
	count := 0
	row_err: Decode_Error
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			return {}, 0, decode_syntax_error(eerr), false
		}
		if !has_more {
			break
		}
		row_kind, rkerr := decode_peek(p)
		if rkerr != nil {
			return {}, 0, rkerr, false
		}
		if row_kind != .Array {
			if row_err == .None {
				row_err = Decode_Error.Wrong_Type
			}
		} else {
			cp := p.cursor
			if err := njson.cursor_enter_array(&cp); err.code != .None {
				return {}, 0, decode_syntax_error(err), false
			}
			rf := true
			row_len := 0
			for {
				rmore, rerr := njson.cursor_next_elem(&cp, &rf)
				if rerr.code != .None {
					return {}, 0, decode_syntax_error(rerr), false
				}
				if !rmore {
					break
				}
				if serr := njson.cursor_skip(&cp); serr.code != .None {
					return {}, 0, decode_syntax_error(serr), false
				}
				row_len += 1
			}
			if row_len != width && row_err == nil {
				row_err = Decode_Error.Invalid_Quantity
			}
		}
		if serr := njson.cursor_skip(&p.cursor); serr.code != .None {
			return {}, 0, decode_syntax_error(serr), false
		}
		count += 1
	}
	return Fee_Span{start = start, end = p.cursor.pos}, count, row_err, true
}

// fee_history_scan validates the shape in old field order and records value spans.
@(private, require_results)
fee_history_scan :: proc(
	p: ^Decode_Parser,
	expected_block_count: u64,
	expected_reward_width: int,
) -> (Fee_History_Scan, Decode_Error) {
	if expected_block_count == 0 || expected_reward_width < 0 {
		return {}, Decode_Error.Invalid_Quantity
	}
	if err := njson.cursor_enter_object(&p.cursor); err.code != .None {
		if err.code == .Syntax {
			return {}, Decode_Error.Wrong_Type
		}
		return {}, decode_syntax_error(err)
	}
	scan: Fee_History_Scan
	seen: u32
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&p.cursor, &first, &p.scratch)
		if ferr.code != .None {
			return {}, decode_syntax_error(ferr)
		}
		if !has_more {
			break
		}
		switch key {
		case "oldestBlock":
			if seen & 1 != 0 {
				return {}, Decode_Error.Invalid_Json
			}
			seen |= 1
			v, verr := decode_read_u64(p)
			if verr != .None {
				return {}, verr
			}
			scan.oldest_block = v
		case "baseFeePerGas":
			if seen & 2 != 0 {
				return {}, Decode_Error.Invalid_Json
			}
			seen |= 2
			span, n, serr := fee_scan_array(p)
			if serr != .None {
				return {}, serr
			}
			scan.base_span = span
			scan.base_len = n
		case "gasUsedRatio":
			if seen & 4 != 0 {
				return {}, Decode_Error.Invalid_Json
			}
			seen |= 4
			span, n, serr := fee_scan_array(p)
			if serr != .None {
				return {}, serr
			}
			scan.ratio_span = span
			scan.ratio_len = n
		case "reward":
			if seen & 8 != 0 {
				return {}, Decode_Error.Invalid_Json
			}
			seen |= 8
			span, n, rerr, present := fee_scan_reward(p, expected_reward_width)
			if rerr != .None && !present {
				return {}, rerr
			}
			if present {
				scan.reward_span = span
				scan.reward_outer_len = n
				scan.reward_row_err = rerr
				scan.has_reward = true
			}
		case:
			if serr := njson.cursor_skip(&p.cursor); serr.code != .None {
				return {}, decode_syntax_error(serr)
			}
		}
	}
	return fee_history_scan_validate(scan, seen, expected_block_count, expected_reward_width)
}

// fee_history_scan_validate checks required fields, lengths and reward shape.
@(private, require_results)
fee_history_scan_validate :: proc(
	scan_in: Fee_History_Scan,
	seen: u32,
	expected_block_count: u64,
	expected_reward_width: int,
) -> (Fee_History_Scan, Decode_Error) {
	scan := scan_in
	if seen & 1 == 0 || seen & 2 == 0 || seen & 4 == 0 {
		return {}, Decode_Error.Missing_Field
	}
	block_count := scan.ratio_len
	if block_count == 0 || u64(block_count) > expected_block_count {
		return {}, Decode_Error.Invalid_Quantity
	}
	if u64(scan.base_len) != u64(block_count) + 1 {
		return {}, Decode_Error.Invalid_Quantity
	}
	if scan.oldest_block > max(u64) - u64(block_count) {
		return {}, Decode_Error.Overflow
	}
	if scan.has_reward {
		if scan.reward_outer_len == 0 && expected_reward_width == 0 {
			scan.has_reward_out = false
		} else {
			if scan.reward_outer_len != block_count {
				return {}, Decode_Error.Invalid_Quantity
			}
			if scan.reward_row_err != nil {
				return {}, scan.reward_row_err
			}
			scan.has_reward_out = true
		}
	}
	return scan, nil
}

// decode_u256_array_body decodes exactly count elements from the array at cursor.
@(private, require_results)
decode_u256_array_body :: proc(
	sub: ^Decode_Parser,
	count: int,
) -> ([]types.U256, Decode_Error) {
	if err := njson.cursor_enter_array(&sub.cursor); err.code != .None {
		return nil, decode_syntax_error(err)
	}
	first := true
	if count == 0 {
		has_more, err := njson.cursor_next_elem(&sub.cursor, &first)
		if err.code != .None {
			return nil, decode_syntax_error(err)
		}
		if has_more {
			return nil, Decode_Error.Invalid_Json
		}
		return nil, nil
	}
	out, aerr := make([]types.U256, count, sub.allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< count {
		has_more, eerr := njson.cursor_next_elem(&sub.cursor, &first)
		if eerr.code != .None || !has_more {
			delete(out, sub.allocator)
			if eerr.code != .None {
				return nil, decode_syntax_error(eerr)
			}
			return nil, Decode_Error.Invalid_Json
		}
		v, verr := decode_read_u256(sub)
		if verr != .None {
			delete(out, sub.allocator)
			return nil, verr
		}
		out[i] = v
	}
	has_more, eerr := njson.cursor_next_elem(&sub.cursor, &first)
	if eerr.code != .None || has_more {
		delete(out, sub.allocator)
		if eerr.code != .None {
			return nil, decode_syntax_error(eerr)
		}
		return nil, Decode_Error.Invalid_Json
	}
	return out, nil
}

// decode_f64_array_body decodes a bounded gasUsedRatio array.
@(private, require_results)
decode_f64_array_body :: proc(
	sub: ^Decode_Parser,
	count: int,
) -> ([]f64, Decode_Error) {
	if err := njson.cursor_enter_array(&sub.cursor); err.code != .None {
		return nil, decode_syntax_error(err)
	}
	first := true
	out, aerr := make([]f64, count, sub.allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< count {
		has_more, eerr := njson.cursor_next_elem(&sub.cursor, &first)
		if eerr.code != .None || !has_more {
			delete(out, sub.allocator)
			if eerr.code != .None {
				return nil, decode_syntax_error(eerr)
			}
			return nil, Decode_Error.Invalid_Json
		}
		ratio, ferr := decode_read_f64(sub)
		if ferr != .None {
			delete(out, sub.allocator)
			return nil, ferr
		}
		if !(ratio >= 0 && ratio <= 1) {
			delete(out, sub.allocator)
			return nil, Decode_Error.Invalid_Quantity
		}
		out[i] = ratio
	}
	has_more, eerr := njson.cursor_next_elem(&sub.cursor, &first)
	if eerr.code != .None || has_more {
		delete(out, sub.allocator)
		if eerr.code != .None {
			return nil, decode_syntax_error(eerr)
		}
		return nil, Decode_Error.Invalid_Json
	}
	return out, nil
}

// decode_reward_matrix decodes the validated reward rows into exact slices.
@(private, require_results)
decode_reward_matrix :: proc(
	sub: ^Decode_Parser,
	outer_len: int,
	width: int,
) -> ([][]types.U256, Decode_Error) {
	if err := njson.cursor_enter_array(&sub.cursor); err.code != .None {
		return nil, decode_syntax_error(err)
	}
	outer, aerr := make([][]types.U256, outer_len, sub.allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	first := true
	for i in 0 ..< outer_len {
		has_more, eerr := njson.cursor_next_elem(&sub.cursor, &first)
		if eerr.code != .None || !has_more {
			delete(outer, sub.allocator)
			if eerr.code != .None {
				return nil, decode_syntax_error(eerr)
			}
			return nil, Decode_Error.Invalid_Json
		}
		row, rerr := decode_u256_array_body(sub, width)
		if rerr != .None {
			for j in 0 ..< i {
				if len(outer[j]) > 0 {
					delete(outer[j], sub.allocator)
				}
			}
			delete(outer, sub.allocator)
			return nil, rerr
		}
		outer[i] = row
	}
	has_more, eerr := njson.cursor_next_elem(&sub.cursor, &first)
	if eerr.code != .None || has_more {
		for j in 0 ..< outer_len {
			if len(outer[j]) > 0 {
				delete(outer[j], sub.allocator)
			}
		}
		delete(outer, sub.allocator)
		if eerr.code != .None {
			return nil, decode_syntax_error(eerr)
		}
		return nil, Decode_Error.Invalid_Json
	}
	return outer, nil
}

// decode_fee_history_value decodes the validated fee history result.
@(private, require_results)
decode_fee_history_value :: proc(
	p: ^Decode_Parser,
	expected_block_count: u64,
	expected_reward_width: int,
) -> (Fee_History, Decode_Error) {
	scan, serr := fee_history_scan(p, expected_block_count, expected_reward_width)
	if serr != .None {
		return {}, serr
	}
	sub: Decode_Parser
	decode_parser_init(&sub, string(p.cursor.src), p.allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(sub.scratch)
	out: Fee_History
	out.oldest_block = scan.oldest_block
	sub.cursor.pos = scan.base_span.start
	base, berr := decode_u256_array_body(&sub, scan.base_len)
	if berr != nil {
		return {}, berr
	}
	out.base_fee_per_gas = base
	sub.cursor.pos = scan.ratio_span.start
	ratios, rerr := decode_f64_array_body(&sub, scan.ratio_len)
	if rerr != .None {
		fee_history_destroy(&out, p.allocator)
		return {}, rerr
	}
	out.gas_used_ratio = ratios
	if scan.has_reward_out {
		sub.cursor.pos = scan.reward_span.start
		rewards, wre := decode_reward_matrix(&sub, scan.reward_outer_len, expected_reward_width)
		if wre != nil {
			fee_history_destroy(&out, p.allocator)
			return {}, wre
		}
		out.reward = rewards
	}
	return out, nil
}
