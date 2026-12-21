package evm_rpc

import "core:math"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
FH_REALISTIC_JSON :: `{"oldestBlock":"0x10b52f","baseFeePerGas":["0x3fa63a3f","0x37f999ee","0x3e36f20a","0x4099f79a","0x430d532d","0x46fcd4a4"],"gasUsedRatio":[0.017712333333333333,0.9458865666666667,0.6534561,0.6517375666666667,0.7347769666666667],"reward":[["0x3b9aca00","0x59682f00"],["0x3a13012","0x3a13012"],["0x3a13012","0x3a13012"],["0xf4240","0xf4240"],["0xf4240","0xf4240"]]}`

@(private)
FH_TRUNCATED_JSON :: `{"oldestBlock":"0x0","baseFeePerGas":["0x0","0x64","0x65"],"gasUsedRatio":[0,1],"reward":[["0x0"],["0x1"]]}`

@(private)
FH_LEGACY_JSON :: `{"oldestBlock":"0x10","baseFeePerGas":["0x0","0x0","0x0"],"gasUsedRatio":[0.0,1.0]}`

@(private)
fh_test_decode_clean :: proc(
	t: ^testing.T,
	raw: string,
	expected_blocks: u64,
	expected_width: int,
	want_ok: bool,
	want_err := Decode_Error.None,
) {
	base := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base, base)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	fh, err := decode_result_fee_history(
		raw,
		expected_blocks,
		expected_width,
		ta,
	)
	if want_ok {
		testing.expect(t, err == nil)
		if err == nil {
			fee_history_destroy(&fh, ta)
		}
	} else {
		testing.expect(t, err != nil)
		if err != nil {
			de, ok := err.(Decode_Error)
			testing.expect(t, ok && de == want_err)
		}
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_fee_history_checked_valid_realistic_truncated_legacy :: proc(t: ^testing.T) {
	base := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base, base)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	fh, err := decode_result_fee_history(FH_REALISTIC_JSON, 5, 2, ta)
	testing.expect(t, err == nil)
	if err == nil {
		testing.expect_value(t, fh.oldest_block, u64(0x10b52f))
		testing.expect_value(t, len(fh.base_fee_per_gas), 6)
		testing.expect_value(t, len(fh.gas_used_ratio), 5)
		testing.expect_value(t, len(fh.reward), 5)
		testing.expect_value(t, len(fh.reward[0]), 2)
		testing.expect(t, types.u256_eq(fh.base_fee_per_gas[5], types.u256_from_u64(0x46fcd4a4)))
		testing.expect(t, types.u256_eq(fh.reward[4][1], types.u256_from_u64(0xf4240)))
		fee_history_destroy(&fh, ta)
	}

	// Legitimate truncation: requested 5 blocks, returned 2 near genesis.
	truncated, terr := decode_result_fee_history(FH_TRUNCATED_JSON, 5, 1, ta)
	testing.expect(t, terr == nil)
	if terr == nil {
		testing.expect_value(t, truncated.oldest_block, u64(0))
		testing.expect_value(t, len(truncated.base_fee_per_gas), 3)
		testing.expect_value(t, len(truncated.gas_used_ratio), 2)
		testing.expect_value(t, len(truncated.reward), 2)
		testing.expect_value(t, truncated.gas_used_ratio[0], 0.0)
		testing.expect_value(t, truncated.gas_used_ratio[1], 1.0)
		fee_history_destroy(&truncated, ta)
	}
	// Same response exceeds requested 1 block.
	fh_test_decode_clean(t, FH_TRUNCATED_JSON, 1, 1, false, .Invalid_Quantity)

	// Pre-London chain: required baseFeePerGas is zero-filled n+1, reward may
	// be absent. Zero base fees and absent reward are valid.
	legacy, lerr := decode_result_fee_history(FH_LEGACY_JSON, 2, 0, ta)
	testing.expect(t, lerr == nil)
	if lerr == nil {
		testing.expect_value(t, len(legacy.base_fee_per_gas), 3)
		testing.expect_value(t, len(legacy.gas_used_ratio), 2)
		testing.expect_value(t, len(legacy.reward), 0)
		testing.expect(t, types.u256_eq(legacy.base_fee_per_gas[0], types.u256_from_u64(0)))
		fee_history_destroy(&legacy, ta)
	}

	// Missing, null and empty (when no percentiles requested) optional reward.
	fh_test_decode_clean(t, FH_LEGACY_JSON, 2, 0, true)
	fh_test_decode_clean(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":null}`,
		1, 1, true)
	fh_test_decode_clean(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[]}`,
		1, 0, true)
	fh_test_decode_clean(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[[]]}`,
		1, 0, true)
	// Oldest block arithmetic boundary: oldest + n must fit u64.
	fh_test_decode_clean(t,
		`{"oldestBlock":"0xfffffffffffffffe","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`,
		1, 0, true)
	fh_test_decode_clean(t,
		`{"oldestBlock":"0xfffffffffffffffd","baseFeePerGas":["0x1","0x1","0x1"],"gasUsedRatio":[0.5,0.25]}`,
		2, 0, true)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_fee_history_checked_malformed_results :: proc(t: ^testing.T) {
	Bad_Case :: struct {
		raw:          string,
		expected:     u64,
		width:        int,
		want_err:     Decode_Error,
	}
	cases := [?]Bad_Case{
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[-0.01]}`, 1, 0, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[1.0001]}`, 1, 0, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":["0.5"]}`, 1, 0, .Wrong_Type},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1"],"gasUsedRatio":[]}`, 1, 0, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1"],"gasUsedRatio":[0.5]}`, 1, 0, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1","0x1"],"gasUsedRatio":[0.5]}`, 1, 0, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","gasUsedRatio":[0.5]}`, 1, 0, .Missing_Field},
		{`{"oldestBlock":"0x1","baseFeePerGas":null,"gasUsedRatio":[0.5]}`, 1, 0, .Wrong_Type},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"]}`, 1, 0, .Missing_Field},
		{`{"baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`, 1, 0, .Missing_Field},
		{`{"oldestBlock":"0x01","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`, 1, 0, .Invalid_Quantity},
		{`{"oldestBlock":"0xffffffffffffffff","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`, 1, 0, .Overflow},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[["0x1"],["0x1"]]}`, 1, 1, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[["0x1","0x2"]]}`, 1, 1, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":["0x1"]}`, 1, 1, .Wrong_Type},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[["0x01"]]}`, 1, 1, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1","0x1"],"gasUsedRatio":[0.5,0.25],"reward":[["0x1"],["0x01"]]}`, 2, 1, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[]}`, 1, 1, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[[]]}`, 1, 1, .Invalid_Quantity},
		{FH_REALISTIC_JSON, 4, 2, .Invalid_Quantity},
		{`not json`, 1, 0, .Invalid_Json},
		{`[]`, 1, 0, .Wrong_Type},
	}
	for c in cases {
		fh_test_decode_clean(t, c.raw, c.expected, c.width, false, c.want_err)
	}
	// Invalid decoder context is rejected rather than using sentinels.
	fh_test_decode_clean(t, FH_REALISTIC_JSON, 0, 2, false, .Invalid_Quantity)
	fh_test_decode_clean(t, FH_REALISTIC_JSON, 5, -1, false, .Invalid_Quantity)
}

@(test)
test_fee_history_public_checked_context :: proc(t: ^testing.T) {
	response := `{"jsonrpc":"2.0","id":0,"result":` + FH_REALISTIC_JSON + `}`
	entries := [?]Mock_Entry{{method = "eth_feeHistory", params = "", response = response}}
	c := client_init(Mock_Transport{entries = entries[:]})
	defer client_destroy(&c)

	fh, err := fee_history(&c, 5, .Latest, []f64{20, 30})
	testing.expect(t, err == nil)
	if err == nil {
		testing.expect_value(t, len(fh.gas_used_ratio), 5)
		testing.expect_value(t, len(fh.base_fee_per_gas), 6)
		fee_history_destroy(&fh)
	}
	// Requested block count is a result ceiling; truncation is allowed.
	_, too_many := fee_history(&c, 4, .Latest, []f64{20, 30})
	testing.expect(t, too_many == Decode_Error.Invalid_Quantity)
	// Reward width must match requested percentiles when rows are present.
	_, bad_width := fee_history(&c, 5, .Latest, []f64{20})
	testing.expect(t, bad_width == Decode_Error.Invalid_Quantity)

	// Request validation rejects zero block count and nonfinite, out-of-range,
	// duplicate or unsorted percentiles before assigning a request id or RPC.
	req_c := client_init(Mock_Transport{entries = entries[:]})
	defer client_destroy(&req_c)
	testing.expect_value(t, req_c.next_id, u64(1))
	zero_blocks, zerr := fee_history(&req_c, 0, .Latest, nil)
	testing.expect(t, zerr == Decode_Error.Invalid_Quantity)
	testing.expect_value(t, zero_blocks.oldest_block, u64(0))
	bad_lists := [][]f64{
		{-1},
		{100.001},
		{math.nan_f64()},
		{math.inf_f64(1)},
		{math.inf_f64(-1)},
		{50, 50},
		{60, 50},
	}
	for bad in bad_lists {
		_, perr := fee_history(&req_c, 1, .Latest, bad)
		testing.expect(t, perr == Decode_Error.Invalid_Quantity)
	}
	testing.expect_value(t, req_c.next_id, u64(1))
	ok_c := client_init(Mock_Transport{entries = entries[:]})
	defer client_destroy(&ok_c)
	ok_fh, ok_err := fee_history(&ok_c, 5, .Latest, []f64{0, 100})
	testing.expect(t, ok_err == nil)
	if ok_err == nil {
		fee_history_destroy(&ok_fh)
	}
}
