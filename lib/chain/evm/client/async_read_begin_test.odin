package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

BALANCE_BEGIN_WIRE :: `{"jsonrpc":"2.0","id":1,"method":"eth_getBalance","params":["` + ANVIL0_HEX + `","latest"]}`
NONCE_BEGIN_WIRE :: `{"jsonrpc":"2.0","id":1,"method":"eth_getTransactionCount","params":["` + ANVIL0_HEX + `","pending"]}`

@(private)
expect_fixed_begin_parity :: proc(t: ^testing.T, addr: types.Address, block: rpc.Block_Tag, nonce: bool) {
	s_old, old_ierr := rpc.async_session_init(2)
	testing.expect(t, old_ierr == nil)
	defer rpc.async_session_destroy(&s_old)
	s_new, new_ierr := rpc.async_session_init(2)
	testing.expect(t, new_ierr == nil)
	defer rpc.async_session_destroy(&s_new)

	old_id: u64
	old_req: []u8
	old_err: Error
	if nonce {
		q := Async_Nonce_Query{addr = addr, block = block}
		old_id, old_req, old_err = async_read_begin(&s_old, async_nonce_request(&q))
	} else {
		q := Async_Balance_Query{addr = addr, block = block}
		old_id, old_req, old_err = async_read_begin(&s_old, async_balance_request(&q))
	}
	testing.expect(t, old_err == nil)

	new_id: u64
	new_req: []u8
	new_err: Error
	if nonce {
		new_id, new_req, new_err = async_nonce_begin(&s_new, addr, block)
	} else {
		new_id, new_req, new_err = async_balance_begin(&s_new, addr, block)
	}
	testing.expect(t, new_err == nil)
	testing.expect_value(t, new_id, old_id)
	testing.expect_value(t, string(new_req), string(old_req))
	testing.expect_value(t, rpc.async_session_len(&s_new), rpc.async_session_len(&s_old))
	async_read_test_delete_bytes(old_req)
	async_read_test_delete_bytes(new_req)
}

@(test)
test_async_read_fixed_begin_default_wire :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)

	s_bal, bal_ierr := rpc.async_session_init(1)
	testing.expect(t, bal_ierr == nil)
	defer rpc.async_session_destroy(&s_bal)
	bal_id, bal_req, bal_err := async_balance_begin(&s_bal, addr)
	testing.expect(t, bal_err == nil && bal_id == 1)
	testing.expect_value(t, string(bal_req), BALANCE_BEGIN_WIRE)
	async_read_test_delete_bytes(bal_req)

	s_nonce, nonce_ierr := rpc.async_session_init(1)
	testing.expect(t, nonce_ierr == nil)
	defer rpc.async_session_destroy(&s_nonce)
	nonce_id, nonce_req, nonce_err := async_nonce_begin(&s_nonce, addr)
	testing.expect(t, nonce_err == nil && nonce_id == 1)
	testing.expect_value(t, string(nonce_req), NONCE_BEGIN_WIRE)
	async_read_test_delete_bytes(nonce_req)
}

@(test)
test_async_read_fixed_begin_wire_parity :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)
	zero_addr: types.Address
	ff_addr: types.Address
	for &b in ff_addr {
		b = 0xff
	}
	addresses := [3]types.Address{addr, zero_addr, ff_addr}

	unset: rpc.Block_Tag
	tags := [10]rpc.Block_Tag{
		rpc.Block_Tag(rpc.Block_Tag_Name.Latest),
		rpc.Block_Tag(rpc.Block_Tag_Name.Pending),
		rpc.Block_Tag(rpc.Block_Tag_Name.Safe),
		rpc.Block_Tag(rpc.Block_Tag_Name.Finalized),
		rpc.Block_Tag(rpc.Block_Tag_Name.Earliest),
		rpc.Block_Tag(u64(0)),
		rpc.Block_Tag(u64(1)),
		rpc.Block_Tag(u64(16)),
		rpc.Block_Tag(max(u64)),
		unset,
	}
	for a in addresses {
		for tag in tags {
			expect_fixed_begin_parity(t, a, tag, false)
			expect_fixed_begin_parity(t, a, tag, true)
		}
	}
}

