package evm_rpc

import "core:strings"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

@(private, rodata)
LOG_FIELDS := [?]Decode_Field{
	{key = "address", offset = u16(offset_of(Log, address)), kind = .Address, required = true},
	{key = "topics", offset = u16(offset_of(Log, topics)), kind = .Topics, required = true},
	{key = "data", offset = u16(offset_of(Log, data)), kind = .Bytes, required = true},
	{key = "blockNumber", offset = u16(offset_of(Log, block_number)), kind = .Opt_U64},
	{key = "blockHash", offset = u16(offset_of(Log, block_hash)), kind = .Opt_Hash},
	{key = "transactionHash", offset = u16(offset_of(Log, transaction_hash)), kind = .Opt_Hash},
	{key = "transactionIndex", offset = u16(offset_of(Log, transaction_index)), kind = .Opt_U64},
	{key = "logIndex", offset = u16(offset_of(Log, log_index)), kind = .Opt_U64},
	{key = "removed", offset = u16(offset_of(Log, removed)), kind = .Bool},
}

@(private, rodata)
RECEIPT_FIELDS := [?]Decode_Field{
	{key = "transactionHash", offset = u16(offset_of(Receipt, transaction_hash)), kind = .Hash, required = true},
	{key = "transactionIndex", offset = u16(offset_of(Receipt, transaction_index)), kind = .U64, required = true},
	{key = "from", offset = u16(offset_of(Receipt, from)), kind = .Address, required = true},
	{key = "cumulativeGasUsed", offset = u16(offset_of(Receipt, cumulative_gas_used)), kind = .U64, required = true},
	{key = "gasUsed", offset = u16(offset_of(Receipt, gas_used)), kind = .U64, required = true},
	{key = "blockHash", offset = u16(offset_of(Receipt, block_hash)), kind = .Opt_Hash},
	{key = "blockNumber", offset = u16(offset_of(Receipt, block_number)), kind = .Opt_U64},
	{key = "to", offset = u16(offset_of(Receipt, to)), kind = .Opt_Address},
	{key = "contractAddress", offset = u16(offset_of(Receipt, contract_address)), kind = .Opt_Address},
	{key = "effectiveGasPrice", offset = u16(offset_of(Receipt, effective_gas_price)), kind = .Opt_U256},
	{key = "status", offset = u16(offset_of(Receipt, status)), kind = .Opt_U64},
	{key = "type", offset = u16(offset_of(Receipt, tx_type)), kind = .Opt_U64},
	{key = "logs", offset = u16(offset_of(Receipt, logs)), kind = .Logs, required = true},
}

@(private, rodata)
TRANSACTION_FIELDS := [?]Decode_Field{
	{key = "hash", offset = u16(offset_of(Transaction_Info, hash)), kind = .Hash, required = true},
	{key = "from", offset = u16(offset_of(Transaction_Info, from)), kind = .Address, required = true},
	{key = "nonce", offset = u16(offset_of(Transaction_Info, nonce)), kind = .U64, required = true},
	{key = "value", offset = u16(offset_of(Transaction_Info, value)), kind = .U256, required = true},
	{key = "gas", offset = u16(offset_of(Transaction_Info, gas)), kind = .U64, required = true},
	{key = "to", offset = u16(offset_of(Transaction_Info, to)), kind = .Opt_Address},
	{key = "gasPrice", offset = u16(offset_of(Transaction_Info, gas_price)), kind = .Opt_U256},
	{key = "maxFeePerGas", offset = u16(offset_of(Transaction_Info, max_fee_per_gas)), kind = .Opt_U256},
	{key = "maxPriorityFeePerGas", offset = u16(offset_of(Transaction_Info, max_priority_fee_per_gas)), kind = .Opt_U256},
	{key = "input", offset = u16(offset_of(Transaction_Info, input)), kind = .Bytes, required = true},
	{key = "blockNumber", offset = u16(offset_of(Transaction_Info, block_number)), kind = .Opt_U64},
	{key = "blockHash", offset = u16(offset_of(Transaction_Info, block_hash)), kind = .Opt_Hash},
	{key = "transactionIndex", offset = u16(offset_of(Transaction_Info, transaction_index)), kind = .Opt_U64},
	{key = "type", offset = u16(offset_of(Transaction_Info, tx_type)), kind = .Opt_U64},
	{key = "chainId", offset = u16(offset_of(Transaction_Info, chain_id)), kind = .Opt_U64},
}

