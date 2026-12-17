package sui_core

import base58 "onaz:encoding/base58"
import bcs "onaz:encoding/bcs"

// transaction_bytes encodes tx as BCS TransactionData (V1). The returned
// bytes are caller-owned and released with delete(bytes, allocator).
@(require_results)
transaction_bytes :: proc(
	tx: Transaction_Data,
	allocator := context.allocator,
) -> ([]u8, Error) {
	e: bcs.Encoder
	if err := bcs.encoder_init(&e, 0, allocator); err != .None {
		return nil, map_bcs_error(err)
	}
	defer bcs.encoder_destroy(&e)
	if err := transaction_data_encode(&e, tx); err != .None {
		return nil, err
	}
	src := bcs.encoder_bytes(&e)
	out, aerr := make([]u8, len(src), allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, src)
	return out, .None
}

// transaction_data_from_bytes decodes BCS TransactionData from data and
// requires the input to be consumed completely. The returned value owns its
// strings/slices; release it with transaction_data_destroy.
@(require_results)
transaction_data_from_bytes :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (Transaction_Data, Error) {
	d := bcs.decoder_init(data)
	tx, err := transaction_data_decode(&d, allocator)
	if err != .None {
		return {}, err
	}
	if ferr := bcs.finish(&d); ferr != .None {
		transaction_data_destroy(&tx, allocator)
		return {}, map_bcs_error(ferr)
	}
	return tx, .None
}

// transaction_digest_bytes computes the Sui transaction digest:
// BLAKE2b-256("TransactionData::" || bcs(Transaction_Data)).
@(require_results)
transaction_digest_bytes :: proc(
	tx: Transaction_Data,
	allocator := context.allocator,
) -> ([32]u8, Error) {
	e: bcs.Encoder
	if err := bcs.encoder_init(&e, 0, allocator); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.encoder_destroy(&e)
	if err := transaction_data_encode(&e, tx); err != .None {
		return {}, err
	}
	domain := "TransactionData::"
	return blake2b_256_two(transmute([]u8)domain, bcs.encoder_bytes(&e)), .None
}

// transaction_digest returns the Sui transaction digest as Base58, matching
// @mysten/sui TransactionDataBuilder.getDigestFromBytes/hashTypedData.
// Caller frees the returned string with delete(s, allocator).
@(require_results)
transaction_digest :: proc(
	tx: Transaction_Data,
	allocator := context.allocator,
) -> (string, Error) {
	digest, derr := transaction_digest_bytes(tx, allocator)
	if derr != .None {
		return "", derr
	}
	out := base58.encode(digest[:], allocator)
	if len(out) == 0 {
		return "", .Alloc_Failed
	}
	return out, .None
}

@(private = "package")
write_u64_le :: proc(dst: []u8, value: u64) {
	for i in 0 ..< 8 {
		dst[i] = u8(value >> (uint(i) * 8))
	}
}

// pay_sui builds a standard one-recipient SUI payment transaction:
//   inputs[0] = Pure(BCS u64 amount)
//   inputs[1] = Pure(32-byte recipient address)
//   commands[0] = SplitCoins(GasCoin, [Input(0)])
//   commands[1] = TransferObjects([NestedResult(0, 0)], Input(1))
// gas_coins becomes GasData.payment, owned by sender, with the given price
// and budget; expiration is None. The returned Transaction_Data owns its
// slices: release it with transaction_data_destroy.
@(require_results)
pay_sui :: proc(
	sender: Address,
	recipient: Address,
	amount: u64,
	gas_coins: []Object_Ref,
	gas_price: u64,
	gas_budget: u64,
	allocator := context.allocator,
) -> (Transaction_Data, Error) {
	payment: []Object_Ref
	amount_bytes: []u8
	addr_bytes: []u8
	inputs: []Call_Arg
	split_amounts: []Argument
	transfer_objects: []Argument
	commands: []Command
	ok := false
	defer {
		if !ok {
			delete(payment, allocator)
			delete(amount_bytes, allocator)
			delete(addr_bytes, allocator)
			delete(inputs, allocator)
			delete(split_amounts, allocator)
			delete(transfer_objects, allocator)
			delete(commands, allocator)
		}
	}
	if len(gas_coins) > 0 {
		allocated, perr := make([]Object_Ref, len(gas_coins), allocator)
		if perr != nil {
			return {}, .Alloc_Failed
		}
		copy(allocated, gas_coins)
		payment = allocated
	}
	ab, aerr := make([]u8, 8, allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	amount_bytes = ab
	write_u64_le(amount_bytes, amount)
	rb, rerr := make([]u8, 32, allocator)
	if rerr != nil {
		return {}, .Alloc_Failed
	}
	addr_bytes = rb
	recipient_raw := address_bytes(recipient)
	copy(addr_bytes, recipient_raw[:])
	inputs_alloc, ierr := make([]Call_Arg, 2, allocator)
	if ierr != nil {
		return {}, .Alloc_Failed
	}
	inputs = inputs_alloc
	inputs[0] = Call_Arg_Pure{bytes = amount_bytes}
	inputs[1] = Call_Arg_Pure{bytes = addr_bytes}
	sa, saerr := make([]Argument, 1, allocator)
	if saerr != nil {
		return {}, .Alloc_Failed
	}
	split_amounts = sa
	split_amounts[0] = Argument_Input{index = 0}
	to, toerr := make([]Argument, 1, allocator)
	if toerr != nil {
		return {}, .Alloc_Failed
	}
	transfer_objects = to
	transfer_objects[0] = Argument_Nested_Result{command = 0, index = 0}
	cmds, cerr := make([]Command, 2, allocator)
	if cerr != nil {
		return {}, .Alloc_Failed
	}
	commands = cmds
	commands[0] = Command_Split_Coins{
		coin = Argument_Gas_Coin{},
		amounts = split_amounts,
	}
	commands[1] = Command_Transfer_Objects{
		objects = transfer_objects,
		address = Argument_Input{index = 1},
	}
	tx := Transaction_Data{
		kind = Transaction_Kind_Programmable{
			transaction = Programmable_Transaction{
				inputs = inputs,
				commands = commands,
			},
		},
		sender = sender,
		gas_data = Gas_Data{
			payment = payment,
			owner = sender,
			price = gas_price,
			budget = gas_budget,
		},
		expiration = Expiration_None{},
	}
	ok = true
	return tx, .None
}
