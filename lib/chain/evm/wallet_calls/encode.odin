package wallet_calls

import "base:runtime"
import "core:strconv"
import eip5792 "onaz:chain/evm/eip5792"
import jsonrpc "onaz:net/jsonrpc"
import types "onaz:chain/evm/types"

// Two-pass bounded JSON encoders for EIP-5792 results. The dry pass computes
// the exact byte length and limit; the write pass fills one allocation.

@(private)
wc_writer :: struct {
	out:   []u8,
	pos:   int,
	limit: int,
	dry:   bool,
	err:   eip5792.Error,
}

@(private)
wc_put_str :: proc(w: ^wc_writer, s: string) {
	if w.err != .None { return }
	n := len(s)
	if n < 0 || w.pos < 0 || w.pos > w.limit || n > w.limit - w.pos {
		w.err = .Invalid_Size
		return
	}
	if !w.dry {
		if w.pos > len(w.out) || n > len(w.out) - w.pos {
			w.err = .Invalid_Size
			return
		}
		copy(w.out[w.pos:], transmute([]u8)s)
	}
	w.pos += n
}

@(private)
wc_put_byte :: proc(w: ^wc_writer, b: u8) {
	if w.err != .None { return }
	if w.pos < 0 || w.pos >= w.limit {
		w.err = .Invalid_Size
		return
	}
	if !w.dry {
		if w.pos >= len(w.out) {
			w.err = .Invalid_Size
			return
		}
		w.out[w.pos] = b
	}
	w.pos += 1
}

@(private)
wc_put_escaped :: proc(w: ^wc_writer, s: string) {
	if w.err != .None { return }
	if w.pos < 0 || w.pos > w.limit || w.pos > len(w.out) && !w.dry {
		w.err = .Invalid_Size
		return
	}
	if w.dry {
		n, nok := jsonrpc.json_string_escaped_len(s, .Unicode_Controls)
		if !nok || n > w.limit - w.pos {
			w.err = .Invalid_Size
			return
		}
		w.pos += n
		return
	}
	limit := min(w.limit - w.pos, len(w.out) - w.pos)
	written, wok := jsonrpc.json_string_escape(
		w.out[w.pos:w.pos + limit], s, .Unicode_Controls,
	)
	if !wok {
		w.err = .Invalid_Size
		return
	}
	w.pos += written
}

@(private)
wc_put_quoted :: proc(w: ^wc_writer, s: string) {
	wc_put_byte(w, '"')
	wc_put_escaped(w, s)
	wc_put_byte(w, '"')
}

@(private)
wc_put_hex_bytes :: proc(w: ^wc_writer, data: []u8) {
	if w.err != .None { return }
	if len(data) > max(int) / 2 {
		w.err = .Invalid_Size
		return
	}
	wc_put_str(w, `"0x`)
	start := w.pos
	if !w.dry && w.err == .None {
		digits := types.HEX_DIGITS_LOWER
		if start < 0 || start > len(w.out) || 2 * len(data) > len(w.out) - start {
			w.err = .Invalid_Size
			return
		}
		for b, i in data {
			w.out[start + 2 * i] = digits[b >> 4]
			w.out[start + 2 * i + 1] = digits[b & 0x0f]
		}
	}
	if w.err != .None { return }
	if w.pos < 0 || w.pos > w.limit || 2 * len(data) > w.limit - w.pos {
		w.err = .Invalid_Size
		return
	}
	w.pos += 2 * len(data)
	wc_put_byte(w, '"')
}

@(private)
wc_put_address :: proc(w: ^wc_writer, addr: types.Address) {
	a := addr
	wc_put_hex_bytes(w, a[:])
}

@(private)
wc_put_hash :: proc(w: ^wc_writer, h: types.Hash) {
	hh := h
	wc_put_hex_bytes(w, hh[:])
}

@(private)
wc_put_quantity_dec :: proc(w: ^wc_writer, v: u64) {
	buf: [24]u8
	s, _ := strconv.write_uint(buf[:], v, 10)
	wc_put_str(w, string(s))
}

@(private)
wc_put_quantity_hex :: proc(w: ^wc_writer, v: u64) {
	wc_put_str(w, `"0x`)
	if v == 0 {
		wc_put_byte(w, '0')
	} else {
		buf: [24]u8
		hex, _ := strconv.write_uint(buf[:], v, 16)
		wc_put_str(w, string(hex))
	}
	wc_put_byte(w, '"')
}

@(private)
wc_emit_receipt :: proc(w: ^wc_writer, receipt: eip5792.Call_Receipt) {
	wc_put_str(w, `{"logs":[`)
	for log, i in receipt.logs {
		if i > 0 { wc_put_byte(w, ',') }
		wc_put_str(w, `{"address":`)
		wc_put_address(w, log.address)
		wc_put_str(w, `,"data":`)
		wc_put_hex_bytes(w, log.data)
		wc_put_str(w, `,"topics":[`)
		for topic, j in log.topics {
			if j > 0 { wc_put_byte(w, ',') }
			wc_put_hash(w, topic)
		}
		wc_put_str(w, `]}`)
	}
	wc_put_byte(w, ']')
	wc_put_str(w, `,"status":`)
	wc_put_quantity_hex(w, receipt.status)
	wc_put_str(w, `,"blockHash":`)
	wc_put_hash(w, receipt.block_hash)
	wc_put_str(w, `,"blockNumber":`)
	wc_put_quantity_hex(w, receipt.block_number)
	wc_put_str(w, `,"gasUsed":`)
	wc_put_quantity_hex(w, receipt.gas_used)
	wc_put_str(w, `,"transactionHash":`)
	wc_put_hash(w, receipt.transaction_hash)
	wc_put_byte(w, '}')
}

