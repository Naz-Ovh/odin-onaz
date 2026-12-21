package client

import "core:fmt"
import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(test)
test_async_tx_scalar_replies_allocate_free :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	u64_value, u64_err := async_tx_decode_result_u64(`"0x2a"`, alloc)
	testing.expect(t, u64_err == nil)
	testing.expect_value(t, u64_value, u64(42))
	u64_live := len(track.allocation_map)
	u64_total := track.total_allocation_count

	u256_value, u256_err := async_tx_decode_result_u256(`"0x2a"`, alloc)
	testing.expect(t, u256_err == nil)
	testing.expect(t, types.u256_eq(u256_value, types.u256_from_u64(42)))
	u256_live := len(track.allocation_map)
	u256_total := track.total_allocation_count - u64_total

	hash_raw := `"0x1111111111111111111111111111111111111111111111111111111111111111"`
	hash_value, hash_err := async_tx_decode_result_hash(hash_raw, alloc)
	testing.expect(t, hash_err == nil)
	testing.expect_value(t, hash_value,
		must_hash("0x1111111111111111111111111111111111111111111111111111111111111111"))
	hash_live := len(track.allocation_map)
	hash_total := track.total_allocation_count - u64_total - u256_total

	fmt.printfln(
		"async_tx scalar replies: quoted allocs u64=%d u256=%d hash=%d live u64=%d u256=%d hash=%d",
		u64_total, u256_total, hash_total, u64_live, u256_live, hash_live,
	)
	testing.expect_value(t, u64_total, i64(0))
	testing.expect_value(t, u256_total, i64(0))
	testing.expect_value(t, hash_total, i64(0))
	testing.expect_value(t, u64_live, 0)
	testing.expect_value(t, u256_live, 0)
	testing.expect_value(t, hash_live, 0)

	// Escaped quoted scalars use the owned fallback and free it.
	before_escaped := track.total_allocation_count
	escaped_u64, escaped_u64_err := async_tx_decode_result_u64(`"0x\u0032a"`, alloc)
	testing.expect(t, escaped_u64_err == nil)
	testing.expect_value(t, escaped_u64, u64(42))
	escaped_u256, escaped_u256_err := async_tx_decode_result_u256(`"0x\u0032a"`, alloc)
	testing.expect(t, escaped_u256_err == nil)
	testing.expect(t, types.u256_eq(escaped_u256, types.u256_from_u64(42)))
	escaped_hash_raw := `"0x\u0030` +
		`000000000000000000000000000000000000000000000000000000000000000` + `"`
	escaped_hash, escaped_hash_err := async_tx_decode_result_hash(escaped_hash_raw, alloc)
	testing.expect(t, escaped_hash_err == nil)
	testing.expect_value(t, escaped_hash, types.Hash{})
	testing.expect(t, track.total_allocation_count > before_escaped)
	testing.expect_value(t, len(track.allocation_map), 0)

	// Numeric JSON integers remain a supported DOM fallback without leaks.
	numeric_u64, numeric_u64_err := async_tx_decode_result_u64(`42`, alloc)
	testing.expect(t, numeric_u64_err == nil)
	testing.expect_value(t, numeric_u64, u64(42))
	numeric_u256, numeric_u256_err := async_tx_decode_result_u256(`42`, alloc)
	testing.expect(t, numeric_u256_err == nil)
	testing.expect(t, types.u256_eq(numeric_u256, types.u256_from_u64(42)))
	testing.expect_value(t, len(track.allocation_map), 0)

	// Malformed strings and wrong JSON types remain errors without leaks.
	_, bad_escape_err := async_tx_decode_result_u64(`"0x\q"`, alloc)
	testing.expect(t, bad_escape_err != nil)
	_, wrong_type_err := async_tx_decode_result_u64(`null`, alloc)
	testing.expect(t, wrong_type_err != nil)
	if de, ok := wrong_type_err.(rpc.Decode_Error); ok {
		testing.expect_value(t, de, rpc.Decode_Error.Wrong_Type)
	} else {
		testing.expect(t, false)
	}
	testing.expect_value(t, len(track.allocation_map), 0)

	// Escaped fallback allocation failure is retained as Allocation_Failed.
	fail_state := Async_Tx_Fail_Alloc_State{}
	fail_alloc := async_tx_fail_allocator(&fail_state)
	_, oom_err := async_tx_decode_result_u64(`"0x\u0032a"`, fail_alloc)
	testing.expect(t, oom_err != nil)
	if de, ok := oom_err.(rpc.Decode_Error); ok {
		testing.expect_value(t, de, rpc.Decode_Error.Allocation_Failed)
	} else {
		testing.expect(t, false)
	}
}
