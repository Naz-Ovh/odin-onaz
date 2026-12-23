package evm_rpc

import "base:runtime"
import json "core:encoding/json"
import "core:mem"
import "core:strings"
import "core:testing"

@(private)
HARD_HASH_HEX :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"
@(private)
HARD_BLOCK_HASH_HEX :: "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6"
@(private)
HARD_ADDR_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
HARD_TO_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
@(private)
HARD_TOPIC_HEX :: "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

@(private)
HARD_LOG_JSON :: `{"address":"` + HARD_TO_HEX +
	`","topics":["` + HARD_TOPIC_HEX +
	`"],"data":"0x1234","blockNumber":"0x10","blockHash":"` + HARD_BLOCK_HASH_HEX +
	`","transactionHash":"` + HARD_HASH_HEX +
	`","transactionIndex":"0x1","logIndex":"0x0","removed":false}`

@(private)
HARD_LOGS_JSON :: "[" + HARD_LOG_JSON + "]"

@(private)
HARD_TX_JSON :: `{"blockHash":"` + HARD_BLOCK_HASH_HEX +
	`","blockNumber":"0x10","from":"` + HARD_ADDR_HEX +
	`","gas":"0x5208","gasPrice":"0x3b9aca00","hash":"` + HARD_HASH_HEX +
	`","input":"0xa9059cbb","nonce":"0x2a","to":"` + HARD_TO_HEX +
	`","transactionIndex":"0x0","value":"0xde0b6b3a7640000","type":"0x2"` +
	`,"maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","chainId":"0x1"}`

@(private)
HARD_RECEIPT_JSON :: `{"blockHash":"` + HARD_BLOCK_HASH_HEX +
	`","blockNumber":"0x10","contractAddress":null,"cumulativeGasUsed":"0x5208"` +
	`,"effectiveGasPrice":"0x3b9aca00","from":"` + HARD_ADDR_HEX +
	`","gasUsed":"0x5208","logs":` + HARD_LOGS_JSON +
	`,"status":"0x1","to":"` + HARD_TO_HEX +
	`","transactionHash":"` + HARD_HASH_HEX +
	`","transactionIndex":"0x0","type":"0x2"}`

@(private)
HARD_BLOCK_JSON :: `{"parentHash":"` + HARD_HASH_HEX +
	`","timestamp":"0x66f0c0a0","gasLimit":"0x1c9c380","gasUsed":"0x5208"` +
	`,"miner":"` + HARD_ADDR_HEX + `","number":"0x10","hash":"` +
	HARD_BLOCK_HASH_HEX + `","baseFeePerGas":"0x3b9aca00","transactions":[` +
	HARD_TX_JSON + `]}`

@(private)
HARD_FEE_JSON :: `{"oldestBlock":"0x10","baseFeePerGas":["0x1","0x2","0x3"]` +
	`,"gasUsedRatio":[0.25,0.5],"reward":[["0x1"],["0x2"]]}`

@(private)
Hard_Target :: enum {
	Receipt,
	Logs,
	Block,
	Tx,
	Fee,
}

@(private)
Hard_Fixture :: struct {
	target: Hard_Target,
	raw:    string,
}

@(private)
hard_expect_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private, require_results)
hard_decode_run :: proc(target: Hard_Target, raw: string, allocator: runtime.Allocator) -> Error {
	switch target {
	case .Receipt:
		maybe_receipt, err := decode_result_receipt(raw, allocator)
		if err == nil {
			if receipt, ok := maybe_receipt.?; ok {
				receipt_destroy(&receipt, allocator)
			}
		}
		return err
	case .Logs:
		logs, err := decode_result_logs(raw, allocator)
		if err == nil {
			logs_destroy(&logs, allocator)
		}
		return err
	case .Block:
		maybe_block, err := decode_result_block(raw, allocator)
		if err == nil {
			if block, ok := maybe_block.?; ok {
				block_header_destroy(&block, allocator)
			}
		}
		return err
	case .Tx:
		maybe_tx, err := decode_result_transaction(raw, allocator)
		if err == nil {
			if tx, ok := maybe_tx.?; ok {
				transaction_info_destroy(&tx, allocator)
			}
		}
		return err
	case .Fee:
		fh, err := decode_result_fee_history(raw, 2, 1, allocator)
		if err == nil {
			fee_history_destroy(&fh, allocator)
		}
		return err
	}
	return nil
}

