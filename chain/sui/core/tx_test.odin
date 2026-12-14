package sui_core

import "core:testing"
import bcs "onaz:encoding/bcs"

// Hand-annotated BCS expectation for pay_sui(
//   sender    = 0x000...001,
//   recipient = 0x000...002,
//   amount    = 1000,
//   gas_coins = [{object_id = 0x000...003, version = 7,
//                 digest = 0x000...009}],
//   price     = 1000, budget = 1_000_000).
//
// Byte layout:
//   00                          TransactionData::V1 tag
//   00                          TransactionKind::ProgrammableTransaction tag
//   02                          inputs len = 2
//     00 08 e803000000000000     Pure: tag 0, len 8, u64 1000 LE
//     00 20 00..02               Pure: tag 0, len 32, recipient address
//   02                          commands len = 2
//     02 00 01 01 0000           SplitCoins: tag 2, GasCoin tag 0,
//                                amounts len 1, Input tag 1, index u16 0
//     01 01 03 0000 0000 01 0100 TransferObjects: tag 1, objects len 1,
//                                NestedResult tag 3, (0, 0),
//                                address Input tag 1, index u16 1
//   00..01                      sender address (32 bytes)
//   01                          gas payment len = 1
//     00..03 0700000000000000    ObjectRef: id, version u64 7 LE,
//     20 00..09                  digest byte-vector len 0x20 + 32 bytes
//   00..01                      gas owner address
//   e803000000000000            price u64 1000 LE
//   40420f0000000000            budget u64 1_000_000 LE
//   00                          expiration None
PAY_SUI_EXPECTED_HEX :: "0000020008e803000000000000002000000000000000000000000000000000000000000000000000000000000000020202000101000001010300000000010100000000000000000000000000000000000000000000000000000000000000000101000000000000000000000000000000000000000000000000000000000000000307000000000000002000000000000000000000000000000000000000000000000000000000000000090000000000000000000000000000000000000000000000000000000000000001e80300000000000040420f000000000000"
PAY_SUI_EXPECTED_DIGEST_HEX :: "0b97285023348f93a856a1714a259d0e436ac55a26c34b5f70badd373360813c"
PAY_SUI_EXPECTED_DIGEST_B58 :: "nFAotWMwqNMVCc6ZGHgykjcymYEmX14brjNwm5zng8K"

@(private = "package")
test_addr :: proc(hex: string) -> Address {
	addr, err := address_from_hex(hex)
	assert(err == .None)
	return addr
}

@(private = "package")
check_command_roundtrip :: proc(t: ^testing.T, cmd: Command, want_tag: u8) {
	e: bcs.Encoder
	ierr := bcs.encoder_init(&e)
	testing.expect_value(t, ierr, bcs.Error.None)
	defer bcs.encoder_destroy(&e)
	enc_err := command_encode(&e, cmd)
	testing.expect_value(t, enc_err, Error.None)
	encoded := bcs.encoder_bytes(&e)
	if testing.expect(t, len(encoded) > 0) {
		testing.expect_value(t, encoded[0], want_tag)
	}
	d := bcs.decoder_init(encoded)
	got, derr := command_decode(&d, context.allocator)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, bcs.finish(&d), bcs.Error.None)
	if derr == .None {
		command_destroy(&got)
	}
}

