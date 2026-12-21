#+build js
package main

import "base:runtime"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import browser "onaz:chain/evm/rpc/browser"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

foreign import nft_test_lib "evm_nft_test"
foreign nft_test_lib {
	nft_test_report :: proc "contextless" (
		case_id: i32,
		status: i32,
		error_tag: i32,
		value_ptr: rawptr,
		value_len: i32,
	) ---
}

TEST_TOKEN721_HEX :: "0x7171717171717171717171717171717171717171"
TEST_TOKEN1155_HEX :: "0x2222222222222222222222222222222222222222"
TEST_OWNER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
TEST_OPERATOR_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
TEST_URL :: "http://nft.test/rpc"

STATUS_OK :: i32(0)
STATUS_BEGIN_ERR :: i32(10)
STATUS_EVENT_ERR :: i32(11)
STATUS_DECODE_ERR :: i32(12)

KIND_ERC721_OWNER :: i32(1)
KIND_ERC721_BALANCE :: i32(2)
KIND_ERC721_GET_APPROVED :: i32(3)
KIND_ERC721_APPROVAL :: i32(4)
KIND_ERC1155_BALANCE :: i32(5)
KIND_ERC1155_APPROVAL :: i32(6)

Test_State :: struct {
	allocator:    runtime.Allocator,
	fetch:        browser.Fetch_Adapter,
	provider:     browser.Provider_Adapter,
	initialized:  bool,
	pending_id:   u64,
	current_case: i32,
	current_kind: i32,
	token721:     types.Address,
	token1155:    types.Address,
	owner:        types.Address,
	operator:     types.Address,
}

test_state: Test_State

nft_test_decode_error_tag :: proc(e: rpc.Decode_Error) -> i32 {
	switch e {
	case .None:
		return 0
	case .Wrong_Type:
		return 30
	case .Invalid_Hex:
		return 31
	case .Invalid_Json:
		return 32
	case .Invalid_Envelope:
		return 33
	case .Missing_Result:
		return 34
	case .Missing_Error:
		return 35
	case .Invalid_Id:
		return 36
	case .Invalid_Quantity:
		return 37
	case .Invalid_Address:
		return 38
	case .Invalid_Hash:
		return 39
	case .Overflow:
		return 41
	case .Missing_Field:
		return 42
	case .Allocation_Failed:
		return 43
	}
	return 49
}

nft_test_error_tag :: proc(err: client.Error) -> i32 {
	if err == nil {
		return 0
	}
	if ae, ok := err.(abi.Error); ok {
		switch ae {
		case .None:
			return 0
		case .Invalid_Padding:
			return 10
		case .Invalid_Bool:
			return 11
		case .Invalid_Length:
			return 12
		case .Input_Too_Short:
			return 13
		case .Out_Of_Range:
			return 14
		case .Buffer_Too_Small:
			return 15
		case .Invalid_Type, .Invalid_Signature, .Type_Mismatch, .Selector_Mismatch,
			.Invalid_Offset, .Invalid_Json, .Topic_Count_Mismatch, .Max_Depth_Exceeded,
			.Alloc_Failed:
			return 19
		}
		return 19
	}
	if te, ok := err.(types.Error); ok {
		switch te {
		case .None:
			return 0
		case .Invalid_Length:
			return 20
		case .Invalid_Hex:
			return 21
		case .Invalid_Checksum, .Invalid_Decimal, .Overflow, .Underflow,
			.Divide_By_Zero, .Invalid_Signature, .High_S, .Invalid_V,
			.Buffer_Too_Small:
			return 29
		}
		return 29
	}
	if de, ok := err.(rpc.Decode_Error); ok {
		return nft_test_decode_error_tag(de)
	}
	if ce, ok := err.(client.Client_Error); ok {
		if ce == .Invalid_Params {
			return 40
		}
		return 49
	}
	return 99
}

