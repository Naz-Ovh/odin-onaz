package evm_rpc

import "core:mem"
import "core:testing"

@(private)
GETH_LOG_JSON :: `{"address":"` + HARD_TO_HEX +
	`","topics":["` + HARD_TOPIC_HEX +
	`"],"data":"0x1234","blockNumber":"0x10","transactionHash":"` + HARD_HASH_HEX +
	`","transactionIndex":"0x1","blockHash":"` + HARD_BLOCK_HASH_HEX +
	`","blockTimestamp":"0x66f0c0a0","logIndex":"0x0","removed":false}`

@(private)
GETH_LOGS_JSON :: "[" + GETH_LOG_JSON + "]"

@(test)
test_decode_geth_log_order_handover :: proc(t: ^testing.T) {
	fixture_logs, fixture_err := decode_result_logs(HARD_LOGS_JSON, context.allocator)
	defer logs_destroy(&fixture_logs, context.allocator)
	testing.expect(t, fixture_err == nil)
	geth_logs, geth_err := decode_result_logs(GETH_LOGS_JSON, context.allocator)
	defer logs_destroy(&geth_logs, context.allocator)
	testing.expect(t, geth_err == nil)
	testing.expect_value(t, len(fixture_logs), 1)
	testing.expect_value(t, len(geth_logs), 1)
	if len(fixture_logs) == 1 && len(geth_logs) == 1 {
		testing.expect(t, diff_eq_log(fixture_logs[0], geth_logs[0]))
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	allocated, alloc_err := decode_result_logs(GETH_LOGS_JSON, ta)
	testing.expect(t, alloc_err == nil)
	testing.expect_value(t, len(allocated), 1)
	testing.expect_value(t, track.total_allocation_count, i64(3))
	testing.expect_value(t, track.total_memory_allocated, i64(size_of(Log) + 32 + 2))
	logs_destroy(&allocated, ta)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)

	dup_prefix := "[" + GETH_LOG_JSON[:len(`{"address":"` + HARD_TO_HEX + `"`)] +
		`,"address":"` + HARD_TO_HEX + `"` +
		GETH_LOG_JSON[len(`{"address":"` + HARD_TO_HEX + `"`):] + "]"
	hard_expect_error(t, .Logs, dup_prefix, .Invalid_Json)
	dup_before := "[" + GETH_LOG_JSON[:len(GETH_LOG_JSON) - 1] +
		`,"address":"` + HARD_TO_HEX + `"}]`
	hard_expect_error(t, .Logs, dup_before, .Invalid_Json)
	dup_after := `[{"address":"` + HARD_TO_HEX +
		`","topics":["` + HARD_TOPIC_HEX +
		`"],"data":"0x1234","blockNumber":"0x10","transactionHash":"` + HARD_HASH_HEX +
		`","transactionHash":"` + HARD_HASH_HEX +
		`","transactionIndex":"0x1","blockHash":"` + HARD_BLOCK_HASH_HEX +
		`","blockTimestamp":"0x66f0c0a0","logIndex":"0x0","removed":false}]`
	hard_expect_error(t, .Logs, dup_after, .Invalid_Json)
}
