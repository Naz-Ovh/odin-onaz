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

TEST_TOKEN20_HEX :: "0x3333333333333333333333333333333333333333"
TEST_TOKEN721_HEX :: "0x7171717171717171717171717171717171717171"
TEST_TOKEN1155_HEX :: "0x2222222222222222222222222222222222222222"
TEST_OWNER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
TEST_OPERATOR_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
TEST_URL :: "http://nft.test/rpc"

BATCH_MAX :: 4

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
KIND_ERC1155_BATCH :: i32(7)
KIND_METADATA_NAME :: i32(8)
KIND_METADATA_SYMBOL :: i32(9)
KIND_METADATA_DECIMALS :: i32(10)
KIND_METADATA_TOTAL_SUPPLY :: i32(11)
KIND_METADATA_TOKEN_URI :: i32(12)
KIND_METADATA_URI :: i32(13)
KIND_PERMIT_NONCES :: i32(14)
KIND_PERMIT_DOMAIN :: i32(15)

Test_State :: struct {
	allocator:      runtime.Allocator,
	fetch:          browser.Fetch_Adapter,
	provider:       browser.Provider_Adapter,
	initialized:    bool,
	pending_id:     u64,
	current_case:   i32,
	current_kind:   i32,
	token20:        types.Address,
	token721:       types.Address,
	token1155:      types.Address,
	owner:          types.Address,
	operator:       types.Address,
	batch_accounts: [BATCH_MAX]types.Address,
	batch_ids:      [BATCH_MAX]types.U256,
	batch_count:    int,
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
		case .Invalid_Offset:
			return 16
		case .Invalid_Type, .Invalid_Signature, .Type_Mismatch, .Selector_Mismatch,
			.Invalid_Json, .Topic_Count_Mismatch, .Max_Depth_Exceeded, .Alloc_Failed:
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
		case .Overflow:
			return 22
		case .Invalid_Checksum, .Invalid_Decimal, .Underflow, .Divide_By_Zero,
			.Invalid_Signature, .High_S, .Invalid_V, .Buffer_Too_Small:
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

nft_test_report_owned_string :: proc(case_id: i32, value: string) {
	ptr: rawptr
	if len(value) > 0 {
		ptr = rawptr(raw_data(value))
	}
	nft_test_report(case_id, STATUS_OK, 0, ptr, i32(len(value)))
	if len(value) > 0 {
		delete(value, test_state.allocator)
	}
}

nft_test_decode_batch :: proc(case_id: i32, result: string) {
	q := client.Async_ERC1155_Balance_Of_Batch_Query{
		token    = test_state.token1155,
		accounts = test_state.batch_accounts[:test_state.batch_count],
		ids      = test_state.batch_ids[:test_state.batch_count],
		block    = rpc.Block_Tag_Name.Pending,
	}
	dst: [BATCH_MAX]types.U256
	values, err := client.async_erc1155_balance_of_batch_result(
		&q, result, dst[:test_state.batch_count], test_state.allocator,
	)
	if err != nil {
		nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
		return
	}
	scratch: [BATCH_MAX * 32]u8
	for value, i in values {
		bytes := types.u256_to_be_bytes(value)
		copy(scratch[i * 32:(i + 1) * 32], bytes[:])
	}
	ptr: rawptr
	if len(values) > 0 {
		ptr = rawptr(&scratch[0])
	}
	nft_test_report(case_id, STATUS_OK, 0, ptr, i32(len(values) * 32))
}

nft_test_decode_metadata :: proc(case_id, kind: i32, result: string) {
	switch kind {
	case KIND_METADATA_NAME:
		value, err := client.async_erc20_name_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		nft_test_report_owned_string(case_id, value)
	case KIND_METADATA_SYMBOL:
		value, err := client.async_erc20_symbol_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		nft_test_report_owned_string(case_id, value)
	case KIND_METADATA_DECIMALS:
		value, err := client.async_erc20_decimals_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		byte := value
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&byte), 1)
	case KIND_METADATA_TOTAL_SUPPLY:
		value, err := client.async_erc20_total_supply_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		bytes := types.u256_to_be_bytes(value)
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&bytes[0]), 32)
	case KIND_METADATA_TOKEN_URI:
		value, err := client.async_erc721_token_uri_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		nft_test_report_owned_string(case_id, value)
	case KIND_METADATA_URI:
		value, err := client.async_erc1155_uri_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		nft_test_report_owned_string(case_id, value)
	case:
		nft_test_report(case_id, STATUS_DECODE_ERR, 99, nil, 0)
	}
}

