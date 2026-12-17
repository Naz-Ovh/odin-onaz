// Protobuf encode/decode for Timestamp, Duration, Account_Id and
// Transaction_Id (field numbers in ids.odin). Encoding appends to a
// caller-owned pb.Encoder; *_to_bytes wraps one call and returns
// caller-owned bytes. Decoding is the mirror.
// *_from_bytes outputs own their allocations (an Account_Id alias is
// copied); free them with the matching *_destroy proc using the same
// allocator.
package hedera_core

import pb "onaz:encoding/protobuf"

// encoder_finish copies the encoder's bytes into a caller-owned slice
// allocated with allocator.
@(private = "package", require_results)
encoder_finish :: proc(e: ^pb.Encoder, allocator := context.allocator) -> ([]u8, Error) {
	return dup_bytes(pb.encoder_bytes(e), allocator)
}

// timestamp_encode appends ts to e (timestamp.proto: seconds=1,
// nanos=2, proto3 defaults omitted).
@(require_results)
timestamp_encode :: proc(e: ^pb.Encoder, ts: Timestamp) -> Error {
	if err := timestamp_validate(ts); err != .None {
		return err
	}
	if err := pb.put_int64_field(e, 1, ts.seconds); err != .None {
		return map_pb_error(err)
	}
	if err := pb.put_int32_field(e, 2, ts.nanos); err != .None {
		return map_pb_error(err)
	}
	return .None
}

// duration_encode appends d to e (duration.proto: seconds=1).
@(require_results)
duration_encode :: proc(e: ^pb.Encoder, d: Duration) -> Error {
	if d.seconds < 0 {
		return .Invalid_Duration
	}
	if err := pb.put_int64_field(e, 1, d.seconds); err != .None {
		return map_pb_error(err)
	}
	return .None
}

// account_id_encode appends id to e (basic_types.proto AccountID at
// hedera-protobufs commit 8c27786cec93abab974309074feaef9b48a695b7:
// shardNum=1, realmNum=2, oneof account { accountNum=3, alias=4 }).
// A 20-byte EVM address is written as alias=4 (there is no field 5).
@(require_results)
account_id_encode :: proc(e: ^pb.Encoder, id: Account_Id) -> Error {
	if err := account_id_validate(id); err != .None {
		return err
	}
	if err := pb.put_int64_field(e, 1, id.shard); err != .None {
		return map_pb_error(err)
	}
	if err := pb.put_int64_field(e, 2, id.realm); err != .None {
		return map_pb_error(err)
	}
	if id.has_evm_address {
		evm := id.evm_address
		if err := pb.put_bytes(e, 4, evm[:]); err != .None {
			return map_pb_error(err)
		}
	} else if len(id.alias) > 0 {
		if err := pb.put_bytes(e, 4, id.alias); err != .None {
			return map_pb_error(err)
		}
	} else if err := pb.put_int64_field(e, 3, i64(id.num)); err != .None {
		return map_pb_error(err)
	}
	return .None
}

// transaction_id_encode appends tid to e (basic_types.proto
// TransactionID: transactionValidStart=1, accountID=2, scheduled=3,
// nonce=4).
@(require_results)
transaction_id_encode :: proc(e: ^pb.Encoder, tid: Transaction_Id) -> Error {
	if err := timestamp_validate(tid.valid_start); err != .None {
		return err
	}
	if err := account_id_validate(tid.account); err != .None {
		return err
	}
	mark, berr := pb.message_begin(e, 1)
	if berr != .None {
		return map_pb_error(berr)
	}
	if err := timestamp_encode(e, tid.valid_start); err != .None {
		return err
	}
	if err := pb.message_end(e, mark); err != .None {
		return map_pb_error(err)
	}
	mark2, berr2 := pb.message_begin(e, 2)
	if berr2 != .None {
		return map_pb_error(berr2)
	}
	if err := account_id_encode(e, tid.account); err != .None {
		return err
	}
	if err := pb.message_end(e, mark2); err != .None {
		return map_pb_error(err)
	}
	if err := pb.put_bool_field(e, 3, tid.scheduled); err != .None {
		return map_pb_error(err)
	}
	if err := pb.put_int32_field(e, 4, tid.nonce); err != .None {
		return map_pb_error(err)
	}
	return .None
}