@(private)
wc_emit_send_calls_result :: proc(w: ^wc_writer, id: string) {
	wc_put_str(w, `{"id":`)
	wc_put_quoted(w, id)
	wc_put_byte(w, '}')
}

@(private, require_results)
wc_encode_send_calls_result :: proc(
	id: string, allocator: runtime.Allocator,
) -> (string, eip5792.Error) {
	if len(id) == 0 || len(id) > eip5792.SEND_CALLS_MAX_ID_BYTES { return "", .Invalid_Id }
	limit := eip5792.SEND_CALLS_MAX_RESULT_BYTES
	dry := wc_writer{limit = limit, dry = true}
	wc_emit_send_calls_result(&dry, id)
	if dry.err != .None { return "", dry.err }
	out, aerr := make([]u8, dry.pos, allocator)
	if aerr != nil { return "", .Alloc_Failed }
	dst := wc_writer{out = out, limit = limit}
	wc_emit_send_calls_result(&dst, id)
	if dst.err != .None || dst.pos != dry.pos {
		delete(out, allocator)
		return "", .Invalid_Request
	}
	return string(out), .None
}

@(private, require_results)
wc_calls_status_shape_valid :: proc(result: eip5792.Calls_Status_Result) -> bool {
	if len(result.receipts) > eip5792.CALLS_STATUS_MAX_RECEIPTS { return false }
	if caps, has := result.capabilities.?; has &&
		len(caps) > eip5792.CALLS_STATUS_MAX_RESULT_BYTES {
		return false
	}
	for receipt in result.receipts {
		if len(receipt.logs) > eip5792.CALLS_STATUS_MAX_LOGS { return false }
		for log in receipt.logs {
			if len(log.topics) > eip5792.CALLS_STATUS_MAX_TOPICS { return false }
		}
	}
	return true
}

@(private)
wc_emit_calls_status_result :: proc(w: ^wc_writer, result: eip5792.Calls_Status_Result) {
	version := result.version
	if len(version) == 0 { version = eip5792.EIP5792_VERSION }
	wc_put_byte(w, '{')
	wc_put_str(w, `"version":`)
	wc_put_quoted(w, version)
	wc_put_str(w, `,"id":`)
	wc_put_quoted(w, result.id)
	wc_put_str(w, `,"chainId":`)
	wc_put_quantity_hex(w, result.chain_id)
	wc_put_str(w, `,"status":`)
	wc_put_quantity_dec(w, u64(result.status))
	wc_put_str(w, `,"atomic":`)
	if result.atomic {
		wc_put_str(w, "true")
	} else {
		wc_put_str(w, "false")
	}
	if result.has_receipts {
		wc_put_str(w, `,"receipts":[`)
		for receipt, i in result.receipts {
			if i > 0 { wc_put_byte(w, ',') }
			wc_emit_receipt(w, receipt)
		}
		wc_put_byte(w, ']')
	}
	if caps, has := result.capabilities.?; has && len(caps) > 0 {
		wc_put_str(w, `,"capabilities":`)
		wc_put_str(w, string(caps))
	}
	wc_put_byte(w, '}')
}

@(private, require_results)
wc_encode_calls_status_result :: proc(
	result: eip5792.Calls_Status_Result, allocator: runtime.Allocator,
) -> (string, eip5792.Error) {
	if len(result.id) == 0 || len(result.id) > eip5792.CALLS_STATUS_MAX_ID_BYTES {
		return "", .Invalid_Id
	}
	if !wc_calls_status_shape_valid(result) { return "", .Invalid_Size }
	limit := eip5792.CALLS_STATUS_MAX_RESULT_BYTES
	dry := wc_writer{limit = limit, dry = true}
	wc_emit_calls_status_result(&dry, result)
	if dry.err != .None { return "", dry.err }
	out, aerr := make([]u8, dry.pos, allocator)
	if aerr != nil { return "", .Alloc_Failed }
	dst := wc_writer{out = out, limit = limit}
	wc_emit_calls_status_result(&dst, result)
	if dst.err != .None || dst.pos != dry.pos {
		delete(out, allocator)
		return "", .Invalid_Request
	}
	return string(out), .None
}

@(private, require_results)
wc_clone_literal :: proc(s: string, allocator: runtime.Allocator) -> (string, eip5792.Error) {
	if len(s) == 0 { return "", .None }
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil { return "", .Alloc_Failed }
	copy(out, transmute([]u8)s)
	return string(out), .None
}