nft_test_decode_permit :: proc(case_id, kind: i32, result: string) {
	switch kind {
	case KIND_PERMIT_NONCES:
		value, err := client.async_erc20_permit_nonces_result(result, test_state.allocator)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		bytes := types.u256_to_be_bytes(value)
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&bytes[0]), 32)
	case KIND_PERMIT_DOMAIN:
		value, err := client.async_erc20_permit_domain_separator_result(
			result, test_state.allocator,
		)
		if err != nil {
			nft_test_report_client_error(case_id, STATUS_DECODE_ERR, err)
			return
		}
		nft_test_report(case_id, STATUS_OK, 0, rawptr(&value[0]), 32)
	case:
		nft_test_report(case_id, STATUS_DECODE_ERR, 99, nil, 0)
	}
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
	case KIND_ERC1155_BATCH:
		nft_test_decode_batch(case_id, result)
	case KIND_METADATA_NAME, KIND_METADATA_SYMBOL, KIND_METADATA_DECIMALS,
		KIND_METADATA_TOTAL_SUPPLY, KIND_METADATA_TOKEN_URI, KIND_METADATA_URI:
		nft_test_decode_metadata(case_id, kind, result)
	case KIND_PERMIT_NONCES, KIND_PERMIT_DOMAIN:
		nft_test_decode_permit(case_id, kind, result)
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
	token20, e0 := types.address_from_hex(TEST_TOKEN20_HEX)
	token721, e1 := types.address_from_hex(TEST_TOKEN721_HEX)
	token1155, e2 := types.address_from_hex(TEST_TOKEN1155_HEX)
	owner, e3 := types.address_from_hex(TEST_OWNER_HEX)
	operator, e4 := types.address_from_hex(TEST_OPERATOR_HEX)
	if e0 != .None || e1 != .None || e2 != .None || e3 != .None || e4 != .None {
		return 2
	}
	test_state.token20 = token20
	test_state.token721 = token721
	test_state.token1155 = token1155
	test_state.owner = owner
	test_state.operator = operator
	test_state.batch_accounts[0] = owner
	test_state.batch_accounts[1] = operator
	test_state.batch_ids[0] = types.u256_from_u64(7)
	test_state.batch_ids[1] = types.u256_from_u64(42)
	test_state.batch_count = 2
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

nft_test_start_nft :: proc(case_id: i32, use_fetch: bool) -> i32 {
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

nft_test_start_batch :: proc(case_id: i32, use_fetch: bool) -> i32 {
	if case_id < 19 || case_id > 23 {
		return -3
	}
	q := client.Async_ERC1155_Balance_Of_Batch_Query{
		token    = test_state.token1155,
		accounts = test_state.batch_accounts[:test_state.batch_count],
		ids      = test_state.batch_ids[:test_state.batch_count],
		block    = rpc.Block_Tag_Name.Pending,
	}
	return nft_test_begin(
		case_id,
		KIND_ERC1155_BATCH,
		use_fetch,
		client.async_erc1155_balance_of_batch_request(&q),
	)
}

nft_test_start_metadata :: proc(case_id: i32, use_fetch: bool) -> i32 {
	switch case_id {
	case 25, 26, 37, 38:
		q := client.Async_ERC20_Metadata_Query{token = test_state.token20}
		return nft_test_begin(
			case_id,
			KIND_METADATA_NAME,
			use_fetch,
			client.async_erc20_name_request(&q),
		)
	case 27, 28:
		q := client.Async_ERC20_Metadata_Query{
			token = test_state.token20, block = rpc.Block_Tag_Name.Pending,
		}
		return nft_test_begin(
			case_id,
			KIND_METADATA_SYMBOL,
			use_fetch,
			client.async_erc20_symbol_request(&q),
		)
	case 29, 30, 40:
		q := client.Async_ERC20_Metadata_Query{
			token = test_state.token20, block = rpc.Block_Tag(u64(42)),
		}
		return nft_test_begin(
			case_id,
			KIND_METADATA_DECIMALS,
			use_fetch,
			client.async_erc20_decimals_request(&q),
		)
	case 31, 32, 41:
		q := client.Async_ERC20_Metadata_Query{token = test_state.token20}
		return nft_test_begin(
			case_id,
			KIND_METADATA_TOTAL_SUPPLY,
			use_fetch,
			client.async_erc20_total_supply_request(&q),
		)
	case 33, 34, 39:
		q := client.Async_ERC721_Token_URI_Query{
			token    = test_state.token721,
			token_id = types.u256_from_u64(42),
			block    = rpc.Block_Tag_Name.Pending,
		}
		return nft_test_begin(
			case_id,
			KIND_METADATA_TOKEN_URI,
			use_fetch,
			client.async_erc721_token_uri_request(&q),
		)
	case 35, 36, 42:
		q := client.Async_ERC1155_URI_Query{
			token = test_state.token1155,
			id    = types.u256_from_u64(7),
		}
		return nft_test_begin(
			case_id,
			KIND_METADATA_URI,
			use_fetch,
			client.async_erc1155_uri_request(&q),
		)
	case:
		return -3
	}
}

nft_test_start_permit :: proc(case_id: i32, use_fetch: bool) -> i32 {
	switch case_id {
	case 43, 44, 47, 49:
		q := client.Async_ERC20_Permit_Nonces_Query{
			contract = test_state.token20,
			owner    = test_state.owner,
			block    = rpc.Block_Tag(u64(7)),
		}
		return nft_test_begin(
			case_id,
			KIND_PERMIT_NONCES,
			use_fetch,
			client.async_erc20_permit_nonces_request(&q),
		)
	case 45, 46, 48, 50:
		q := client.Async_ERC20_Permit_Domain_Separator_Query{
			contract = test_state.token20,
			block    = rpc.Block_Tag_Name.Pending,
		}
		return nft_test_begin(
			case_id,
			KIND_PERMIT_DOMAIN,
			use_fetch,
			client.async_erc20_permit_domain_separator_request(&q),
		)
	case:
		return -3
	}
}

@(export, link_name="nft_test_start")
nft_test_start :: proc(case_id: i32) -> i32 {
	if !test_state.initialized || test_state.pending_id != 0 {
		return -2
	}
	use_fetch := (case_id & 1) == 1
	if case_id >= 1 && case_id <= 18 {
		return nft_test_start_nft(case_id, use_fetch)
	}
	if case_id >= 19 && case_id <= 23 {
		return nft_test_start_batch(case_id, use_fetch)
	}
	if case_id >= 25 && case_id <= 42 {
		return nft_test_start_metadata(case_id, use_fetch)
	}
	if case_id >= 43 && case_id <= 50 {
		return nft_test_start_permit(case_id, use_fetch)
	}
	return -3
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