@(private)
hard_expect_error :: proc(
	t: ^testing.T,
	target: Hard_Target,
	raw: string,
	want: Decode_Error,
) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	err := hard_decode_run(target, raw, ta)
	testing.expect(t, err == want)
	free_err := err
	error_destroy(&free_err, ta)
	hard_expect_clean(t, &track)
}

@(private)
hard_mutate :: proc(
	t: ^testing.T,
	target: Hard_Target,
	base: string,
	old: string,
	new_value: string,
	want: Decode_Error,
) {
	mutated, _ := strings.replace_all(base, old, new_value)
	defer delete(mutated)
	hard_expect_error(t, target, mutated, want)
}

@(private)
Hard_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
hard_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Hard_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.alloc_count
		st.alloc_count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
hard_alloc :: proc(st: ^Hard_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = hard_alloc_proc, data = st}
}

@(private, require_results)
hard_alloc_count_for :: proc(t: ^testing.T, target: Hard_Target, raw: string) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Hard_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = -1}
	alloc := hard_alloc(&state)
	err := hard_decode_run(target, raw, alloc)
	testing.expect(t, err == nil)
	free_err := err
	error_destroy(&free_err, alloc)
	hard_expect_clean(t, &track)
	return state.alloc_count
}

@(private)
hard_oom_sweep :: proc(t: ^testing.T, target: Hard_Target, raw: string) {
	total := hard_alloc_count_for(t, target, raw)
	testing.expect(t, total > 0)
	for fail_idx in 0 ..< total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		state := Hard_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = fail_idx}
		alloc := hard_alloc(&state)
		err := hard_decode_run(target, raw, alloc)
		testing.expect(t, err != nil)
		free_err := err
		error_destroy(&free_err, alloc)
		hard_expect_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_hardening_result_json_depth_and_size_bounds :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	accepted := strings.builder_make()
	defer strings.builder_destroy(&accepted)
	for _ in 0 ..< RPC_MAX_JSON_DEPTH {
		strings.write_byte(&accepted, '[')
	}
	strings.write_byte(&accepted, '0')
	for _ in 0 ..< RPC_MAX_JSON_DEPTH {
		strings.write_byte(&accepted, ']')
	}
	root, aerr := parse_result_json(strings.to_string(accepted), ta)
	testing.expect(t, aerr == nil)
	if aerr == nil {
		json.destroy_value(root, ta)
	}
	hard_expect_clean(t, &track)

	too_deep := strings.builder_make()
	defer strings.builder_destroy(&too_deep)
	for _ in 0 ..< RPC_MAX_JSON_DEPTH + 1 {
		strings.write_byte(&too_deep, '[')
	}
	strings.write_byte(&too_deep, '0')
	for _ in 0 ..< RPC_MAX_JSON_DEPTH + 1 {
		strings.write_byte(&too_deep, ']')
	}
	before := track.total_allocation_count
	_, derr := parse_result_json(strings.to_string(too_deep), ta)
	testing.expect(t, derr == Decode_Error.Invalid_Json)
	testing.expect_value(t, track.total_allocation_count - before, 0)
	hard_expect_clean(t, &track)
	hard_expect_error(t, .Receipt, strings.to_string(too_deep), .Invalid_Json)
	hard_expect_error(t, .Logs, strings.to_string(too_deep), .Invalid_Json)

	oversized, oerr := make([]u8, RPC_MAX_JSON_BYTES + 1, context.allocator)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		before_size := track.total_allocation_count
		_, serr := parse_result_json(string(oversized), ta)
		testing.expect(t, serr == Decode_Error.Overflow)
		testing.expect_value(t, track.total_allocation_count - before_size, 0)
		delete(oversized, context.allocator)
		hard_expect_clean(t, &track)
	}
}

@(test)
test_hardening_malformed_json_corpus :: proc(t: ^testing.T) {
	invalid := []string{
		"",
		" ",
		"\t",
		"{",
		"}",
		"[",
		"]",
		"nul",
		"tru",
		"fals",
		`{"a"}`,
		`{"a":}`,
		`{"a":1,}`,
		`[1,]`,
		`[,1]`,
		`{,}`,
		`"unterminated`,
		`"bad\xescape"`,
		"01",
		"-",
		"1.",
		"1e",
		"\xff",
		"null null",
		"[] {}",
		"{} 1",
		HARD_RECEIPT_JSON + " x",
		HARD_FEE_JSON + " 0",
	}
	targets := [5]Hard_Target{.Receipt, .Logs, .Block, .Tx, .Fee}
	for raw in invalid {
		for target in targets {
			hard_expect_error(t, target, raw, .Invalid_Json)
		}
	}
}