// timestamp_to_bytes encodes ts alone; caller deletes the result.
@(require_results)
timestamp_to_bytes :: proc(ts: Timestamp, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 16, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := timestamp_encode(&e, ts); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// duration_to_bytes encodes d alone; caller deletes the result.
@(require_results)
duration_to_bytes :: proc(d: Duration, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 16, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := duration_encode(&e, d); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// account_id_to_bytes encodes id alone; caller deletes the result.
@(require_results)
account_id_to_bytes :: proc(id: Account_Id, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 32, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := account_id_encode(&e, id); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// transaction_id_to_bytes encodes tid alone; caller deletes the result.
@(require_results)
transaction_id_to_bytes :: proc(tid: Transaction_Id, allocator := context.allocator) -> ([]u8, Error) {
	e: pb.Encoder
	if err := pb.encoder_init(&e, 48, allocator); err != .None {
		return nil, map_pb_error(err)
	}
	defer pb.encoder_destroy(&e)
	if err := transaction_id_encode(&e, tid); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// timestamp_decode reads a Timestamp from the cursor d.
@(require_results)
timestamp_decode :: proc(d: ^pb.Decoder) -> (Timestamp, Error) {
	ts: Timestamp
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			v, err := pb.get_int64(d)
			if err != .None {
				return {}, map_pb_error(err)
			}
			ts.seconds = v
		case 2:
			v, err := pb.get_int32(d)
			if err != .None {
				return {}, map_pb_error(err)
			}
			ts.nanos = v
		case:
			if err := pb.skip(d); err != .None {
				return {}, map_pb_error(err)
			}
		}
	}
	if err := timestamp_validate(ts); err != .None {
		return {}, err
	}
	return ts, .None
}

// duration_decode reads a Duration from the cursor d.
@(require_results)
duration_decode :: proc(d: ^pb.Decoder) -> (Duration, Error) {
	dur: Duration
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			v, err := pb.get_int64(d)
			if err != .None {
				return {}, map_pb_error(err)
			}
			dur.seconds = v
		case:
			if err := pb.skip(d); err != .None {
				return {}, map_pb_error(err)
			}
		}
	}
	if dur.seconds < 0 {
		return {}, .Invalid_Duration
	}
	return dur, .None
}