@(test)
test_pay_sui_bytes_digest_and_roundtrip :: proc(t: ^testing.T) {
	sender := test_addr("0x1")
	recipient := test_addr("0x2")
	object_id := test_addr("0x3")
	digest_raw: [32]u8
	digest_raw[31] = 9
	gas := [1]Object_Ref{{
		object_id = object_id,
		version = 7,
		digest = object_digest_from_bytes(digest_raw),
	}}
	tx, err := pay_sui(sender, recipient, 1000, gas[:], 1000, 1_000_000)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	defer transaction_data_destroy(&tx)

	bytes, berr := transaction_bytes(tx)
	testing.expect_value(t, berr, Error.None)
	if berr != .None {
		return
	}
	defer delete(bytes)
	got_hex := bytes_hex(bytes)
	testing.expect_value(t, got_hex, PAY_SUI_EXPECTED_HEX)
	delete(got_hex)

	digest, derr := transaction_digest_bytes(tx)
	testing.expect_value(t, derr, Error.None)
	digest_hex := bytes_hex(digest[:])
	testing.expect_value(t, digest_hex, PAY_SUI_EXPECTED_DIGEST_HEX)
	delete(digest_hex)
	digest_b58, b58err := transaction_digest(tx)
	testing.expect_value(t, b58err, Error.None)
	if b58err == .None {
		testing.expect_value(t, digest_b58, PAY_SUI_EXPECTED_DIGEST_B58)
		delete(digest_b58)
	}

	// Decode the same bytes and re-encode to the identical representation.
	decoded, decerr := transaction_data_from_bytes(bytes)
	testing.expect_value(t, decerr, Error.None)
	if decerr != .None {
		return
	}
	defer transaction_data_destroy(&decoded)
	reencoded, rerr := transaction_bytes(decoded)
	testing.expect_value(t, rerr, Error.None)
	if rerr == .None {
		testing.expect(t, string(reencoded) == string(bytes))
		delete(reencoded)
	}
}

@(test)
test_commands_and_type_inputs_bcs :: proc(t: ^testing.T) {
	addr := test_addr("0x2")
	arg_in := Argument_Input{index = 1}
	arg_coin := Argument_Gas_Coin{}
	args := [1]Argument{Argument_Result{index = 0}}
	types: [1]Type_Input = {Type_Input_U64{}}
	call := Programmable_Move_Call{
		package_id = addr,
		module = "coin",
		function = "split",
		type_arguments = types[:],
		arguments = args[:],
	}
	check_command_roundtrip(t, Command_Move_Call{call = call}, 0)

	to_objs := [1]Argument{Argument_Gas_Coin{}}
	check_command_roundtrip(t, Command_Transfer_Objects{
		objects = to_objs[:],
		address = arg_in,
	}, 1)

	split_amts := [1]Argument{arg_in}
	check_command_roundtrip(t, Command_Split_Coins{
		coin = arg_coin,
		amounts = split_amts[:],
	}, 2)

	merge_srcs := [1]Argument{arg_in}
	check_command_roundtrip(t, Command_Merge_Coins{
		destination = arg_coin,
		sources = merge_srcs[:],
	}, 3)

	module_bytes := [2]u8{0xAA, 0xBB}
	modules := [1][]u8{module_bytes[:]}
	deps := [1]Address{addr}
	check_command_roundtrip(t, Command_Publish{
		modules = modules[:],
		dependencies = deps[:],
	}, 4)

	branch_storage: Type_Input = Type_Input_U8{}
	vector_ti := Type_Input_Vector{element = &branch_storage}
	make_vec_args := [1]Argument{arg_in}
	check_command_roundtrip(t, Command_Make_Move_Vec{
		type_input = vector_ti,
		elements = make_vec_args[:],
	}, 5)

	check_command_roundtrip(t, Command_Upgrade{
		modules = modules[:],
		dependencies = deps[:],
		package_id = addr,
		ticket = arg_coin,
	}, 6)

	// TypeInput struct with nested type params round-trips and preserves
	// the TypeInput enum tag order (Struct = 7, Vector = 6).
	u64_ti: Type_Input = Type_Input_U64{}
	vec_ti: Type_Input = Type_Input_Vector{element = &u64_ti}
	params := [1]Type_Input{vec_ti}
	ti := Type_Input_Struct{
		address = addr,
		module = "coin",
		name = "Coin",
		type_params = params[:],
	}
	e: bcs.Encoder
	ierr := bcs.encoder_init(&e)
	testing.expect_value(t, ierr, bcs.Error.None)
	defer bcs.encoder_destroy(&e)
	testing.expect_value(t, type_input_encode(&e, ti), Error.None)
	encoded := bcs.encoder_bytes(&e)
	if testing.expect(t, len(encoded) > 0) {
		testing.expect_value(t, encoded[0], u8(7))
	}
	d := bcs.decoder_init(encoded)
	decoded_ti, terr := type_input_decode(&d, context.allocator)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, bcs.finish(&d), bcs.Error.None)
	if terr == .None {
		switch v in decoded_ti {
		case Type_Input_Struct:
			testing.expect_value(t, v.module, "coin")
			testing.expect_value(t, v.name, "Coin")
			testing.expect_value(t, len(v.type_params), 1)
		case Type_Input_Bool, Type_Input_U8, Type_Input_U64, Type_Input_U128,
			Type_Input_Address, Type_Input_Signer, Type_Input_Vector,
			Type_Input_U16, Type_Input_U32, Type_Input_U256:
			testing.expect(t, false, "expected Type_Input_Struct")
		}
		type_input_destroy(&decoded_ti, context.allocator)
	}
}

