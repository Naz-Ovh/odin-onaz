// Test-only snapshot of the pre-R3 client async decode helpers used by the
// differential test. Production helpers now live in onaz:chain/evm/rpc.
package client

import "base:runtime"
import njson "onaz:encoding/njson"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private, require_results)
old_async_tx_validate_json :: proc(raw: string) -> bool {
	c := njson.cursor_init_string(raw)
	if err := njson.cursor_skip(&c); err.code != .None {
		return false
	}
	return njson.cursor_finish_trailing(&c).code == .None
}

// old_async_tx_read_number reads a JSON number and exposes its kind and value
// without naming njson's package-private parsed number type.
@(private, require_results)
old_async_tx_read_number :: proc(c: ^njson.Cursor) -> (
	kind:  njson.Kind,
	i_val: i64,
	u_val: u64,
	f_val: f64,
	err:   rpc.Decode_Error,
) {
	pk, perr := njson.cursor_peek_kind(c)
	if perr.code != .None {
		return .Null, 0, 0, 0, rpc.Decode_Error.Invalid_Json
	}
	if pk != .Float {
		return pk, 0, 0, 0, nil
	}
	pv, nerr := njson.cursor_read_number(c)
	if nerr.code != .None {
		return .Null, 0, 0, 0, rpc.Decode_Error.Invalid_Json
	}
	return pv.kind, pv.i_val, pv.u_val, pv.f_val, nil
}

@(private, require_results)
old_async_tx_decode_string_value :: proc(raw: string, allocator: runtime.Allocator) -> (string, bool, rpc.Error) {
	value, owned, derr := rpc.decode_json_result_string(raw, allocator)
	if derr != .None {
		return "", false, rpc.Error(derr)
	}
	return value, owned, nil
}

@(private, require_results)
old_async_tx_decode_result_u64 :: proc(raw: string, allocator: runtime.Allocator) -> (u64, rpc.Error) {
	return rpc.decode_result_u64(raw, allocator)
}

@(private, require_results)
old_async_tx_decode_number_root :: proc(raw: string) -> (u64, types.U256, bool, rpc.Error) {
	c := njson.cursor_init_string(raw)
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		return 0, {}, false, rpc.Decode_Error.Invalid_Json
	}
	if kind != .Float {
		if !old_async_tx_validate_json(raw) {
			return 0, {}, false, rpc.Decode_Error.Invalid_Json
		}
		return 0, {}, false, rpc.Decode_Error.Wrong_Type
	}
	num_kind, i_val, u_val, _, rerr := old_async_tx_read_number(&c)
	if rerr != nil {
		return 0, {}, false, rerr
	}
	if njson.cursor_finish_trailing(&c).code != .None {
		return 0, {}, false, rpc.Decode_Error.Invalid_Json
	}
	switch num_kind {
	case .Int:
		if i_val < 0 {
			return 0, {}, false, rpc.Decode_Error.Invalid_Quantity
		}
		return u64(i_val), types.u256_from_u64(u64(i_val)), true, nil
	case .Uint:
		return u_val, types.u256_from_u64(u_val), true, nil
	case .Null, .Bool, .Float, .String, .Array, .Object:
		return 0, {}, false, rpc.Decode_Error.Wrong_Type
	}
	return 0, {}, false, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
