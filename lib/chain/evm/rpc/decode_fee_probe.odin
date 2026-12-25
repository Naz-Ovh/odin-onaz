package evm_rpc

import "base:runtime"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

// Fee_Probe_Result holds what fee filling needs from a one-block history. base
// is the next block's base fee; reward is present when the node returned one.
Fee_Probe_Result :: struct {
	base:       types.U256,
	reward:     types.U256,
	has_reward: bool,
}

// decode_result_fee_probe decodes an eth_feeHistory reply for one block and one
// percentile under the full fee history rules, without allocating.
@(require_results)
decode_result_fee_probe :: proc(raw: string, allocator: runtime.Allocator) -> (Fee_Probe_Result, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return {}, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	probe, err := decode_fee_probe_value(&p)
	if err != .None {
		return {}, decode_result_error(raw, err)
	}
	return probe, nil
}

// decode_fee_probe_value scans the object once, then reads its few values.
@(private, require_results)
decode_fee_probe_value :: proc(p: ^Decode_Parser) -> (Fee_Probe_Result, Decode_Error) {
	scan, serr := fee_history_scan(p, 1, 1)
	if serr != .None {
		return {}, serr
	}
	if err := decode_result_trailing(p); err != nil {
		return {}, err
	}
	out: Fee_Probe_Result
	p.cursor.pos = scan.base_span.start
	bases: [2]types.U256
	if err := decode_fixed_u256_array(p, bases[:]); err != nil {
		return {}, err
	}
	out.base = bases[1]
	p.cursor.pos = scan.ratio_span.start
	if err := decode_enter_first_elem(p); err != nil {
		return {}, err
	}
	ratio, rerr := decode_read_f64(p)
	if rerr == Decode_Error.Invalid_Json {
		// The scan accepted the syntax, so the number itself is out of range.
		return {}, Decode_Error.Invalid_Quantity
	}
	if rerr != .None {
		return {}, rerr
	}
	if !(ratio >= 0 && ratio <= 1) {
		return {}, Decode_Error.Invalid_Quantity
	}
	if scan.has_reward_out {
		p.cursor.pos = scan.reward_span.start
		if err := decode_enter_first_elem(p); err != nil {
			return {}, err
		}
		rewards: [1]types.U256
		if err := decode_fixed_u256_array(p, rewards[:]); err != nil {
			return {}, err
		}
		out.reward = rewards[0]
		out.has_reward = true
	}
	return out, nil
}

// decode_enter_first_elem enters a scanned, non-empty array at its first element.
@(private, require_results)
decode_enter_first_elem :: proc(p: ^Decode_Parser) -> Decode_Error {
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return decode_syntax_error(err)
	}
	first := true
	has_more, err := njson.cursor_next_elem(&p.cursor, &first)
	if err.code != .None {
		return decode_syntax_error(err)
	}
	if !has_more {
		return Decode_Error.Invalid_Json
	}
	return nil
}

// decode_fixed_u256_array fills dst from an array with exactly len(dst) quantities.
@(private, require_results)
decode_fixed_u256_array :: proc(p: ^Decode_Parser, dst: []types.U256) -> Decode_Error {
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return decode_syntax_error(err)
	}
	first := true
	for i in 0 ..= len(dst) {
		has_more, err := njson.cursor_next_elem(&p.cursor, &first)
		if err.code != .None {
			return decode_syntax_error(err)
		}
		if has_more != (i < len(dst)) {
			return Decode_Error.Invalid_Json
		}
		if has_more {
			value, verr := decode_read_u256(p)
			if verr != .None {
				return verr
			}
			dst[i] = value
		}
	}
	return nil
}