@(private, rodata)
BLOCK_FIELDS := [?]Decode_Field{
	{key = "parentHash", offset = u16(offset_of(Block_Header, parent_hash)), kind = .Hash, required = true},
	{key = "timestamp", offset = u16(offset_of(Block_Header, timestamp)), kind = .U64, required = true},
	{key = "gasLimit", offset = u16(offset_of(Block_Header, gas_limit)), kind = .U64, required = true},
	{key = "gasUsed", offset = u16(offset_of(Block_Header, gas_used)), kind = .U64, required = true},
	{key = "miner", offset = u16(offset_of(Block_Header, miner)), kind = .Address, required = true},
	{key = "number", offset = u16(offset_of(Block_Header, number)), kind = .Opt_U64},
	{key = "hash", offset = u16(offset_of(Block_Header, hash)), kind = .Opt_Hash},
	{key = "baseFeePerGas", offset = u16(offset_of(Block_Header, base_fee_per_gas)), kind = .Opt_U256},
	{key = "transactions", offset = 0, kind = .Block_Transactions, required = true},
}
#assert(len(LOG_FIELDS) <= 64)
#assert(len(RECEIPT_FIELDS) <= 64)
#assert(len(TRANSACTION_FIELDS) <= 64)
#assert(len(BLOCK_FIELDS) <= 64)

// decode_fast_count_array counts top-level array elements from raw bytes
// without moving the cursor or validating scalar contents. String spans are
// found with SIMD byte search; the decode pass validates every element.
@(private, require_results)
decode_fast_count_array :: proc(src: []u8, start: int) -> (int, Error) {
	n := len(src)
	if start < 0 || start >= n || src[start] != '[' {
		return 0, Decode_Error.Wrong_Type
	}
	i := start + 1
	depth := 1
	commas := 0
	has_token := false
	for i < n {
		c := src[i]
		if c == '"' {
			has_token = true
			i += 1
			for {
				if i >= n {
					return 0, Decode_Error.Invalid_Json
				}
				rel := strings.index_byte(string(src[i:]), '"')
				if rel < 0 {
					return 0, Decode_Error.Invalid_Json
				}
				i += rel
				backslashes := 0
				for j := i - 1; j >= start && src[j] == '\\'; j -= 1 {
					backslashes += 1
				}
				i += 1
				if backslashes % 2 == 0 {
					break
				}
			}
			continue
		}
		switch c {
		case '{', '[':
			depth += 1
			has_token = true
		case '}', ']':
			depth -= 1
			if depth == 0 {
				if c != ']' {
					return 0, Decode_Error.Invalid_Json
				}
				if !has_token {
					return 0, nil
				}
				return commas + 1, nil
			}
		case ',':
			if depth == 1 {
				commas += 1
			}
		case ' ', '\t', '\n', '\r':
		case:
			has_token = true
		}
		i += 1
	}
	return 0, Decode_Error.Invalid_Json
}

// decode_consume_empty_array advances over an already-known empty array.
@(private, require_results)
decode_consume_empty_array :: proc(p: ^Decode_Parser) -> Error {
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return decode_syntax_error(err)
	}
	first := true
	has_more, err := njson.cursor_next_elem(&p.cursor, &first)
	if err.code != .None {
		return decode_syntax_error(err)
	}
	if has_more {
		return Decode_Error.Invalid_Json
	}
	return nil
}