old_async_tx_decode_quoted_u256 :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, rpc.Error) {
	inner, owned, serr := old_async_tx_decode_string_value(raw, allocator)
	if serr != nil {
		return {}, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	return rpc.parse_quantity_u256(inner)
}

@(private, require_results)
old_async_tx_decode_result_u256 :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, rpc.Error) {
	if len(raw) >= 2 && raw[0] == '"' && raw[len(raw) - 1] == '"' {
		return old_async_tx_decode_quoted_u256(raw, allocator)
	}
	u64_val, u256_val, is_u64, err := old_async_tx_decode_number_root(raw)
	if err != nil {
		return {}, err
	}
	if is_u64 {
		_ = u64_val
		return u256_val, nil
	}
	return {}, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
old_async_tx_decode_result_hash :: proc(raw: string, allocator: runtime.Allocator) -> (types.Hash, rpc.Error) {
	if len(raw) >= 2 && raw[0] == '"' && raw[len(raw) - 1] == '"' {
		inner, owned, serr := old_async_tx_decode_string_value(raw, allocator)
		if serr != nil {
			return {}, serr
		}
		defer if owned {
			delete(inner, allocator)
		}
		return rpc.parse_data_hash(inner)
	}
	if !old_async_tx_validate_json(raw) {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	return {}, rpc.Decode_Error.Wrong_Type
}

@(private)
Async_Tx_Fee_Scan :: struct {
	oldest_pos:       int,
	base_start:       int,
	ratio_start:      int,
	reward_start:     int,
	base_len:         int,
	ratio_len:        int,
	reward_outer_len: int,
	seen:             u32,
	has_reward:       bool,
	reward_row_err:   rpc.Error,
}

@(private, require_results)
old_async_tx_fee_scan_fields :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
) -> (Async_Tx_Fee_Scan, rpc.Error) {
	if err := njson.cursor_enter_object(c); err.code != .None {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	scan: Async_Tx_Fee_Scan
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, scratch)
		if ferr.code != .None {
			return {}, rpc.Decode_Error.Invalid_Json
		}
		if !has_more {
			break
		}
		switch key {
		case "oldestBlock":
			if scan.seen & 1 != 0 {
				return {}, rpc.Decode_Error.Invalid_Json
			}
			scan.seen |= 1
			scan.oldest_pos = c.pos
			if serr := njson.cursor_skip(c); serr.code != .None {
				return {}, rpc.Decode_Error.Invalid_Json
			}
		case "baseFeePerGas":
			if scan.seen & 2 != 0 {
				return {}, rpc.Decode_Error.Invalid_Json
			}
			scan.seen |= 2
			scan.base_start = c.pos
			n, aerr := old_async_tx_scan_array(c)
			if aerr != nil {
				return {}, aerr
			}
			scan.base_len = n
		case "gasUsedRatio":
			if scan.seen & 4 != 0 {
				return {}, rpc.Decode_Error.Invalid_Json
			}
			scan.seen |= 4
			scan.ratio_start = c.pos
			n, aerr := old_async_tx_scan_array(c)
			if aerr != nil {
				return {}, aerr
			}
			scan.ratio_len = n
		case "reward":
			if scan.seen & 8 != 0 {
				return {}, rpc.Decode_Error.Invalid_Json
			}
			scan.seen |= 8
			rkind, rkerr := njson.cursor_peek_kind(c)
			if rkerr.code != .None {
				return {}, rpc.Decode_Error.Invalid_Json
			}
			if rkind == .Null {
				if err := njson.cursor_read_null(c); err.code != .None {
					return {}, rpc.Decode_Error.Invalid_Json
				}
			} else {
				if rkind != .Array {
					return {}, rpc.Decode_Error.Wrong_Type
				}
				scan.has_reward = true
				scan.reward_start = c.pos
				n, row_err, rerr := old_async_tx_scan_reward(c)
				if rerr != nil {
					return {}, rerr
				}
				scan.reward_outer_len = n
				scan.reward_row_err = row_err
			}
		case:
			if serr := njson.cursor_skip(c); serr.code != .None {
				return {}, rpc.Decode_Error.Invalid_Json
			}
		}
	}
	if njson.cursor_finish_trailing(c).code != .None {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	return scan, nil
}

@(private, require_results)
old_async_tx_fee_check_shape :: proc(
	scan: ^Async_Tx_Fee_Scan,
	oldest: u64,
) -> rpc.Error {
	if scan.seen & 1 == 0 || scan.seen & 2 == 0 || scan.seen & 4 == 0 {
		return rpc.Decode_Error.Missing_Field
	}
	if scan.ratio_len != 1 || scan.base_len != 2 {
		return rpc.Decode_Error.Invalid_Quantity
	}
	if oldest > max(u64) - 1 {
		return rpc.Decode_Error.Overflow
	}
	if scan.has_reward {
		if scan.reward_outer_len != 1 {
			return rpc.Decode_Error.Invalid_Quantity
		}
		if scan.reward_row_err != nil {
			return scan.reward_row_err
		}
	}
	return nil
}

// old_async_tx_decode_fee_probe validates the one-block [50] eth_feeHistory result
// with rpc's field rules and extracts only the base fee and reward for fill.
@(private, require_results)
old_async_tx_decode_fee_probe :: proc(raw: string, allocator: runtime.Allocator) -> (Fee_Probe, rpc.Error) {
	c := njson.cursor_init_string(raw)
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	if kind != .Object {
		if !old_async_tx_validate_json(raw) {
			return {}, rpc.Decode_Error.Invalid_Json
		}
		return {}, rpc.Decode_Error.Wrong_Type
	}
	scratch: [dynamic]u8
	scratch.allocator = allocator
	if aerr := reserve(&scratch, 64); aerr != nil {
		return {}, rpc.Decode_Error.Allocation_Failed
	}
	defer delete(scratch)
	scan, serr := old_async_tx_fee_scan_fields(&c, &scratch)
	if serr != nil {
		return {}, serr
	}
	if scan.seen & 1 == 0 {
		return {}, rpc.Decode_Error.Missing_Field
	}
	oc := njson.cursor_init_string(raw)
	oc.pos = scan.oldest_pos
	oldest, oerr := old_async_tx_decode_u64_at(&oc, &scratch)
	if oerr != nil {
		return {}, oerr
	}
	if cerr := old_async_tx_fee_check_shape(&scan, oldest); cerr != nil {
		return {}, cerr
	}
	out := Fee_Probe{probed = true}
	bc := njson.cursor_init_string(raw)
	bc.pos = scan.base_start
	if err := njson.cursor_enter_array(&bc); err.code != .None {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	bfirst := true
	for _ in 0 ..< 2 {
		has, eerr := njson.cursor_next_elem(&bc, &bfirst)
		if eerr.code != .None || !has {
			return {}, rpc.Decode_Error.Invalid_Json
		}
		base, berr := old_async_tx_decode_u256_at(&bc, &scratch)
		if berr != nil {
			return {}, berr
		}
		out.base = base
		out.has_base = true
	}
	rc := njson.cursor_init_string(raw)
	rc.pos = scan.ratio_start
	if err := njson.cursor_enter_array(&rc); err.code != .None {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	rfirst := true
	if _, eerr := njson.cursor_next_elem(&rc, &rfirst); eerr.code != .None {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	if _, rerr := old_async_tx_decode_ratio_at(&rc); rerr != nil {
		return {}, rerr
	}
	if scan.has_reward {
		wc := njson.cursor_init_string(raw)
		wc.pos = scan.reward_start
		if err := njson.cursor_enter_array(&wc); err.code != .None {
			return {}, rpc.Decode_Error.Invalid_Json
		}
		wfirst := true
		if _, eerr := njson.cursor_next_elem(&wc, &wfirst); eerr.code != .None {
			return {}, rpc.Decode_Error.Invalid_Json
		}
		if err := njson.cursor_enter_array(&wc); err.code != .None {
			return {}, rpc.Decode_Error.Invalid_Json
		}
		inner_first := true
		if _, eerr := njson.cursor_next_elem(&wc, &inner_first); eerr.code != .None {
			return {}, rpc.Decode_Error.Invalid_Json
		}
		reward, werr := old_async_tx_decode_u256_at(&wc, &scratch)
		if werr != nil {
			return {}, werr
		}
		out.reward = reward
		out.has_reward = true
	}
	return out, nil
}

@(private, require_results)
old_async_tx_scan_array :: proc(c: ^njson.Cursor) -> (int, rpc.Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return 0, rpc.Decode_Error.Invalid_Json
	}
	if kind != .Array {
		return 0, rpc.Decode_Error.Wrong_Type
	}
	if err := njson.cursor_enter_array(c); err.code != .None {
		return 0, rpc.Decode_Error.Invalid_Json
	}
	first := true
	n := 0
	for {
		has, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None {
			return 0, rpc.Decode_Error.Invalid_Json
		}
		if !has {
			break
		}
		if serr := njson.cursor_skip(c); serr.code != .None {
			return 0, rpc.Decode_Error.Invalid_Json
		}
		n += 1
	}
	return n, nil
}

@(private, require_results)
old_async_tx_scan_reward :: proc(c: ^njson.Cursor) -> (int, rpc.Error, rpc.Error) {
	if err := njson.cursor_enter_array(c); err.code != .None {
		return 0, nil, rpc.Decode_Error.Invalid_Json
	}
	first := true
	n := 0
	row_err: rpc.Error
	for {
		has, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None {
			return 0, nil, rpc.Decode_Error.Invalid_Json
		}
		if !has {
			break
		}
		rk, rkerr := njson.cursor_peek_kind(c)
		if rkerr.code != .None {
			return 0, nil, rpc.Decode_Error.Invalid_Json
		}
		if rk != .Array {
			if row_err == nil {
				row_err = rpc.Decode_Error.Wrong_Type
			}
		} else {
			cp := c^
			row_len, lerr := 0, rpc.Error(nil)
			if err := njson.cursor_enter_array(&cp); err.code != .None {
				lerr = rpc.Decode_Error.Invalid_Json
			} else {
				rf := true
				for {
					rh, re := njson.cursor_next_elem(&cp, &rf)
					if re.code != .None {
						lerr = rpc.Decode_Error.Invalid_Json
						break
					}
					if !rh {
						break
					}
					if serr := njson.cursor_skip(&cp); serr.code != .None {
						lerr = rpc.Decode_Error.Invalid_Json
						break
					}
					row_len += 1
				}
			}
			if lerr != nil {
				return 0, nil, lerr
			}
			if row_len != 1 && row_err == nil {
				row_err = rpc.Decode_Error.Invalid_Quantity
			}
		}
		if serr := njson.cursor_skip(c); serr.code != .None {
			return 0, nil, rpc.Decode_Error.Invalid_Json
		}
		n += 1
	}
	return n, row_err, nil
}

@(private, require_results)
old_async_tx_decode_u64_at :: proc(c: ^njson.Cursor, scratch: ^[dynamic]u8) -> (u64, rpc.Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return 0, rpc.Decode_Error.Invalid_Json
	}
	if kind == .String {
		inner, _, serr := njson.cursor_read_string(c, scratch)
		if serr.code != .None {
			if serr.code == .No_Mem {
				return 0, rpc.Decode_Error.Allocation_Failed
			}
			return 0, rpc.Decode_Error.Invalid_Json
		}
		return rpc.parse_quantity_u64(inner)
	}
	num_kind, i_val, u_val, _, rerr := old_async_tx_read_number(c)
	if rerr != nil {
		return 0, rerr
	}
	switch num_kind {
	case .Int:
		if i_val < 0 {
			return 0, rpc.Decode_Error.Invalid_Quantity
		}
		return u64(i_val), nil
	case .Uint:
		return u_val, nil
	case .Null, .Bool, .Float, .String, .Array, .Object:
		return 0, rpc.Decode_Error.Wrong_Type
	}
	return 0, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
old_async_tx_decode_u256_at :: proc(c: ^njson.Cursor, scratch: ^[dynamic]u8) -> (types.U256, rpc.Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	if kind == .String {
		inner, _, serr := njson.cursor_read_string(c, scratch)
		if serr.code != .None {
			if serr.code == .No_Mem {
				return {}, rpc.Decode_Error.Allocation_Failed
			}
			return {}, rpc.Decode_Error.Invalid_Json
		}
		return rpc.parse_quantity_u256(inner)
	}
	num_kind, i_val, u_val, _, rerr := old_async_tx_read_number(c)
	if rerr != nil {
		return {}, rerr
	}
	switch num_kind {
	case .Int:
		if i_val < 0 {
			return {}, rpc.Decode_Error.Invalid_Quantity
		}
		return types.u256_from_u64(u64(i_val)), nil
	case .Uint:
		return types.u256_from_u64(u_val), nil
	case .Null, .Bool, .Float, .String, .Array, .Object:
		return {}, rpc.Decode_Error.Wrong_Type
	}
	return {}, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
old_async_tx_decode_ratio_at :: proc(c: ^njson.Cursor) -> (f64, rpc.Error) {
	num_kind, i_val, u_val, f_val, rerr := old_async_tx_read_number(c)
	if rerr != nil {
		if rerr == rpc.Decode_Error.Invalid_Json {
			return 0, rpc.Decode_Error.Invalid_Quantity
		}
		return 0, rerr
	}
	ratio: f64
	switch num_kind {
	case .Int:
		ratio = f64(i_val)
	case .Uint:
		ratio = f64(u_val)
	case .Float:
		ratio = f_val
	case .Null, .Bool, .String, .Array, .Object:
		return 0, rpc.Decode_Error.Wrong_Type
	}
	if !(ratio >= 0 && ratio <= 1) {
		return 0, rpc.Decode_Error.Invalid_Quantity
	}
	return ratio, nil
}