// account_id_decode reads an Account_Id from the cursor d. The alias
// field (4) is the AccountID oneof's only non-numeric member: a
// 20-byte value decodes into the inline EVM address, any other length
// is copied with allocator (owned by the result). Repeated oneof
// fields are last-one-wins, freeing the replaced alias. Unknown fields
// (including the nonexistent field 5) are skipped.
@(require_results)
account_id_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Account_Id, Error) {
	id: Account_Id
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			account_id_destroy(&id, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			v, err := pb.get_int64(d)
			if err != .None {
				account_id_destroy(&id, allocator)
				return {}, map_pb_error(err)
			}
			id.shard = v
		case 2:
			v, err := pb.get_int64(d)
			if err != .None {
				account_id_destroy(&id, allocator)
				return {}, map_pb_error(err)
			}
			id.realm = v
		case 3:
			v, err := pb.get_int64(d)
			if err != .None {
				account_id_destroy(&id, allocator)
				return {}, map_pb_error(err)
			}
			if v < 0 {
				account_id_destroy(&id, allocator)
				return {}, .Invalid_Account_Id
			}
			delete(id.alias, allocator)
			id.alias = nil
			id.has_evm_address = false
			id.evm_address = {}
			id.num = u64(v)
		case 4:
			raw, err := pb.get_bytes(d)
			if err != .None {
				account_id_destroy(&id, allocator)
				return {}, map_pb_error(err)
			}
			delete(id.alias, allocator)
			id.alias = nil
			id.has_evm_address = false
			id.evm_address = {}
			if len(raw) == 20 {
				copy(id.evm_address[:], raw)
				id.has_evm_address = true
			} else {
				copied, derr := dup_bytes(raw, allocator)
				if derr != .None {
					account_id_destroy(&id, allocator)
					return {}, derr
				}
				id.alias = copied
			}
		case:
			if err := pb.skip(d); err != .None {
				account_id_destroy(&id, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	if err := account_id_validate(id); err != .None {
		account_id_destroy(&id, allocator)
		return {}, err
	}
	return id, .None
}

// transaction_id_decode reads a Transaction_Id from the cursor d.
@(require_results)
transaction_id_decode :: proc(d: ^pb.Decoder, allocator := context.allocator) -> (Transaction_Id, Error) {
	tid: Transaction_Id
	for !pb.decoder_is_empty(d) {
		field, _, ok, nerr := pb.next_field(d)
		if nerr != .None {
			transaction_id_destroy(&tid, allocator)
			return {}, map_pb_error(nerr)
		}
		if !ok {
			break
		}
		switch field {
		case 1:
			sd, serr := pb.sub_decoder(d)
			if serr != .None {
				transaction_id_destroy(&tid, allocator)
				return {}, map_pb_error(serr)
			}
			ts, derr := timestamp_decode(&sd)
			if derr != .None {
				transaction_id_destroy(&tid, allocator)
				return {}, derr
			}
			tid.valid_start = ts
		case 2:
			sd, serr := pb.sub_decoder(d)
			if serr != .None {
				transaction_id_destroy(&tid, allocator)
				return {}, map_pb_error(serr)
			}
			acct, derr := account_id_decode(&sd, allocator)
			if derr != .None {
				transaction_id_destroy(&tid, allocator)
				return {}, derr
			}
			account_id_destroy(&tid.account, allocator)
			tid.account = acct
		case 3:
			v, err := pb.get_bool(d)
			if err != .None {
				transaction_id_destroy(&tid, allocator)
				return {}, map_pb_error(err)
			}
			tid.scheduled = v
		case 4:
			v, err := pb.get_int32(d)
			if err != .None {
				transaction_id_destroy(&tid, allocator)
				return {}, map_pb_error(err)
			}
			tid.nonce = v
		case:
			if err := pb.skip(d); err != .None {
				transaction_id_destroy(&tid, allocator)
				return {}, map_pb_error(err)
			}
		}
	}
	if err := timestamp_validate(tid.valid_start); err != .None {
		transaction_id_destroy(&tid, allocator)
		return {}, err
	}
	return tid, .None
}

// timestamp_from_bytes decodes a standalone Timestamp message.
@(require_results)
timestamp_from_bytes :: proc(data: []u8) -> (Timestamp, Error) {
	d := pb.decoder_init(data)
	return timestamp_decode(&d)
}

// duration_from_bytes decodes a standalone Duration message.
@(require_results)
duration_from_bytes :: proc(data: []u8) -> (Duration, Error) {
	d := pb.decoder_init(data)
	return duration_decode(&d)
}

// account_id_from_bytes decodes a standalone AccountID message. The
// result owns its alias copy.
@(require_results)
account_id_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Account_Id, Error) {
	d := pb.decoder_init(data)
	return account_id_decode(&d, allocator)
}

// transaction_id_from_bytes decodes a standalone TransactionID
// message. The result owns its account alias copy, if any.
@(require_results)
transaction_id_from_bytes :: proc(data: []u8, allocator := context.allocator) -> (Transaction_Id, Error) {
	d := pb.decoder_init(data)
	return transaction_id_decode(&d, allocator)
}
