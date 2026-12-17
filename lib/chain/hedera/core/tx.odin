// Transfer and transaction-body types with hand-built protobuf
// encoding on onaz:encoding/protobuf.
//
// Proto layout (hashgraph/hedera-protobufs):
//   basic_types.proto        AccountAmount { accountID=1 AccountID,
//     amount=2 sint64, is_approval=3 bool }; TransferList
//     { repeated accountAmounts=1 }
//   crypto_transfer.proto    CryptoTransferTransactionBody
//     { transfers=1 TransferList, tokenTransfers=2 repeated } —
//     token transfers are out of scope here: they are never encoded
//     and are skipped on decode.
//   transaction.proto        TransactionBody { transactionID=1,
//     nodeAccountID=2, transactionFee=3 uint64,
//     transactionValidDuration=4 Duration, generateRecord=5,
//     memo=6 string, cryptoTransfer=14 (oneof data) }
//
// Message fields carry explicit presence flags (has_*): a present but
// empty message still encodes. Values produced by *_from_bytes and
// transfer_hbar own their slices/strings; hand-built literals borrow
// theirs. Only destroy-proc the owning kind (same allocator).
package hedera_core

import "core:mem"
import "core:strings"
import pb "onaz:encoding/protobuf"

// Account_Amount is a proto AccountAmount: an account and a signed
// tinybar amount (negative sends, positive receives).
Account_Amount :: struct {
	account_id: Account_Id,
	amount:     i64,
	is_approval: bool,
}

// Transfer_List is a proto TransferList.
Transfer_List :: struct {
	account_amounts: []Account_Amount,
}

// Crypto_Transfer_Body is a proto CryptoTransferTransactionBody
// restricted to its HBAR transfers field.
Crypto_Transfer_Body :: struct {
	transfers:    Transfer_List,
	has_transfers: bool,
}

// Transaction_Body is a proto TransactionBody carrying a
// CryptoTransfer (the oneof variant this package builds). Other
// oneof variants are never encoded; on decode an unrecognized data
// field is skipped and its number recorded in other_data_field.
Transaction_Body :: struct {
	transaction_id:       Transaction_Id,
	has_transaction_id:   bool,
	node_account_id:      Account_Id,
	has_node_account_id:  bool,
	transaction_fee:      u64,
	valid_duration:       Duration,
	has_valid_duration:   bool,
	memo:                 string,
	crypto_transfer:      Crypto_Transfer_Body,
	has_crypto_transfer:  bool,
	other_data_field:     u32,
}

// dup_string clones s with allocator.
@(private = "package", require_results)
dup_string :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	cloned, cerr := strings.clone(s, allocator)
	if cerr != nil {
		return "", .Alloc_Failed
	}
	return cloned, .None
}

// Destroy procs free owned allocations and zero the value. They are
// safe on zero values and nil pointers, and must only be used on
// values that own their slices (from_bytes / transfer_hbar output).

// account_amount_destroy frees the alias owned by aa, if any.
account_amount_destroy :: proc(aa: ^Account_Amount, allocator := context.allocator) {
	if aa == nil {
		return
	}
	account_id_destroy(&aa.account_id, allocator)
	mem.zero(aa, size_of(Account_Amount))
}

// transfer_list_destroy frees every amount in list and the list slice.
transfer_list_destroy :: proc(list: ^Transfer_List, allocator := context.allocator) {
	if list == nil {
		return
	}
	for i in 0 ..< len(list.account_amounts) {
		account_amount_destroy(&list.account_amounts[i], allocator)
	}
	delete(list.account_amounts, allocator)
	mem.zero(list, size_of(Transfer_List))
}

// crypto_transfer_body_destroy frees the transfers owned by body.
crypto_transfer_body_destroy :: proc(body: ^Crypto_Transfer_Body, allocator := context.allocator) {
	if body == nil {
		return
	}
	transfer_list_destroy(&body.transfers, allocator)
	mem.zero(body, size_of(Crypto_Transfer_Body))
}

// transaction_body_destroy frees everything body owns.
transaction_body_destroy :: proc(body: ^Transaction_Body, allocator := context.allocator) {
	if body == nil {
		return
	}
	transaction_id_destroy(&body.transaction_id, allocator)
	account_id_destroy(&body.node_account_id, allocator)
	delete(body.memo, allocator)
	crypto_transfer_body_destroy(&body.crypto_transfer, allocator)
	mem.zero(body, size_of(Transaction_Body))
}

// Encode procs append one message's fields to e, in field-number
// order, with proto3 default omission for scalar fields.