@(private, require_results)
decode_topics_counted :: proc(p: ^Decode_Parser) -> ([]types.Hash, Error) {
	count, cerr := decode_fast_count_array(p.cursor.src, p.cursor.pos)
	if cerr != nil {
		return nil, cerr
	}
	if count == 0 {
		return nil, decode_consume_empty_array(p)
	}
	topics, aerr := make([]types.Hash, count, p.allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		delete(topics, p.allocator)
		return nil, decode_syntax_error(err)
	}
	first := true
	for i in 0 ..< count {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None || !has_more {
			delete(topics, p.allocator)
			if eerr.code != .None {
				return nil, decode_syntax_error(eerr)
			}
			return nil, Decode_Error.Invalid_Json
		}
		h, herr := decode_read_hash(p)
		if herr != nil {
			delete(topics, p.allocator)
			return nil, herr
		}
		topics[i] = h
	}
	has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
	if eerr.code != .None || has_more {
		delete(topics, p.allocator)
		if eerr.code != .None {
			return nil, decode_syntax_error(eerr)
		}
		return nil, Decode_Error.Invalid_Json
	}
	return topics, nil
}

@(private, require_results)
decode_topics_value :: proc(p: ^Decode_Parser) -> ([]types.Hash, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return nil, kerr
	}
	if kind != .Array {
		return nil, Decode_Error.Wrong_Type
	}
	start_cursor := p.cursor
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return nil, decode_syntax_error(err)
	}
	stack: [8]types.Hash
	count := 0
	first := true
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			return nil, decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		if count >= len(stack) {
			p.cursor = start_cursor
			return decode_topics_counted(p)
		}
		h, herr := decode_read_hash(p)
		if herr != nil {
			return nil, herr
		}
		stack[count] = h
		count += 1
	}
	if count == 0 {
		return nil, nil
	}
	topics, aerr := make([]types.Hash, count, p.allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(topics, stack[:count])
	return topics, nil
}

// decode_log_value decodes one log object from the cursor.
@(private, require_results)
decode_log_value :: proc(p: ^Decode_Parser) -> (Log, Error) {
	out: Log
	if err := decode_object_fields(p, &out, LOG_FIELDS[:]); err != nil {
		log_destroy(&out, p.allocator)
		return {}, err
	}
	return out, nil
}

@(private, require_results)
decode_logs_grow :: proc(p: ^Decode_Parser) -> ([]Log, Error) {
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return nil, decode_syntax_error(err)
	}
	logs := make([dynamic]Log, 0, 8, p.allocator)
	first := true
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			for i in 0 ..< len(logs) {
				log_destroy(&logs[i], p.allocator)
			}
			delete(logs)
			return nil, decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		log_value, lerr := decode_log_value(p)
		if lerr != nil {
			for i in 0 ..< len(logs) {
				log_destroy(&logs[i], p.allocator)
			}
			delete(logs)
			return nil, lerr
		}
		if _, aerr := append(&logs, log_value); aerr != nil {
			log_destroy(&log_value, p.allocator)
			for i in 0 ..< len(logs) {
				log_destroy(&logs[i], p.allocator)
			}
			delete(logs)
			return nil, Decode_Error.Allocation_Failed
		}
	}
	if len(logs) == 0 {
		delete(logs)
		return nil, nil
	}
	return logs[:], nil
}

// decode_logs_value decodes an array of logs. Small arrays count first for
// exact allocation; large arrays grow the outer slice and still allocate each
// topic slice and data buffer exactly once.
@(private, require_results)
decode_logs_value :: proc(p: ^Decode_Parser) -> ([]Log, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return nil, kerr
	}
	if kind != .Array {
		return nil, Decode_Error.Wrong_Type
	}
	if len(p.cursor.src) >= 32 * 1024 {
		return decode_logs_grow(p)
	}
	count, cerr := decode_fast_count_array(p.cursor.src, p.cursor.pos)
	if cerr != nil {
		return nil, cerr
	}
	if count == 0 {
		return nil, decode_consume_empty_array(p)
	}
	logs, aerr := make([]Log, count, p.allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		delete(logs, p.allocator)
		return nil, decode_syntax_error(err)
	}
	first := true
	decoded := 0
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			for i in 0 ..< decoded {
				log_destroy(&logs[i], p.allocator)
			}
			delete(logs, p.allocator)
			return nil, decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		if decoded >= count {
			for i in 0 ..< decoded {
				log_destroy(&logs[i], p.allocator)
			}
			delete(logs, p.allocator)
			return nil, Decode_Error.Invalid_Json
		}
		log_value, lerr := decode_log_value(p)
		if lerr != nil {
			for i in 0 ..< decoded {
				log_destroy(&logs[i], p.allocator)
			}
			delete(logs, p.allocator)
			return nil, lerr
		}
		logs[decoded] = log_value
		decoded += 1
	}
	if decoded != count {
		for i in 0 ..< decoded {
			log_destroy(&logs[i], p.allocator)
		}
		delete(logs, p.allocator)
		return nil, Decode_Error.Invalid_Json
	}
	return logs, nil
}

