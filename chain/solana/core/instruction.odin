// Instructions and account metadata.
//
// An Instruction borrows nothing inherently, but instructions built by this
// package allocate their accounts and data with the supplied allocator;
// release them with instruction_destroy. message_compile and
// transaction_new copy everything they need, so an Instruction may be freed
// immediately after compiling.
package solana_core

// Account_Meta describes how an instruction uses one account.
Account_Meta :: struct {
	pubkey:      Pubkey,
	is_signer:   bool,
	is_writable: bool,
}

// Instruction is one program invocation before message compilation.
Instruction :: struct {
	program_id: Pubkey,
	accounts:   []Account_Meta,
	data:       []u8,
}

// instruction_destroy releases the accounts and data owned by ix and zeroes
// it. Safe on nil and on a zero Instruction.
instruction_destroy :: proc(ix: ^Instruction, allocator := context.allocator) {
	if ix == nil {
		return
	}
	delete(ix.accounts, allocator)
	delete(ix.data, allocator)
	ix^ = {}
}

@(private = "package", require_results)
new_instruction_signed :: proc(
	program_id: Pubkey,
	base: []Account_Meta,
	signers: []Pubkey,
	data: []u8,
	allocator := context.allocator,
) -> (Instruction, Error) {
	if len(signers) > max(int) - len(base) {
		return {}, .Alloc_Failed
	}
	total := len(base) + len(signers)
	out := Instruction{program_id = program_id}
	if total > 0 {
		accounts, aerr := make([]Account_Meta, total, allocator)
		if aerr != nil {
			return {}, .Alloc_Failed
		}
		copy(accounts[:len(base)], base)
		for signer, i in signers {
			accounts[len(base) + i] = Account_Meta{
				pubkey = signer,
				is_signer = true,
				is_writable = false,
			}
		}
		out.accounts = accounts
	}
	if len(data) > 0 {
		payload, derr := make([]u8, len(data), allocator)
		if derr != nil {
			delete(out.accounts, allocator)
			return {}, .Alloc_Failed
		}
		copy(payload, data)
		out.data = payload
	}
	return out, .None
}

@(private = "package", require_results)
new_instruction :: proc(
	program_id: Pubkey,
	accounts: []Account_Meta,
	data: []u8,
	allocator := context.allocator,
) -> (Instruction, Error) {
	return new_instruction_signed(program_id, accounts, nil, data, allocator)
}

@(private)
put_u32_le :: proc(dst: []u8, value: u32) {
	dst[0] = u8(value)
	dst[1] = u8(value >> 8)
	dst[2] = u8(value >> 16)
	dst[3] = u8(value >> 24)
}

@(private)
put_u64_le :: proc(dst: []u8, value: u64) {
	for i in 0 ..< 8 {
		dst[i] = u8(value >> uint(i * 8))
	}
}
