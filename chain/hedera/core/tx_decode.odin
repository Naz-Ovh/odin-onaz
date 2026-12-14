// Protobuf decoding for Account_Amount, Transfer_List,
// Crypto_Transfer_Body and Transaction_Body (mirror of tx.odin).
// *_from_bytes outputs own their allocations; on error they free the
// partial value and return the zero value. Unknown fields are
// skipped; a Transaction_Body with a non-CryptoTransfer data field
// records that field number in other_data_field instead of failing.
package hedera_core

import pb "onaz:encoding/protobuf"

// account_amount_decode reads an Account_Amount from cursor d.
@(require_results)
account_amount_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Account_Amount, Error) {
	aa: Account_Amount
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			account_amount_destroy(&aa, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				account_amount_destroy(&aa, allocator)
				return {}, map_pb_error(serr)
			}
			acct, derr := account_id_decode(&sub, allocator)
			if derr != .None {
				account_amount_destroy(&aa, allocator)
				return {}, derr
			}
			account_id_destroy(&aa.account_id, allocator)
			aa.account_id = acct
		case 2:
			v, err := pb.get_sint64(d)
			if err != .None {
				account_amount_destroy(&aa, allocator)
				return {}, map_pb_error(err)
			}
			aa.amount = v
		case 3:
			v, err := pb.get_bool(d)
			if err != .None {
				account_amount_destroy(&aa, allocator)
				return {}, map_pb_error(err)
			}
			aa.is_approval = v
		case:
			if err := pb.skip(d); err != .None {
				account_amount_destroy(&aa, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	return aa, .None
}

// transfer_list_decode reads a Transfer_List from cursor d.
@(require_results)
transfer_list_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Transfer_List, Error) {
	list: Transfer_List
	dyn: [dynamic]Account_Amount
	dyn.allocator = allocator
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			transfer_list_destroy(&list, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				transfer_list_destroy(&list, allocator)
				return {}, map_pb_error(serr)
			}
			aa, derr := account_amount_decode(&sub, allocator)
			if derr != .None {
				transfer_list_destroy(&list, allocator)
				return {}, derr
			}
			if _, aerr := append(&dyn, aa); aerr != nil {
				account_amount_destroy(&aa, allocator)
				transfer_list_destroy(&list, allocator)
				return {}, .Alloc_Failed
			}
		case:
			if err := pb.skip(d); err != .None {
				transfer_list_destroy(&list, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	list.account_amounts = dyn[:]
	return list, .None
}

// crypto_transfer_body_decode reads a Crypto_Transfer_Body from d.
// tokenTransfers (field 2) carries token data this package does not
// model and is skipped.
@(require_results)
crypto_transfer_body_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Crypto_Transfer_Body, Error) {
	body: Crypto_Transfer_Body
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			crypto_transfer_body_destroy(&body, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				crypto_transfer_body_destroy(&body, allocator)
				return {}, map_pb_error(serr)
			}
			list, derr := transfer_list_decode(&sub, allocator)
			if derr != .None {
				crypto_transfer_body_destroy(&body, allocator)
				return {}, derr
			}
			transfer_list_destroy(&body.transfers, allocator)
			body.transfers = list
			body.has_transfers = true
		case:
			if err := pb.skip(d); err != .None {
				crypto_transfer_body_destroy(&body, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	return body, .None
}

// transaction_body_decode reads a Transaction_Body from cursor d.
@(require_results)
transaction_body_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Transaction_Body, Error) {
	body: Transaction_Body
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			transaction_body_destroy(&body, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, map_pb_error(serr)
			}
			tid, derr := transaction_id_decode(&sub, allocator)
			if derr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, derr
			}
			transaction_id_destroy(&body.transaction_id, allocator)
			body.transaction_id = tid
			body.has_transaction_id = true
		case 2:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, map_pb_error(serr)
			}
			acct, derr := account_id_decode(&sub, allocator)
			if derr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, derr
			}
			account_id_destroy(&body.node_account_id, allocator)
			body.node_account_id = acct
			body.has_node_account_id = true
		case 3:
			v, err := pb.get_uint64(d)
			if err != .None {
				transaction_body_destroy(&body, allocator)
				return {}, map_pb_error(err)
			}
			body.transaction_fee = v
		case 4:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, map_pb_error(serr)
			}
			dur, derr := duration_decode(&sub)
			if derr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, derr
			}
			body.valid_duration = dur
			body.has_valid_duration = true
		case 6:
			s, err := pb.get_string(d)
			if err != .None {
				transaction_body_destroy(&body, allocator)
				return {}, map_pb_error(err)
			}
			cloned, cerr := dup_string(s, allocator)
			if cerr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, cerr
			}
			delete(body.memo, allocator)
			body.memo = cloned
		case 14:
			sub, serr := pb.sub_decoder(d)
			if serr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, map_pb_error(serr)
			}
			ctb, derr := crypto_transfer_body_decode(&sub, allocator)
			if derr != .None {
				transaction_body_destroy(&body, allocator)
				return {}, derr
			}
			crypto_transfer_body_destroy(&body.crypto_transfer, allocator)
			body.crypto_transfer = ctb
			body.has_crypto_transfer = true
			body.other_data_field = 0
		case:
			body.other_data_field = field
			if err := pb.skip(d); err != .None {
				transaction_body_destroy(&body, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	return body, .None
}

// account_amount_from_bytes decodes a standalone AccountAmount.
@(require_results)
account_amount_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Account_Amount, Error) {
	d := pb.decoder_init(data)
	return account_amount_decode(&d, allocator)
}

// transfer_list_from_bytes decodes a standalone TransferList. The
// result owns its slice and aliases.
@(require_results)
transfer_list_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Transfer_List, Error) {
	d := pb.decoder_init(data)
	return transfer_list_decode(&d, allocator)
}

// crypto_transfer_body_from_bytes decodes a standalone
// CryptoTransferTransactionBody.
@(require_results)
crypto_transfer_body_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Crypto_Transfer_Body, Error) {
	d := pb.decoder_init(data)
	return crypto_transfer_body_decode(&d, allocator)
}

// transaction_body_from_bytes decodes a standalone TransactionBody.
// The result owns its allocations.
@(require_results)
transaction_body_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Transaction_Body, Error) {
	d := pb.decoder_init(data)
	return transaction_body_decode(&d, allocator)
}