nft_test_rpc_error_tag :: proc(err: rpc.Error) -> i32 {
	if err == nil {
		return 0
	}
	if de, ok := err.(rpc.Decode_Error); ok {
		return nft_test_decode_error_tag(de)
	}
	if _, ok := err.(rpc.Rpc_Error); ok {
		return 50
	}
	if _, ok := err.(rpc.Transport_Error); ok {
		return 60
	}
	return 59
}

nft_test_report_client_error :: proc(case_id, status: i32, err: client.Error) {
	owned := err
	tag := nft_test_error_tag(owned)
	client.error_destroy(&owned, test_state.allocator)
	nft_test_report(case_id, status, tag, nil, 0)
}

nft_test_decode_and_report :: proc(case_id, kind: i32, result: string) {
	switch kind {
	case KIND_ERC721_OWNER:
		value, err := client.async_erc721_owner_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&value[0]), 20)
	case KIND_ERC721_BALANCE:
		value, err := client.async_erc721_balance_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		bytes := types.u256_to_be_bytes(value)
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&bytes[0]), 32)
	case KIND_ERC721_GET_APPROVED:
		value, err := client.async_erc721_get_approved_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&value[0]), 20)
	case KIND_ERC721_APPROVAL:
		value, err := client.async_erc721_is_approved_for_all_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		byte := u8(1) if value else u8(0)
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&byte), 1)
	case KIND_ERC1155_BALANCE:
		value, err := client.async_erc1155_balance_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		bytes := types.u256_to_be_bytes(value)
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&bytes[0]), 32)
	case KIND_ERC1155_APPROVAL:
		value, err := client.async_erc1155_is_approved_for_all_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		byte := u8(1) if value else u8(0)
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&byte), 1)
	case:
		nft_test_report(case_id, STATUS_DECODE_ERR, 99, nil, 0)
	}
}

nft_test_adapter_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	state := (^Test_State)(user)
	if state.pending_id == 0 || event.id != state.pending_id {
		nft_test_report(-1, STATUS_EVENT_ERR, 90, nil, 0)
		return
	}
	state.pending_id = 0
	case_id := state.current_case
	kind := state.current_kind
	state.current_case = 0
	if event.err != nil {
		nft_test_report(case_id, STATUS_EVENT_ERR, nft_test_rpc_error_tag(event.err), nil, 0)
		return
	}
	nft_test_decode_and_report(case_id, kind, event.result)
}

nft_test_begin :: proc(
	case_id: i32,
	kind: i32,
	use_fetch: bool,
	req: client.Async_Read_Request,
) -> i32 {
	if test_state.pending_id != 0 || !test_state.initialized {
		return -2
	}
	test_state.current_case = case_id
	test_state.current_kind = kind
	if use_fetch {
		id, berr := browser.fetch_adapter_begin_builder(
			&test_state.fetch, req.method, req.user, req.build,
		)
		if berr != nil {
			nft_test_report(case_id, STATUS_BEGIN_ERR, nft_test_rpc_error_tag(berr), nil, 0)
			rpc.error_destroy(&berr, test_state.allocator)
			test_state.current_case = 0
			return 1
		}
		test_state.pending_id = id
		return 0
	}
	id, berr := browser.provider_adapter_begin_builder(
		&test_state.provider, req.method, req.user, req.build,
	)
	if berr != nil {
		nft_test_report(case_id, STATUS_BEGIN_ERR, nft_test_rpc_error_tag(berr), nil, 0)
		rpc.error_destroy(&berr, test_state.allocator)
		test_state.current_case = 0
		return 1
	}
	test_state.pending_id = id
	return 0
}

