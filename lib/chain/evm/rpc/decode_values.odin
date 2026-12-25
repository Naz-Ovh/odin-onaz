package evm_rpc

import "base:runtime"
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
	{key = "blockHash", offset = u16(offset_of(Receipt, block_hash)), kind = .Opt_Hash},
	{key = "blockNumber", offset = u16(offset_of(Receipt, block_number)), kind = .Opt_U64},
	{key = "from", offset = u16(offset_of(Receipt, from)), kind = .Address, required = true},
	{key = "to", offset = u16(offset_of(Receipt, to)), kind = .Opt_Address},
	{key = "contractAddress", offset = u16(offset_of(Receipt, contract_address)), kind = .Opt_Address},
	{key = "cumulativeGasUsed", offset = u16(offset_of(Receipt, cumulative_gas_used)), kind = .U64, required = true},
	{key = "gasUsed", offset = u16(offset_of(Receipt, gas_used)), kind = .U64, required = true},
	{key = "effectiveGasPrice", offset = u16(offset_of(Receipt, effective_gas_price)), kind = .Opt_U256},
	{key = "status", offset = u16(offset_of(Receipt, status)), kind = .Opt_U64},
	{key = "type", offset = u16(offset_of(Receipt, tx_type)), kind = .Opt_U64},
	{key = "logs", offset = u16(offset_of(Receipt, logs)), kind = .Logs, required = true},
}

@(private, rodata)
TRANSACTION_FIELDS := [?]Decode_Field{
	{key = "blockHash", offset = u16(offset_of(Transaction_Info, block_hash)), kind = .Opt_Hash},
	{key = "blockNumber", offset = u16(offset_of(Transaction_Info, block_number)), kind = .Opt_U64},
	{key = "from", offset = u16(offset_of(Transaction_Info, from)), kind = .Address, required = true},
	{key = "gas", offset = u16(offset_of(Transaction_Info, gas)), kind = .U64, required = true},
	{key = "gasPrice", offset = u16(offset_of(Transaction_Info, gas_price)), kind = .Opt_U256},
	{key = "hash", offset = u16(offset_of(Transaction_Info, hash)), kind = .Hash, required = true},
	{key = "input", offset = u16(offset_of(Transaction_Info, input)), kind = .Bytes, required = true},
	{key = "nonce", offset = u16(offset_of(Transaction_Info, nonce)), kind = .U64, required = true},
	{key = "to", offset = u16(offset_of(Transaction_Info, to)), kind = .Opt_Address},
	{key = "transactionIndex", offset = u16(offset_of(Transaction_Info, transaction_index)), kind = .Opt_U64},
	{key = "value", offset = u16(offset_of(Transaction_Info, value)), kind = .U256, required = true},
	{key = "type", offset = u16(offset_of(Transaction_Info, tx_type)), kind = .Opt_U64},
	{key = "maxFeePerGas", offset = u16(offset_of(Transaction_Info, max_fee_per_gas)), kind = .Opt_U256},
	{key = "maxPriorityFeePerGas", offset = u16(offset_of(Transaction_Info, max_priority_fee_per_gas)), kind = .Opt_U256},
	{key = "chainId", offset = u16(offset_of(Transaction_Info, chain_id)), kind = .Opt_U64},
}

@(private, rodata)
BLOCK_FIELDS := [?]Decode_Field{
	{key = "number", offset = u16(offset_of(Block_Header, number)), kind = .Opt_U64},
	{key = "hash", offset = u16(offset_of(Block_Header, hash)), kind = .Opt_Hash},
	{key = "parentHash", offset = u16(offset_of(Block_Header, parent_hash)), kind = .Hash, required = true},
	{key = "miner", offset = u16(offset_of(Block_Header, miner)), kind = .Address, required = true},
	{key = "gasLimit", offset = u16(offset_of(Block_Header, gas_limit)), kind = .U64, required = true},
	{key = "gasUsed", offset = u16(offset_of(Block_Header, gas_used)), kind = .U64, required = true},
	{key = "timestamp", offset = u16(offset_of(Block_Header, timestamp)), kind = .U64, required = true},
	{key = "baseFeePerGas", offset = u16(offset_of(Block_Header, base_fee_per_gas)), kind = .Opt_U256},
	{key = "transactions", offset = 0, kind = .Block_Transactions, required = true},
}