@(test)
test_async_read_fixed_begin_nil_session :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)

	bal_id, bal_req, bal_err := async_balance_begin(nil, addr)
	testing.expect(t, bal_id == 0 && len(bal_req) == 0)
	testing.expect(t, is_transport_error(bal_err, .Not_Configured))

	nonce_id, nonce_req, nonce_err := async_nonce_begin(nil, addr, rpc.Block_Tag(u64(0)))
	testing.expect(t, nonce_id == 0 && len(nonce_req) == 0)
	testing.expect(t, is_transport_error(nonce_err, .Not_Configured))
}

@(test)
test_async_read_fixed_begin_capacity_and_ids :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)
	s, serr := rpc.async_session_init(1)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)

	id1, req1, err1 := async_balance_begin(&s, addr)
	testing.expect(t, err1 == nil && id1 == 1)
	async_read_test_delete_bytes(req1)

	_, full_req, full_err := async_nonce_begin(&s, addr)
	testing.expect_value(t, len(full_req), 0)
	testing.expect(t, is_transport_error(full_err, .Subscription_Queue_Full))
	testing.expect_value(t, rpc.async_session_len(&s), 1)

	raw, cerr := async_read_complete(&s, id1, `{"jsonrpc":"2.0","id":1,"result":"0x2a"}`)
	testing.expect(t, cerr == nil)
	balance, berr := async_balance_result(raw)
	testing.expect(t, berr == nil)
	testing.expect_value(t, balance, types.u256_from_u64(42))
	async_read_test_delete_string(raw)

	id2, req2, err2 := async_nonce_begin(&s, addr)
	testing.expect(t, err2 == nil && id2 == 2)
	async_read_test_delete_bytes(req2)
}

@(private)
check_fixed_begin_alloc_ceiling :: proc(
	t: ^testing.T,
	addr: types.Address,
	nonce: bool,
	expected_wire: string,
) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	track_alloc := mem.tracking_allocator(&track)

	s, serr := rpc.async_session_init(16, context.allocator)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)
	mem.tracking_allocator_reset(&track)

	iters := 1_000
	sink := 0
	for i in 0 ..< iters {
		// Match the benchmark's synthetic id reset so each request has the
		// fixed id=1 wire length while the session stays reused.
		s.next_id = 1
		id: u64
		req: []u8
		err: Error
		if nonce {
			id, req, err = async_nonce_begin(&s, addr, allocator = track_alloc)
		} else {
			id, req, err = async_balance_begin(&s, addr, allocator = track_alloc)
		}
		testing.expect(t, err == nil)
		if i == 0 {
			testing.expect_value(t, string(req), expected_wire)
		}
		sink += len(req)
		delete(req, track_alloc)
		testing.expect(t, rpc.async_cancel(&s, id))
	}

	testing.expect_value(t, sink, iters * len(expected_wire))
	testing.expect(t, track.total_allocation_count <= i64(iters))
	testing.expect(t, track.total_memory_allocated <= i64(iters * len(expected_wire)))
	testing.expect(t, track.peak_memory_allocated <= i64(len(expected_wire)))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_async_read_fixed_begin_allocation_ceilings :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)
	check_fixed_begin_alloc_ceiling(t, addr, false, BALANCE_BEGIN_WIRE)
	check_fixed_begin_alloc_ceiling(t, addr, true, NONCE_BEGIN_WIRE)
}

@(test)
test_async_read_fixed_begin_oom :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL0_HEX)

	bal_state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	bal_alloc := make_counting_allocator(&bal_state)
	s_bal, bal_ierr := rpc.async_session_init(2, context.allocator)
	testing.expect(t, bal_ierr == nil)
	defer rpc.async_session_destroy(&s_bal)
	bal_id, bal_req, bal_err := async_balance_begin(&s_bal, addr, allocator = bal_alloc)
	testing.expect(t, bal_id == 0 && len(bal_req) == 0)
	testing.expect(t, is_decode_error(bal_err, .Allocation_Failed))
	testing.expect_value(t, rpc.async_session_len(&s_bal), 0)

	nonce_state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	nonce_alloc := make_counting_allocator(&nonce_state)
	s_nonce, nonce_ierr := rpc.async_session_init(2, context.allocator)
	testing.expect(t, nonce_ierr == nil)
	defer rpc.async_session_destroy(&s_nonce)
	nonce_id, nonce_req, nonce_err := async_nonce_begin(&s_nonce, addr, allocator = nonce_alloc)
	testing.expect(t, nonce_id == 0 && len(nonce_req) == 0)
	testing.expect(t, is_decode_error(nonce_err, .Allocation_Failed))
	testing.expect_value(t, rpc.async_session_len(&s_nonce), 0)
}