@(export, link_name="nft_test_init")
nft_test_init :: proc() -> i32 {
	if test_state.initialized {
		return -1
	}
	test_state.allocator = context.allocator
	token721, e1 := types.address_from_hex(TEST_TOKEN721_HEX)
	token1155, e2 := types.address_from_hex(TEST_TOKEN1155_HEX)
	owner, e3 := types.address_from_hex(TEST_OWNER_HEX)
	operator, e4 := types.address_from_hex(TEST_OPERATOR_HEX)
	if e1 != .None || e2 != .None || e3 != .None || e4 != .None {
		return 2
	}
	test_state.token721 = token721
	test_state.token1155 = token1155
	test_state.owner = owner
	test_state.operator = operator
	options := browser.Adapter_Options{
		capacity = 4,
		user     = &test_state,
		on_event = nft_test_adapter_event,
	}
	fetch, ferr := browser.fetch_adapter_init(TEST_URL, options, test_state.allocator)
	if ferr != nil {
		rpc.error_destroy(&ferr, test_state.allocator)
		return 3
	}
	test_state.fetch = fetch
	provider, perr := browser.provider_adapter_init(options, test_state.allocator)
	if perr != nil {
		browser.fetch_adapter_destroy(&test_state.fetch)
		test_state.fetch = {}
		rpc.error_destroy(&perr, test_state.allocator)
		return 4
	}
	test_state.provider = provider
	test_state.initialized = true
	return 0
}

@(export, link_name="nft_test_start")
nft_test_start :: proc(case_id: i32) -> i32 {
	if !test_state.initialized || test_state.pending_id != 0 {
		return -2
	}
	use_fetch := (case_id & 1) == 1
	switch case_id {
	case 1, 2, 13:
		q := client.Async_ERC721_Owner_Query{
			token    = test_state.token721,
			token_id = types.u256_from_u64(42),
		}
		return nft_test_begin(
			case_id, KIND_ERC721_OWNER, use_fetch, client.async_erc721_owner_request(&q),
		)
	case 3, 4, 14:
		q := client.Async_ERC721_Balance_Query{
			token = test_state.token721,
			owner = test_state.owner,
			block = rpc.Block_Tag(u64(42)),
		}
		return nft_test_begin(
			case_id, KIND_ERC721_BALANCE, use_fetch, client.async_erc721_balance_request(&q),
		)
	case 5, 6, 15:
		q := client.Async_ERC721_Get_Approved_Query{
			token    = test_state.token721,
			token_id = types.u256_from_u64(42),
			block    = rpc.Block_Tag_Name.Pending,
		}
		return nft_test_begin(
			case_id,
			KIND_ERC721_GET_APPROVED,
			use_fetch,
			client.async_erc721_get_approved_request(&q),
		)
	case 7, 8, 16:
		q := client.Async_ERC721_Is_Approved_For_All_Query{
			token    = test_state.token721,
			owner    = test_state.owner,
			operator = test_state.operator,
		}
		return nft_test_begin(
			case_id,
			KIND_ERC721_APPROVAL,
			use_fetch,
			client.async_erc721_is_approved_for_all_request(&q),
		)
	case 9, 10, 17:
		q := client.Async_ERC1155_Balance_Query{
			token = test_state.token1155,
			owner = test_state.owner,
			id    = types.u256_from_u64(7),
			block = rpc.Block_Tag_Name.Pending,
		}
		return nft_test_begin(
			case_id, KIND_ERC1155_BALANCE, use_fetch, client.async_erc1155_balance_request(&q),
		)
	case 11, 12, 18:
		q := client.Async_ERC1155_Is_Approved_For_All_Query{
			token    = test_state.token1155,
			owner    = test_state.owner,
			operator = test_state.operator,
			block    = rpc.Block_Tag_Name.Latest,
		}
		return nft_test_begin(
			case_id,
			KIND_ERC1155_APPROVAL,
			use_fetch,
			client.async_erc1155_is_approved_for_all_request(&q),
		)
	case:
		return -3
	}
}

@(export, link_name="nft_test_pending")
nft_test_pending :: proc() -> i32 {
	return 1 if test_state.pending_id != 0 else 0
}

@(export, link_name="nft_test_destroy")
nft_test_destroy :: proc() {
	if !test_state.initialized {
		return
	}
	browser.provider_adapter_destroy(&test_state.provider)
	browser.fetch_adapter_destroy(&test_state.fetch)
	test_state.provider = {}
	test_state.fetch = {}
	test_state.initialized = false
	test_state.pending_id = 0
	test_state.current_case = 0
	test_state.current_kind = 0
}

main :: proc() {}