@(test)
test_transaction_expiration_and_negative_cases :: proc(t: ^testing.T) {
	// Expiration::Epoch is variant 1 followed by the u64 epoch LE.
	sender := test_addr("0x1")
	tx := Transaction_Data{
		kind = Transaction_Kind_Programmable{
			transaction = Programmable_Transaction{},
		},
		sender = sender,
		expiration = Expiration_Epoch{epoch = 42},
	}
	bytes, berr := transaction_bytes(tx)
	testing.expect_value(t, berr, Error.None)
	if berr == .None {
		defer delete(bytes)
		testing.expect_value(t, bytes[len(bytes) - 9], u8(1))
		testing.expect_value(t, bytes[len(bytes) - 1], u8(0))
		decoded, derr := transaction_data_from_bytes(bytes)
		testing.expect_value(t, derr, Error.None)
		if derr == .None {
			switch exp in decoded.expiration {
			case Expiration_Epoch:
				testing.expect_value(t, exp.epoch, u64(42))
			case Expiration_None:
				testing.expect(t, false, "expected Epoch expiration")
			}
			transaction_data_destroy(&decoded)
		}
		// Trailing byte is rejected.
		with_trailing := make([]u8, len(bytes) + 1)
		defer delete(with_trailing)
		copy(with_trailing, bytes)
		_, terr := transaction_data_from_bytes(with_trailing)
		testing.expect_value(t, terr, Error.Bcs_Trailing_Bytes)
	}

	// Bad ObjectDigest length (31 bytes instead of 32).
	e: bcs.Encoder
	testing.expect_value(t, bcs.encoder_init(&e), bcs.Error.None)
	defer bcs.encoder_destroy(&e)
	short_digest: [31]u8
	testing.expect_value(t, bcs.put_bytes(&e, short_digest[:]), bcs.Error.None)
	d := bcs.decoder_init(bcs.encoder_bytes(&e))
	_, derr := object_digest_decode(&d)
	testing.expect_value(t, derr, Error.Invalid_Digest_Length)

	// Unknown Command tag 7.
	e2: bcs.Encoder
	testing.expect_value(t, bcs.encoder_init(&e2), bcs.Error.None)
	defer bcs.encoder_destroy(&e2)
	testing.expect_value(t, bcs.put_variant(&e2, 7), bcs.Error.None)
	d2 := bcs.decoder_init(bcs.encoder_bytes(&e2))
	_, cerr := command_decode(&d2, context.allocator)
	testing.expect_value(t, cerr, Error.Invalid_Transaction_Data)

	// Unknown TransactionData version tag.
	e3: bcs.Encoder
	testing.expect_value(t, bcs.encoder_init(&e3), bcs.Error.None)
	defer bcs.encoder_destroy(&e3)
	testing.expect_value(t, bcs.put_variant(&e3, 1), bcs.Error.None)
	d3 := bcs.decoder_init(bcs.encoder_bytes(&e3))
	_, verr := transaction_data_decode(&d3, context.allocator)
	testing.expect_value(t, verr, Error.Invalid_Transaction_Data)
}
