package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private)
async_fh_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
async_fh_test_decode :: proc(
	t: ^testing.T,
	raw: string,
	want_ok: bool,
	want_err := rpc.Decode_Error.None,
) -> Fee_Probe {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	probe, err := async_tx_decode_fee_probe(raw, alloc)
	if want_ok {
		testing.expect(t, err == nil)
	} else {
		testing.expect(t, err != nil)
		if err != nil {
			if de, ok := err.(rpc.Decode_Error); ok {
				testing.expect_value(t, de, want_err)
			} else {
				testing.expect(t, false)
			}
		}
	}
	async_fh_test_track_clean(t, &track)
	return probe
}

@(test)
test_async_fee_history_probe_valid_shapes_and_cleanup :: proc(t: ^testing.T) {
	valid := async_fh_test_decode(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x60","0x64"],"gasUsedRatio":[0.67],"reward":[["0x7"]]}`,
		true)
	testing.expect(t, valid.probed && valid.has_base && valid.has_reward)
	testing.expect(t, types.u256_eq(valid.base, types.u256_from_u64(0x64)))
	testing.expect(t, types.u256_eq(valid.reward, types.u256_from_u64(7)))

	without_reward := async_fh_test_decode(t,
		`{"oldestBlock":"0xfffffffffffffffe","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0]}`,
		true)
	testing.expect(t, without_reward.probed && without_reward.has_base && !without_reward.has_reward)
	null_reward := async_fh_test_decode(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[1],"reward":null}`,
		true)
	testing.expect(t, null_reward.probed && null_reward.has_base && !null_reward.has_reward)
	zero_ratio := async_fh_test_decode(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0]}`,
		true)
	testing.expect(t, zero_ratio.probed && zero_ratio.has_base)

	async_fh_test_decode(t, `not json`, false, .Invalid_Json)
	async_fh_test_decode(t, `[]`, false, .Wrong_Type)
	async_fh_test_decode(t, `{}`, false, .Missing_Field)
	async_fh_test_decode(t,
		`{"baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`,
		false, .Missing_Field)
	async_fh_test_decode(t,
		`{"oldestBlock":"0x1","gasUsedRatio":[0.5]}`,
		false, .Missing_Field)
	async_fh_test_decode(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"]}`,
		false, .Missing_Field)
	async_fh_test_decode(t,
		`{"oldestBlock":"0x1","baseFeePerGas":null,"gasUsedRatio":[0.5]}`,
		false, .Wrong_Type)
	async_fh_test_decode(t,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":null}`,
		false, .Wrong_Type)
	async_fh_test_decode(t,
		`{"oldestBlock":"0x01","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`,
		false, .Invalid_Quantity)
	async_fh_test_decode(t,
		`{"oldestBlock":"0xffffffffffffffff","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`,
		false, .Overflow)
}

@(test)
test_async_fee_history_probe_rejects_malformed_shapes :: proc(t: ^testing.T) {
	Bad_Case :: struct {
		raw:      string,
		want_err: rpc.Decode_Error,
	}
	cases := [?]Bad_Case{
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1"],"gasUsedRatio":[]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1"],"gasUsedRatio":[0.5]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2","0x3"],"gasUsedRatio":[0.5]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2","0x3"],"gasUsedRatio":[0.5,0.5]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2"],"gasUsedRatio":[0.5,0.5]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x01","0x64"],"gasUsedRatio":[0.5]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x01"],"gasUsedRatio":[0.5]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x64",null],"gasUsedRatio":[0.5]}`, .Wrong_Type},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[-0.01]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[1.0001]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[1e400]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":["0.5"]}`, .Wrong_Type},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":"0x1"}`, .Wrong_Type},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[["0x1"],["0x2"]]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":["0x1"]}`, .Wrong_Type},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[[]]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[["0x1","0x2"]]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[["0x01"]]}`, .Invalid_Quantity},
		{`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":[[null]]}`, .Wrong_Type},
	}
	for c in cases {
		async_fh_test_decode(t, c.raw, false, c.want_err)
	}
}

@(test)
test_async_fee_history_probe_malformed_no_approval_and_cleanup :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	req := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		chain_id  = u64(1),
		nonce     = u64(1),
		gas_limit = u64(21000),
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, req, alloc)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id := async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1"],"gasUsedRatio":[0.5]}`)
	testing.expect(t, err != nil)
	async_tx_expect_decode_error(t, err, .Invalid_Quantity)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	_, has_approval := async_tx_approval_view(&s, s.generation)
	testing.expect(t, !has_approval)
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)
	error_destroy(&err, alloc)
	async_fh_test_track_clean(t, &track)
}

@(test)
test_async_fee_history_fallback_malformed_preserves_priority_error :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	req := Tx_Request{
		to              = to,
		value           = types.u256_from_u64(1),
		chain_id        = u64(1),
		nonce           = u64(1),
		gas_limit       = u64(21000),
		max_fee_per_gas = types.u256_from_u64(200),
		kind            = tx.Tx_Type.Eip_1559,
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, req, alloc)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_maxPriorityFeePerGas")
	id := async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_error(t, &h, &c, &s, id, -32010, "priority original", "orig-data")
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2"],"gasUsedRatio":[0.5],"reward":[["0x1","0x2"]]}`)
	testing.expect(t, err != nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	_, has_approval := async_tx_approval_view(&s, s.generation)
	testing.expect(t, !has_approval)
	if rerr, ok := err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32010))
		testing.expect_value(t, rerr.message, "priority original")
		testing.expect_value(t, rerr.data, "orig-data")
	} else {
		testing.expect(t, false)
	}
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)
	error_destroy(&err, alloc)
	async_fh_test_track_clean(t, &track)
}
