package evm_rpc

import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(test)
test_call_object_authorization_list_canonical :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	request_begin(&b, 1, "eth_estimateGas")
	key := test_hash("0x1111111111111111111111111111111111111111111111111111111111111111")
	auths := []Authorization_List_Entry{
		{
			chain_id = types.u256_from_u64(1),
			address  = test_addr(ANVIL_TO_HEX),
			nonce    = 3,
			y_parity = 1,
			r        = types.u256_from_u64(0xaa),
			s        = types.u256_from_u64(0xbb),
		},
	}
	access := []Access_List_Entry{{address = test_addr(ANVIL_TO_HEX), storage_keys = []types.Hash{key}}}
	call := Call_Request{
		from               = test_addr(ANVIL_FROM_HEX),
		to                 = test_addr(ANVIL_TO_HEX),
		access_list        = access,
		authorization_list = auths,
	}
	param_call_object(&b, call)
	request_end(&b)
	want := "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_estimateGas\",\"params\":[{\"from\":\"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266\",\"to\":\"0x70997970c51812dc3a010c7d01b50e0d17dc79c8\",\"accessList\":[{\"address\":\"0x70997970c51812dc3a010c7d01b50e0d17dc79c8\",\"storageKeys\":[\"0x1111111111111111111111111111111111111111111111111111111111111111\"]}],\"authorizationList\":[{\"chainId\":\"0x1\",\"address\":\"0x70997970c51812dc3a010c7d01b50e0d17dc79c8\",\"nonce\":\"0x3\",\"yParity\":\"0x1\",\"r\":\"0xaa\",\"s\":\"0xbb\"}]}]}"
	testing.expect_value(t, strings.to_string(b), want)
}

@(test)
test_call_object_authorization_list_absent_and_empty :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	request_begin(&b, 2, "eth_call")
	param_call_object(&b, Call_Request{to = test_addr(ANVIL_TO_HEX)})
	request_end(&b)
	got := strings.to_string(b)
	testing.expect(t, !strings.contains(got, "authorizationList"))
	testing.expect_value(t, got, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"eth_call\",\"params\":[{\"to\":\"0x70997970c51812dc3a010c7d01b50e0d17dc79c8\"}]}")

	b2 := strings.builder_make()
	defer strings.builder_destroy(&b2)
	request_begin(&b2, 3, "eth_estimateGas")
	param_call_object(&b2, Call_Request{authorization_list = []Authorization_List_Entry{}})
	request_end(&b2)
	testing.expect_value(t, strings.to_string(b2), "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"eth_estimateGas\",\"params\":[{\"authorizationList\":[]}]}")
}