#assert(len(LOG_FIELDS) <= 64)
#assert(len(RECEIPT_FIELDS) <= 64)
#assert(len(TRANSACTION_FIELDS) <= 64)
#assert(len(BLOCK_FIELDS) <= 64)

@(private, require_results)
decode_topics_value :: proc(p: ^Decode_Parser) -> ([]types.Hash, Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return nil, kerr
	}
	if kind != .Array {
		return nil, Decode_Error.Wrong_Type
	}
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return nil, decode_syntax_error(err)
	}
	list: Staged_List(types.Hash, 16) = ---
	staged_list_init(&list, p.allocator, p.cursor.pos, p.cursor.pos)
	first := true
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			staged_list_release(&list)
			return nil, decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		h, herr := decode_read_hash(p)
		if herr != .None {
			staged_list_release(&list)
			return nil, herr
		}
		if !staged_list_push(&list, h, p.cursor.pos) {
			staged_list_release(&list)
			return nil, Decode_Error.Allocation_Failed
		}
	}
	out, ok := staged_list_finish(&list)
	if !ok {
		staged_list_release(&list)
		return nil, Decode_Error.Allocation_Failed
	}
	return out, nil
}

// decode_log_value decodes one log object from the cursor.
@(private, require_results)
decode_log_value :: proc(p: ^Decode_Parser) -> (Log, Decode_Error) {
	fast, handled, ferr := decode_log_fast(p)
	if handled {
		return fast, ferr
	}
	out: Log
	if err := decode_object_fields(p, &out, LOG_FIELDS[:]); err != .None {
		log_destroy(&out, p.allocator)
		return {}, err
	}
	return out, .None
}

@(private)
logs_list_cleanup :: proc(list: ^Staged_List(Log, 16), allocator: runtime.Allocator) {
	view := staged_list_view(list)
	for i in 0 ..< len(view) {
		log_destroy(&view[i], allocator)
	}
	staged_list_release(list)
}

// decode_logs_value decodes an array of logs with exact returned storage.
@(private, require_results)
decode_logs_value :: proc(p: ^Decode_Parser) -> ([]Log, Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return nil, kerr
	}
	if kind != .Array {
		return nil, Decode_Error.Wrong_Type
	}
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return nil, decode_syntax_error(err)
	}
	list: Staged_List(Log, 16) = ---
	staged_list_init(&list, p.allocator, p.cursor.pos, len(p.cursor.src))
	first := true
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			logs_list_cleanup(&list, p.allocator)
			return nil, decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		log_value, lerr := decode_log_value(p)
		if lerr != .None {
			logs_list_cleanup(&list, p.allocator)
			return nil, lerr
		}
		if !staged_list_push(&list, log_value, p.cursor.pos) {
			log_destroy(&log_value, p.allocator)
			logs_list_cleanup(&list, p.allocator)
			return nil, Decode_Error.Allocation_Failed
		}
	}
	out, ok := staged_list_finish(&list)
	if !ok {
		logs_list_cleanup(&list, p.allocator)
		return nil, Decode_Error.Allocation_Failed
	}
	return out, nil
}

// decode_receipt_value decodes one receipt object from the cursor.
@(private, require_results)
decode_receipt_value :: proc(p: ^Decode_Parser) -> (Receipt, Decode_Error) {
	out: Receipt
	if err := decode_object_fields(p, &out, RECEIPT_FIELDS[:]); err != nil {
		receipt_destroy(&out, p.allocator)
		return {}, err
	}
	return out, nil
}