@(test)
test_hardening_truncated_results :: proc(t: ^testing.T) {
	fixtures := [5]Hard_Fixture{
		{.Receipt, HARD_RECEIPT_JSON},
		{.Logs, HARD_LOGS_JSON},
		{.Block, HARD_BLOCK_JSON},
		{.Tx, HARD_TX_JSON},
		{.Fee, HARD_FEE_JSON},
	}
	for fixture in fixtures {
		raw := fixture.raw
		hard_expect_error(t, fixture.target, "", .Invalid_Json)
		for cut in 1 ..< len(raw) {
			if cut > 3 && cut % 7 != 0 && cut != len(raw) - 1 {
				continue
			}
			hard_expect_error(t, fixture.target, raw[:cut], .Invalid_Json)
		}
	}
}

@(test)
test_hardening_malformed_receipt_and_log_fields :: proc(t: ^testing.T) {
	hard_expect_error(t, .Receipt, "[]", .Wrong_Type)
	hard_expect_error(t, .Receipt, "{}", .Missing_Field)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"transactionHash":"` + HARD_HASH_HEX + `"`,
		`"transactionHash":"0x1234"`, .Invalid_Hash)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"transactionIndex":"0x0"`, `"transactionIndex":"0x00"`, .Invalid_Quantity)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"from":"` + HARD_ADDR_HEX + `"`, `"from":"0x12"`, .Invalid_Address)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"gasUsed":"0x5208"`, `"gasUsed":"0x"`, .Invalid_Quantity)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"gasUsed":"0x5208"`, `"gasUsed":"5208"`, .Invalid_Quantity)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"logs":` + HARD_LOGS_JSON, `"logs":{}`, .Wrong_Type)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"topics":["` + HARD_TOPIC_HEX + `"]`, `"topics":null`, .Wrong_Type)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"topics":["` + HARD_TOPIC_HEX + `"],`, ``, .Missing_Field)
	hard_mutate(t, .Receipt, HARD_RECEIPT_JSON,
		`"data":"0x1234"`, `"data":"0x123"`, .Invalid_Hex)
	hard_mutate(t, .Logs, HARD_LOGS_JSON,
		`"topics":["` + HARD_TOPIC_HEX + `"]`,
		`"topics":["0x1234"]`, .Invalid_Hash)
	hard_mutate(t, .Logs, HARD_LOGS_JSON,
		`"address":"` + HARD_TO_HEX + `"`, `"address":"0x12"`, .Invalid_Address)
	hard_mutate(t, .Logs, HARD_LOGS_JSON,
		`"blockNumber":"0x10"`, `"blockNumber":"0x010"`, .Invalid_Quantity)
	hard_mutate(t, .Logs, HARD_LOGS_JSON,
		`"removed":false`, `"removed":"no"`, .Wrong_Type)
	hard_mutate(t, .Logs, HARD_LOGS_JSON,
		`"blockHash":"` + HARD_BLOCK_HASH_HEX + `"`,
		`"blockHash":"0x12"`, .Invalid_Hash)
	hard_expect_error(t, .Logs, `{}`, .Wrong_Type)
}