// account_amount_encode appends aa's fields to e.
@(require_results)
account_amount_encode :: proc(e: ^pb.Encoder, aa: Account_Amount) -> Error {
	mark, berr := pb.message_begin(e, 1)
	if berr != .None {
		return map_pb_error(berr)
	}
	if err := account_id_encode(e, aa.account_id); err != .None {
		return err
	}
	if err := pb.message_end(e, mark); err != .None {
		return map_pb_error(err)
	}
	if err := pb.put_sint64_field(e, 2, aa.amount); err != .None {
		return map_pb_error(err)
	}
	if err := pb.put_bool_field(e, 3, aa.is_approval); err != .None {
		return map_pb_error(err)
	}
	return .None
}

// transfer_list_encode appends list's fields to e (repeated
// accountAmounts=1).
@(require_results)
transfer_list_encode :: proc(e: ^pb.Encoder, list: Transfer_List) -> Error {
	for aa in list.account_amounts {
		mark, berr := pb.message_begin(e, 1)
		if berr != .None {
			return map_pb_error(berr)
		}
		if err := account_amount_encode(e, aa); err != .None {
			return err
		}
		if err := pb.message_end(e, mark); err != .None {
			return map_pb_error(err)
		}
	}
	return .None
}

// crypto_transfer_body_encode appends body's fields to e.
@(require_results)
crypto_transfer_body_encode :: proc(e: ^pb.Encoder, body: Crypto_Transfer_Body) -> Error {
	if !body.has_transfers {
		return .None
	}
	mark, berr := pb.message_begin(e, 1)
	if berr != .None {
		return map_pb_error(berr)
	}
	if err := transfer_list_encode(e, body.transfers); err != .None {
		return err
	}
	if err := pb.message_end(e, mark); err != .None {
		return map_pb_error(err)
	}
	return .None
}

// transaction_body_encode appends body's fields to e. Only the
// cryptoTransfer oneof variant is emitted.
@(require_results)
transaction_body_encode :: proc(e: ^pb.Encoder, body: Transaction_Body) -> Error {
	if len(body.memo) > MAX_MEMO_BYTES {
		return .Invalid_Memo
	}
	if body.has_transaction_id {
		mark, berr := pb.message_begin(e, 1)
		if berr != .None {
			return map_pb_error(berr)
		}
		if err := transaction_id_encode(e, body.transaction_id); err != .None {
			return err
		}
		if err := pb.message_end(e, mark); err != .None {
			return map_pb_error(err)
		}
	}
	if body.has_node_account_id {
		mark, berr := pb.message_begin(e, 2)
		if berr != .None {
			return map_pb_error(berr)
		}
		if err := account_id_encode(e, body.node_account_id); err != .None {
			return err
		}
		if err := pb.message_end(e, mark); err != .None {
			return map_pb_error(err)
		}
	}
	if err := pb.put_uint64_field(e, 3, body.transaction_fee); err != .None {
		return map_pb_error(err)
	}
	if body.has_valid_duration {
		mark, berr := pb.message_begin(e, 4)
		if berr != .None {
			return map_pb_error(berr)
		}
		if err := duration_encode(e, body.valid_duration); err != .None {
			return err
		}
		if err := pb.message_end(e, mark); err != .None {
			return map_pb_error(err)
		}
	}
	if err := pb.put_string_field(e, 6, body.memo); err != .None {
		return map_pb_error(err)
	}
	if body.has_crypto_transfer {
		mark, berr := pb.message_begin(e, 14)
		if berr != .None {
			return map_pb_error(berr)
		}
		if err := crypto_transfer_body_encode(e, body.crypto_transfer); err != .None {
			return err
		}
		if err := pb.message_end(e, mark); err != .None {
			return map_pb_error(err)
		}
	}
	return .None
}

// account_amount_to_bytes encodes aa alone; caller deletes the result.
@(require_results)
account_amount_to_bytes :: proc(aa: Account_Amount, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 32, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := account_amount_encode(&e, aa); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// transfer_list_to_bytes encodes list alone; caller deletes the result.
@(require_results)
transfer_list_to_bytes :: proc(list: Transfer_List, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 64, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := transfer_list_encode(&e, list); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// crypto_transfer_body_to_bytes encodes body alone.
@(require_results)
crypto_transfer_body_to_bytes :: proc(body: Crypto_Transfer_Body, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 64, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := crypto_transfer_body_encode(&e, body); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// body_to_bytes encodes a Transaction_Body; caller deletes the result.
// This is the [high] name from the package contract.
@(require_results)
body_to_bytes :: proc(body: Transaction_Body, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 128, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := transaction_body_encode(&e, body); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}
