// Byte compatibility checks for EVM request param writers against legacy code.
package evm_rpc

import "core:strings"
import "core:testing"
import "onaz:net/jsonrpc"
import types "onaz:chain/evm/types"

@(private)
compat_builder_reset :: proc(ob, nb: ^strings.Builder) {
	strings.builder_reset(ob)
	strings.builder_reset(nb)
}

@(private)
compat_finish :: proc(t: ^testing.T, ob, nb: ^strings.Builder) {
	jsonrpc.request_end(ob)
	request_end(nb)
	testing.expect_value(t, strings.to_string(nb^), strings.to_string(ob^))
}


@(test)
test_evm_quantities_match_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	u64s := []u64{0, 1, 15, 16, 255, 256, max(u64), 0x123456789abcdef0}
	for v in u64s {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_quantity_u64(&ob, v)
		param_quantity_u64(&nb, v)
		legacy_quantity_u64(&ob, 0)
		param_quantity_u64(&nb, 0)
		compat_finish(t, &ob, &nb)
	}
	be: [32]u8
	for i in 0 ..< 32 {
		be[i] = u8(i * 11 + 1)
	}
	u256s := []types.U256{
		types.u256_from_u64(0),
		types.u256_from_u64(1),
		types.u256_from_u64(15),
		types.u256_from_u64(16),
		types.u256_from_u64(max(u64)),
		types.u256_from_be_bytes(be),
		types.U256_MAX,
	}
	for v in u256s {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_quantity_u256(&ob, v)
		param_quantity_u256(&nb, v)
		compat_finish(t, &ob, &nb)
	}
}

@(test)
test_evm_address_hash_bytes_match_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	addr0: types.Address
	addr1: types.Address
	for i in 0 ..< 20 {
		addr1[i] = u8(i * 13 + 7)
	}
	addrs := [2]types.Address{addr0, addr1}
	for addr in addrs {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_address(&ob, addr)
		param_address(&nb, addr)
		compat_finish(t, &ob, &nb)
	}
	h0: types.Hash
	h1: types.Hash
	for i in 0 ..< 32 {
		h1[i] = u8(i * 17 + 3)
	}
	hashes := [2]types.Hash{h0, h1}
	for h in hashes {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_hash(&ob, h)
		param_hash(&nb, h)
		compat_finish(t, &ob, &nb)
	}
	small := [4]u8{0, 1, 0xab, 0xff}
	medium: [68]u8
	for i in 0 ..< 68 {
		medium[i] = u8(i * 7 + 5)
	}
	large: [513]u8
	for i in 0 ..< 513 {
		large[i] = u8(i * 29 + 11)
	}
	datas := [][]u8{nil, small[:], medium[:], large[:]}
	for data in datas {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_bytes(&ob, data)
		param_bytes(&nb, data)
		compat_finish(t, &ob, &nb)
	}
}

@(test)
test_evm_block_tags_match_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	tags := []Block_Tag{
		u64(0),
		u64(1),
		u64(123),
		max(u64),
		Block_Tag_Name.Latest,
		Block_Tag_Name.Pending,
		Block_Tag_Name.Safe,
		Block_Tag_Name.Finalized,
		Block_Tag_Name.Earliest,
	}
	for tag in tags {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_block_tag(&ob, tag)
		param_block_tag(&nb, tag)
		legacy_block_tag(&ob, Block_Tag_Name.Latest)
		param_block_tag(&nb, Block_Tag_Name.Latest)
		compat_finish(t, &ob, &nb)
	}
}

@(test)
test_evm_call_object_matches_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	addr: types.Address
	for i in 0 ..< 20 {
		addr[i] = u8(i * 5 + 1)
	}
	h: types.Hash
	for i in 0 ..< 32 {
		h[i] = u8(i * 9 + 2)
	}
	data: [68]u8
	for i in 0 ..< 68 {
		data[i] = u8(i + 3)
	}
	access := []Access_List_Entry{
		{address = addr, storage_keys = []types.Hash{h}},
		{address = addr, storage_keys = []types.Hash{}},
	}
	auth := []Authorization_List_Entry{
		{
			chain_id = types.u256_from_u64(1),
			address = addr,
			nonce = 42,
			y_parity = 1,
			r = types.U256_MAX,
			s = types.u256_from_u64(7),
		},
	}
	calls := []Call_Request{
		{},
		{to = addr},
		{from = addr, to = addr, data = data[:]},
		{
			from = addr,
			to = addr,
			gas = max(u64),
			gas_price = types.u256_from_u64(100),
			max_fee_per_gas = types.U256_MAX,
			max_priority_fee_per_gas = types.u256_from_u64(2),
			value = types.u256_from_u64(0),
			data = data[:],
			nonce = 9,
			chain_id = 1,
			access_list = access,
			authorization_list = auth,
		},
	}
	for call in calls {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_call_object(&ob, call)
		param_call_object(&nb, call)
		compat_finish(t, &ob, &nb)
	}
}

@(test)
test_evm_log_filter_and_percentiles_match_legacy :: proc(t: ^testing.T) {
	ob := strings.builder_make()
	nb := strings.builder_make()
	defer strings.builder_destroy(&ob)
	defer strings.builder_destroy(&nb)
	addr: types.Address
	for i in 0 ..< 20 {
		addr[i] = u8(i * 3 + 9)
	}
	h: types.Hash
	for i in 0 ..< 32 {
		h[i] = u8(i * 7 + 4)
	}
	filters := []Log_Filter{
		{},
		{from_block = Block_Tag(u64(100))},
		{
			from_block = Block_Tag_Name.Earliest,
			to_block = Block_Tag_Name.Latest,
			block_hash = h,
			address = addr,
			topics = []Maybe(types.Hash){h, nil, types.Hash{}},
		},
	}
	for filter in filters {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_log_filter(&ob, filter)
		param_log_filter(&nb, filter)
		compat_finish(t, &ob, &nb)
	}
	percentile_sets := [][]f64{
		nil,
		{0, 100},
		{25, 50, 75, 99.9, 1e-9, 1000000},
	}
	for ps in percentile_sets {
		compat_builder_reset(&ob, &nb)
		jsonrpc.request_begin(&ob, 1, "m")
		request_begin(&nb, 1, "m")
		legacy_percentiles(&ob, ps)
		param_percentiles(&nb, ps)
		compat_finish(t, &ob, &nb)
	}
	compat_builder_reset(&ob, &nb)
	jsonrpc.request_begin(&ob, 1, "m")
	request_begin(&nb, 1, "m")
	legacy_null(&ob)
	legacy_bool(&ob, true)
	legacy_raw(&ob, `{"a":1}`)
	legacy_param_string(&ob, "x")
	param_null(&nb)
	param_bool(&nb, true)
	param_raw(&nb, `{"a":1}`)
	param_string(&nb, "x")
	compat_finish(t, &ob, &nb)
}