// decode_receipt_value decodes one receipt object from the cursor.
@(private, require_results)
decode_receipt_value :: proc(p: ^Decode_Parser) -> (Receipt, Error) {
	out: Receipt
	if err := decode_object_fields(p, &out, RECEIPT_FIELDS[:]); err != nil {
		receipt_destroy(&out, p.allocator)
		return {}, err
	}
	return out, nil
}

// decode_transaction_value decodes one transaction object from the cursor.
@(private, require_results)
decode_transaction_value :: proc(p: ^Decode_Parser) -> (Transaction_Info, Error) {
	out: Transaction_Info
	if err := decode_object_fields(p, &out, TRANSACTION_FIELDS[:]); err != nil {
		transaction_info_destroy(&out, p.allocator)
		return {}, err
	}
	return out, nil
}

// decode_block_transactions_field counts and decodes the mixed hash/object
// block transactions array into exact typed slices.
@(private, require_results)
decode_block_transactions_field :: proc(p: ^Decode_Parser, out: ^Block_Header) -> Error {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return kerr
	}
	if kind != .Array {
		return Decode_Error.Wrong_Type
	}
	cp := p.cursor
	if err := njson.cursor_enter_array(&cp); err.code != .None {
		return decode_syntax_error(err)
	}
	tx_count, hash_count := 0, 0
	first := true
	for {
		has_more, eerr := njson.cursor_next_elem(&cp, &first)
		if eerr.code != .None {
			return decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		ek, kerr2 := njson.cursor_peek_kind(&cp)
		if kerr2.code != .None {
			return decode_syntax_error(kerr2)
		}
		if ek == .String {
			hash_count += 1
		} else {
			tx_count += 1
		}
		if serr := njson.cursor_skip(&cp); serr.code != .None {
			return decode_syntax_error(serr)
		}
	}
	hashes: []types.Hash
	txs: []Transaction_Info
	if hash_count > 0 {
		harr, aerr := make([]types.Hash, hash_count, p.allocator)
		if aerr != nil {
			return Decode_Error.Allocation_Failed
		}
		hashes = harr
	}
	if tx_count > 0 {
		tarr, aerr := make([]Transaction_Info, tx_count, p.allocator)
		if aerr != nil {
			if len(hashes) > 0 {
				delete(hashes, p.allocator)
			}
			return Decode_Error.Allocation_Failed
		}
		txs = tarr
	}
	out.transaction_hashes = hashes
	out.transactions = txs
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return decode_syntax_error(err)
	}
	first = true
	hi, ti := 0, 0
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			return decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		ek, kerr2 := decode_peek(p)
		if kerr2 != nil {
			return kerr2
		}
		if ek == .String {
			if hi >= hash_count {
				return Decode_Error.Invalid_Json
			}
			h, herr := decode_read_hash(p)
			if herr != nil {
				return herr
			}
			hashes[hi] = h
			hi += 1
		} else {
			if ti >= tx_count {
				return Decode_Error.Invalid_Json
			}
			tx, terr := decode_transaction_value(p)
			if terr != nil {
				return terr
			}
			txs[ti] = tx
			ti += 1
		}
	}
	if hi != hash_count || ti != tx_count {
		return Decode_Error.Invalid_Json
	}
	return nil
}

// decode_block_value decodes one block object from the cursor.
@(private, require_results)
decode_block_value :: proc(p: ^Decode_Parser) -> (Block_Header, Error) {
	out: Block_Header
	if err := decode_object_fields(p, &out, BLOCK_FIELDS[:]); err != nil {
		block_header_destroy(&out, p.allocator)
		return {}, err
	}
	return out, nil
}
