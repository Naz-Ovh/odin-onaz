package client

import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(test)
test_fill_tx_estimate_infers_signer_and_sends_lists :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	key := must_hash("0x1111111111111111111111111111111111111111111111111111111111111111")
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_estimateGas",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x5208"}`,
		},
	}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport), s)
	defer client_destroy(&c)

	req := Tx_Request{
		to                       = to,
		value                    = types.u256_from_u64(1),
		data                     = []u8{0xde, 0xad, 0xbe, 0xef},
		nonce                    = u64(9),
		chain_id                 = u64(1),
		max_fee_per_gas          = types.u256_from_u64(200),
		max_priority_fee_per_gas = types.u256_from_u64(5),
		access_list              = []tx.Access_List_Item{{address = to, storage_keys = []types.Hash{key}}},
		authorization_list       = []tx.Signed_Authorization{
			{
				auth      = tx.Authorization{chain_id = types.u256_from_u64(1), address = to, nonce = 3},
				signature = types.Signature{r = types.u256_from_u64(0xaa), s = types.u256_from_u64(0xbb), y_parity = 1},
			},
		},
	}
	filled, err := fill_tx(&c, req, context.allocator)
	testing.expect(t, err == nil)
	if err == nil {
		defer tx.tx_destroy(&filled, context.allocator)
		e7702, ok := filled.(tx.Eip7702_Tx)
		testing.expect(t, ok)
		if ok {
			testing.expect_value(t, e7702.gas_limit, u64(21000))
			testing.expect_value(t, len(e7702.authorization_list), 1)
			testing.expect_value(t, len(e7702.access_list), 1)
		}
	}
	got := string(rec.last_request)
	testing.expect(t, strings.contains(got, `"from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"`))
	testing.expect(t, strings.contains(got, `"accessList":[{"address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","storageKeys":["0x1111111111111111111111111111111111111111111111111111111111111111"]}]`))
	testing.expect(t, strings.contains(got, `"authorizationList":[{"chainId":"0x1","address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","nonce":"0x3","yParity":"0x1","r":"0xaa","s":"0xbb"}]`))
}

@(test)
test_fill_tx_estimate_error_still_serializes_and_cleans_up :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	key := must_hash("0x1111111111111111111111111111111111111111111111111111111111111111")
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_estimateGas",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"execution reverted"}}`,
		},
	}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport), s)
	defer client_destroy(&c)

	req := Tx_Request{
		to                       = to,
		value                    = types.u256_from_u64(1),
		data                     = []u8{0xde, 0xad, 0xbe, 0xef},
		nonce                    = u64(9),
		chain_id                 = u64(1),
		max_fee_per_gas          = types.u256_from_u64(200),
		max_priority_fee_per_gas = types.u256_from_u64(5),
		access_list              = []tx.Access_List_Item{{address = to, storage_keys = []types.Hash{key}}},
		authorization_list       = []tx.Signed_Authorization{
			{
				auth      = tx.Authorization{chain_id = types.u256_from_u64(1), address = to, nonce = 3},
				signature = types.Signature{r = types.u256_from_u64(0xaa), s = types.u256_from_u64(0xbb), y_parity = 1},
			},
		},
	}
	// The tracking allocator in the test harness reports a leak if the
	// converted access/authorization slices survive this error return.
	_, err := fill_tx(&c, req, context.allocator)
	testing.expect(t, err != nil)
	if err != nil {
		error_destroy(&err, context.allocator)
	}
	got := string(rec.last_request)
	testing.expect(t, strings.contains(got, `"from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"`))
	testing.expect(t, strings.contains(got, `"accessList":[{`))
	testing.expect(t, strings.contains(got, `"authorizationList":[{`))
}