@(test)
test_hardening_malformed_block_and_tx_fields :: proc(t: ^testing.T) {
	hard_expect_error(t, .Block, "[]", .Wrong_Type)
	hard_expect_error(t, .Block, "{}", .Missing_Field)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"parentHash":"` + HARD_HASH_HEX + `"`,
		`"parentHash":"0x1234"`, .Invalid_Hash)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"timestamp":"0x66f0c0a0"`, `"timestamp":"0x066f0c0a0"`, .Invalid_Quantity)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"miner":"` + HARD_ADDR_HEX + `"`, `"miner":"0x1234"`, .Invalid_Address)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"gasLimit":"0x1c9c380"`, `"gasLimit":"1c9c380"`, .Invalid_Quantity)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"transactions":[` + HARD_TX_JSON + `]`, `"transactions":{}`, .Wrong_Type)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"transactions":[` + HARD_TX_JSON + `]`,
		`"transactions":["0x1234"]`, .Invalid_Hash)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"nonce":"0x2a"`, `"nonce":"0x02a"`, .Invalid_Quantity)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"value":"0xde0b6b3a7640000"`, `"value":"0x"`, .Invalid_Quantity)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"input":"0xa9059cbb"`, `"input":"0xa9059cb"`, .Invalid_Hex)
	hard_mutate(t, .Block, HARD_BLOCK_JSON,
		`"to":"` + HARD_TO_HEX + `"`, `"to":"0x1234"`, .Invalid_Address)
	hard_expect_error(t, .Tx, "[]", .Wrong_Type)
	hard_expect_error(t, .Tx, "{}", .Missing_Field)
	hard_mutate(t, .Tx, HARD_TX_JSON,
		`"hash":"` + HARD_HASH_HEX + `"`, `"hash":"0x1234"`, .Invalid_Hash)
	hard_mutate(t, .Tx, HARD_TX_JSON,
		`"from":"` + HARD_ADDR_HEX + `"`, `"from":"0x1234"`, .Invalid_Address)
	hard_mutate(t, .Tx, HARD_TX_JSON,
		`"chainId":"0x1"`, `"chainId":"0x01"`, .Invalid_Quantity)
	hard_mutate(t, .Tx, HARD_TX_JSON,
		`"type":"0x2"`, `"type":"0x02"`, .Invalid_Quantity)
}

@(test)
test_hardening_malformed_fee_history_fields :: proc(t: ^testing.T) {
	hard_expect_error(t, .Fee, "[]", .Wrong_Type)
	hard_expect_error(t, .Fee, "{}", .Missing_Field)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"oldestBlock":"0x10"`, `"oldestBlock":"0x010"`, .Invalid_Quantity)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"baseFeePerGas":["0x1","0x2","0x3"]`,
		`"baseFeePerGas":{}`, .Wrong_Type)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"baseFeePerGas":["0x1","0x2","0x3"]`,
		`"baseFeePerGas":["0x1","0x2"]`, .Invalid_Quantity)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"baseFeePerGas":["0x1","0x2","0x3"]`,
		`"baseFeePerGas":["0x1","0x02","0x3"]`, .Invalid_Quantity)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"gasUsedRatio":[0.25,0.5]`, `"gasUsedRatio":"bad"`, .Wrong_Type)
	hard_mutate(t, .Fee, HARD_FEE_JSON, `0.25`, `1.25`, .Invalid_Quantity)
	hard_mutate(t, .Fee, HARD_FEE_JSON, `0.25`, `-0.1`, .Invalid_Quantity)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"reward":[["0x1"],["0x2"]]`, `"reward":{}`, .Wrong_Type)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"reward":[["0x1"],["0x2"]]`, `"reward":[["0x1"]]`, .Invalid_Quantity)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"reward":[["0x1"],["0x2"]]`,
		`"reward":[["0x1"],["0x02"]]`, .Invalid_Quantity)
	hard_mutate(t, .Fee, HARD_FEE_JSON,
		`"reward":[["0x1"],["0x2"]]`, `"reward":[["0x1"],[]]`, .Invalid_Quantity)
}

@(test)
test_hardening_noncanonical_scalar_results :: proc(t: ^testing.T) {
	cases := []struct {
		raw:  string,
		want: Decode_Error,
	}{
		{`"0x01"`, .Invalid_Quantity},
		{`"0x00"`, .Invalid_Quantity},
		{`"0x"`, .Invalid_Quantity},
		{`"0x-1"`, .Invalid_Quantity},
		{`"0x1g"`, .Invalid_Quantity},
		{`"1"`, .Invalid_Quantity},
		{`"-1"`, .Invalid_Quantity},
		{`"0x10000000000000000"`, .Overflow},
	}
	for c in cases {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		_, err := decode_result_u64(c.raw, ta)
		testing.expect(t, err == c.want)
		free_err := err
		error_destroy(&free_err, ta)
		hard_expect_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_hardening_oom_rollback_sweeps :: proc(t: ^testing.T) {
	hard_oom_sweep(t, .Receipt, HARD_RECEIPT_JSON)
	hard_oom_sweep(t, .Logs, HARD_LOGS_JSON)
	hard_oom_sweep(t, .Block, HARD_BLOCK_JSON)
	hard_oom_sweep(t, .Tx, HARD_TX_JSON)
	hard_oom_sweep(t, .Fee, HARD_FEE_JSON)
}