// decode_transaction_value decodes one transaction object from the cursor.
@(private, require_results)
decode_transaction_value :: proc(p: ^Decode_Parser) -> (Transaction_Info, Decode_Error) {
	out: Transaction_Info
	if err := decode_object_fields(p, &out, TRANSACTION_FIELDS[:]); err != nil {
		transaction_info_destroy(&out, p.allocator)
		return {}, err
	}
	return out, nil
}

@(private)
block_tx_cleanup :: proc(
	hashes: ^Staged_List(types.Hash, 16),
	txs: ^Staged_List(Transaction_Info, 16),
	allocator: runtime.Allocator,
) {
	view := staged_list_view(txs)
	for i in 0 ..< len(view) {
		transaction_info_destroy(&view[i], allocator)
	}
	staged_list_release(txs)
	staged_list_release(hashes)
}

// decode_block_transactions_field decodes mixed block hashes and transactions.
@(private, require_results)
decode_block_transactions_field :: proc(p: ^Decode_Parser, out: ^Block_Header) -> Decode_Error {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return kerr
	}
	if kind != .Array {
		return Decode_Error.Wrong_Type
	}
	if err := njson.cursor_enter_array(&p.cursor); err.code != .None {
		return decode_syntax_error(err)
	}
	start := p.cursor.pos
	max_end := len(p.cursor.src)
	hashes: Staged_List(types.Hash, 16) = ---
	txs: Staged_List(Transaction_Info, 16) = ---
	staged_list_init(&hashes, p.allocator, start, max_end)
	staged_list_init(&txs, p.allocator, start, max_end)
	first := true
	for {
		has_more, eerr := njson.cursor_next_elem(&p.cursor, &first)
		if eerr.code != .None {
			block_tx_cleanup(&hashes, &txs, p.allocator)
			return decode_syntax_error(eerr)
		}
		if !has_more {
			break
		}
		ek, kerr2 := decode_peek(p)
		if kerr2 != nil {
			block_tx_cleanup(&hashes, &txs, p.allocator)
			return kerr2
		}
		if ek == .String {
			h, herr := decode_read_hash(p)
			if herr != .None {
				block_tx_cleanup(&hashes, &txs, p.allocator)
				return herr
			}
			if !staged_list_push(&hashes, h, p.cursor.pos) {
				block_tx_cleanup(&hashes, &txs, p.allocator)
				return Decode_Error.Allocation_Failed
			}
		} else {
			tx, terr := decode_transaction_value(p)
			if terr != .None {
				block_tx_cleanup(&hashes, &txs, p.allocator)
				return terr
			}
			if !staged_list_push(&txs, tx, p.cursor.pos) {
				transaction_info_destroy(&tx, p.allocator)
				block_tx_cleanup(&hashes, &txs, p.allocator)
				return Decode_Error.Allocation_Failed
			}
		}
	}
	hashes_out, hashes_ok := staged_list_finish(&hashes)
	if !hashes_ok {
		block_tx_cleanup(&hashes, &txs, p.allocator)
		return Decode_Error.Allocation_Failed
	}
	txs_out, txs_ok := staged_list_finish(&txs)
	if !txs_ok {
		if len(hashes_out) > 0 {
			delete(hashes_out, p.allocator)
		}
		block_tx_cleanup(&hashes, &txs, p.allocator)
		return Decode_Error.Allocation_Failed
	}
	out.transaction_hashes = hashes_out
	out.transactions = txs_out
	return nil
}

// decode_block_value decodes one block object from the cursor.
@(private, require_results)
decode_block_value :: proc(p: ^Decode_Parser) -> (Block_Header, Decode_Error) {
	out: Block_Header
	if err := decode_object_fields(p, &out, BLOCK_FIELDS[:]); err != nil {
		block_header_destroy(&out, p.allocator)
		return {}, err
	}
	return out, nil
}
