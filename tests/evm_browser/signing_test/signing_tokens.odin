#+build js
package main

import client "onaz:chain/evm/client"
import types "onaz:chain/evm/types"

TOKEN20_HEX :: "0x3333333333333333333333333333333333333333"
TOKEN721_HEX :: "0x7171717171717171717171717171717171717171"
TOKEN1155_HEX :: "0x2222222222222222222222222222222222222222"

report_calldata :: proc(case_id: i32, data: []u8, err: client.Error) {
	if err != nil {
		report_error(case_id, 10)
		return
	}
	report_bytes(case_id, 0, data)
	delete(data, context.allocator)
}

report_tx_request :: proc(
	case_id: i32,
	req: ^client.Tx_Request,
	token: types.Address,
	err: client.Error,
) {
	if err != nil {
		report_error(case_id, 10)
		return
	}
	defer client.tx_request_destroy(req, context.allocator)
	to, has_to := req.to.?
	data, has_data := req.data.?
	if !has_to || to != token || !has_data {
		report_error(case_id, 11)
		return
	}
	report_bytes(case_id, 0, data)
}

report_nft_request :: proc(
	case_id: i32,
	req: ^client.Nft_Request,
	token: types.Address,
	err: client.Error,
) {
	if err != nil {
		report_error(case_id, 10)
		return
	}
	defer client.nft_request_destroy(req, context.allocator)
	to, has_to := req.request.to.?
	data, has_data := req.request.data.?
	if !has_to || to != token || !has_data {
		report_error(case_id, 11)
		return
	}
	report_bytes(case_id, 0, data)
}

@(export, link_name="signing_test_erc20_writes")
test_erc20_writes :: proc() -> i32 {
	from := addr_from_hex(ANVIL_ADDR_HEX)
	to := addr_from_hex("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")
	token := addr_from_hex(TOKEN20_HEX)
	amount := types.u256_from_u64(1_000_000)

	data, err := client.erc20_transfer_calldata(to, amount, context.allocator)
	report_calldata(501, data, err)

	data, err = client.erc20_approve_calldata(to, amount, context.allocator)
	report_calldata(502, data, err)

	data, err = client.erc20_transfer_from_calldata(from, to, amount, context.allocator)
	report_calldata(503, data, err)

	req, rerr := client.erc20_transfer_request(token, to, amount, context.allocator)
	report_tx_request(504, &req, token, rerr)

	req, rerr = client.erc20_approve_request(token, to, amount, context.allocator)
	report_tx_request(505, &req, token, rerr)

	req, rerr = client.erc20_transfer_from_request(token, from, to, amount, context.allocator)
	report_tx_request(506, &req, token, rerr)
	return 0
}

@(export, link_name="signing_test_erc721_writes")
test_erc721_writes :: proc() -> i32 {
	a := addr_from_hex(ANVIL_ADDR_HEX)
	b := addr_from_hex("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")
	token := addr_from_hex(TOKEN721_HEX)
	token_id := types.u256_from_u64(42)
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	dst: [256]u8

	approve, aerr := client.erc721_approve_calldata_buf(b, token_id, dst[:])
	if aerr != nil {
		report_error(511, 10)
	} else {
		report_bytes(511, 0, approve)
	}
	set_all, serr := client.erc721_set_approval_for_all_calldata_buf(b, true, dst[:])
	if serr != nil {
		report_error(512, 10)
	} else {
		report_bytes(512, 0, set_all)
	}
	set_false, sferr := client.erc721_set_approval_for_all_calldata_buf(b, false, dst[:])
	if sferr != nil {
		report_error(513, 10)
	} else {
		report_bytes(513, 0, set_false)
	}
	stf, sterr := client.erc721_safe_transfer_from_data_calldata_buf(
		a, b, token_id, data, dst[:],
	)
	if sterr != nil {
		report_error(514, 10)
	} else {
		report_bytes(514, 0, stf)
	}
	stf3, st3err := client.erc721_safe_transfer_from_calldata(a, b, token_id, context.allocator)
	report_calldata(515, stf3, st3err)

	req, rerr := client.erc721_approve_request(token, b, token_id, {}, context.allocator)
	report_nft_request(516, &req, token, rerr)

	req, rerr = client.erc721_set_approval_for_all_request(
		token, b, true, {}, context.allocator,
	)
	report_nft_request(517, &req, token, rerr)

	req, rerr = client.erc721_safe_transfer_from_data_request(
		token, a, b, token_id, data, {}, context.allocator,
	)
	report_nft_request(518, &req, token, rerr)

	req3, r3err := client.erc721_safe_transfer_from_request(
		token, a, b, token_id, context.allocator,
	)
	report_tx_request(519, &req3, token, r3err)
	return 0
}

@(export, link_name="signing_test_erc1155_writes")
test_erc1155_writes :: proc() -> i32 {
	a := addr_from_hex(ANVIL_ADDR_HEX)
	b := addr_from_hex("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")
	token := addr_from_hex(TOKEN1155_HEX)
	id := types.u256_from_u64(0x42)
	amount := types.u256_from_u64(0x2a)
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	dst: [512]u8

	stf, serr := client.erc1155_safe_transfer_from_calldata(
		a, b, id, amount, data, context.allocator,
	)
	report_calldata(521, stf, serr)

	ids := []types.U256{id}
	amounts := []types.U256{amount}
	batch, berr := client.erc1155_safe_batch_transfer_from_calldata_buf(
		a, b, ids, amounts, data, dst[:],
	)
	if berr != nil {
		report_error(522, 10)
	} else {
		report_bytes(522, 0, batch)
	}
	empty_batch, eberr := client.erc1155_safe_batch_transfer_from_calldata_buf(
		a, b, nil, nil, nil, dst[:260],
	)
	if eberr != nil {
		report_error(523, 10)
	} else {
		report_bytes(523, 0, empty_batch)
	}
	set_all, saerr := client.erc1155_set_approval_for_all_calldata_buf(b, true, dst[:68])
	if saerr != nil {
		report_error(524, 10)
	} else {
		report_bytes(524, 0, set_all)
	}

	req, rerr := client.erc1155_safe_transfer_from_request(
		token, a, b, id, amount, data, context.allocator,
	)
	report_tx_request(525, &req, token, rerr)

	nreq, nrerr := client.erc1155_safe_batch_transfer_from_request(
		token, a, b, ids, amounts, data, {}, context.allocator,
	)
	report_nft_request(526, &nreq, token, nrerr)

	nreq, nrerr = client.erc1155_set_approval_for_all_request(
		token, b, true, {}, context.allocator,
	)
	report_nft_request(527, &nreq, token, nrerr)
	return 0
}
