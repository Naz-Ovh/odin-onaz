// Instruction builders for Solana built-in programs and common SPL helpers.
//
// System instructions are bincode-encoded with a u32 little-endian variant
// tag; ComputeBudget instructions are Borsh-encoded with a u8 tag. SPL Token
// instructions start with a u8 token tag. Program ids and layouts follow
// solana-program, solana-compute-budget-interface and spl-token-interface.
package solana_core

// System program helpers

// system_transfer creates a System Transfer instruction moving lamports from
// from to to. from signs and is writable; to is writable.
@(require_results)
system_transfer :: proc(
	from, to: Pubkey,
	lamports: u64,
	allocator := context.allocator,
) -> (Instruction, Error) {
	data: [12]u8
	put_u32_le(data[0:4], 2)
	put_u64_le(data[4:12], lamports)
	metas := [2]Account_Meta{
		{pubkey = from, is_signer = true, is_writable = true},
		{pubkey = to, is_signer = false, is_writable = true},
	}
	return new_instruction(SYSTEM_PROGRAM_ID, metas[:], data[:], allocator)
}

// transfer is the short alias of system_transfer.
@(require_results)
transfer :: proc(
	from, to: Pubkey,
	lamports: u64,
	allocator := context.allocator,
) -> (Instruction, Error) {
	return system_transfer(from, to, lamports, allocator)
}

// system_create_account creates a System CreateAccount instruction. Both from
// and the new account to are writable signers; the 52-byte payload carries
// lamports, space and owner.
@(require_results)
system_create_account :: proc(
	from, to: Pubkey,
	lamports, space: u64,
	owner: Pubkey,
	allocator := context.allocator,
) -> (Instruction, Error) {
	data: [52]u8
	put_u32_le(data[0:4], 0)
	put_u64_le(data[4:12], lamports)
	put_u64_le(data[12:20], space)
	owner_raw := ([PUBKEY_BYTES]u8)(owner)
	copy(data[20:52], owner_raw[:])
	metas := [2]Account_Meta{
		{pubkey = from, is_signer = true, is_writable = true},
		{pubkey = to, is_signer = true, is_writable = true},
	}
	return new_instruction(SYSTEM_PROGRAM_ID, metas[:], data[:], allocator)
}

// create_account is the short alias of system_create_account.
@(require_results)
create_account :: proc(
	from, to: Pubkey,
	lamports, space: u64,
	owner: Pubkey,
	allocator := context.allocator,
) -> (Instruction, Error) {
	return system_create_account(from, to, lamports, space, owner, allocator)
}

// system_advance_nonce_account creates a System AdvanceNonceAccount
// instruction. Accounts are the nonce account (writable), the recent
// blockhashes sysvar (readonly), and the nonce authority (readonly signer).
@(require_results)
system_advance_nonce_account :: proc(
	nonce_account, authorized: Pubkey,
	allocator := context.allocator,
) -> (Instruction, Error) {
	data: [4]u8
	put_u32_le(data[:], 4)
	metas := [3]Account_Meta{
		{pubkey = nonce_account, is_signer = false, is_writable = true},
		{pubkey = RECENT_BLOCKHASHES_SYSVAR_ID, is_signer = false, is_writable = false},
		{pubkey = authorized, is_signer = true, is_writable = false},
	}
	return new_instruction(SYSTEM_PROGRAM_ID, metas[:], data[:], allocator)
}

// advance_nonce_account is the short alias of system_advance_nonce_account.
@(require_results)
advance_nonce_account :: proc(
	nonce_account, authorized: Pubkey,
	allocator := context.allocator,
) -> (Instruction, Error) {
	return system_advance_nonce_account(nonce_account, authorized, allocator)
}

// ComputeBudget program helpers

// set_compute_unit_limit creates a ComputeBudget SetComputeUnitLimit
// instruction (Borsh tag 2 followed by the u32 little-endian limit).
@(require_results)
set_compute_unit_limit :: proc(
	units: u32,
	allocator := context.allocator,
) -> (Instruction, Error) {
	data: [5]u8
	data[0] = 2
	put_u32_le(data[1:5], units)
	return new_instruction(COMPUTE_BUDGET_PROGRAM_ID, nil, data[:], allocator)
}

// set_compute_unit_price creates a ComputeBudget SetComputeUnitPrice
// instruction (Borsh tag 3 followed by the u64 little-endian micro-lamports).
@(require_results)
set_compute_unit_price :: proc(
	micro_lamports: u64,
	allocator := context.allocator,
) -> (Instruction, Error) {
	data: [9]u8
	data[0] = 3
	put_u64_le(data[1:9], micro_lamports)
	return new_instruction(COMPUTE_BUDGET_PROGRAM_ID, nil, data[:], allocator)
}

// Memo program helper

// memo creates a Memo instruction with the raw memo bytes as instruction data
// and each supplied public key as a readonly signer account.
@(require_results)
memo :: proc(
	memo_data: []u8,
	signer_pubkeys: []Pubkey = nil,
	allocator := context.allocator,
) -> (Instruction, Error) {
	return new_instruction_signed(MEMO_PROGRAM_ID, nil, signer_pubkeys, memo_data, allocator)
}

// SPL Token helper

// spl_token_transfer_checked creates an SPL Token TransferChecked instruction
// (tag 12, u64 little-endian amount, u8 decimals). Accounts are source
// (writable), mint (readonly), destination (writable), authority (readonly
// signer when no extra signers are provided), followed by any multisig signer
// public keys as readonly signers.
@(require_results)
spl_token_transfer_checked :: proc(
	source, mint, destination, authority: Pubkey,
	amount: u64,
	decimals: u8,
	signer_pubkeys: []Pubkey = nil,
	token_program_id := SPL_TOKEN_PROGRAM_ID,
	allocator := context.allocator,
) -> (Instruction, Error) {
	data: [10]u8
	data[0] = 12
	put_u64_le(data[1:9], amount)
	data[9] = decimals
	base := [4]Account_Meta{
		{pubkey = source, is_signer = false, is_writable = true},
		{pubkey = mint, is_signer = false, is_writable = false},
		{pubkey = destination, is_signer = false, is_writable = true},
		{pubkey = authority, is_signer = len(signer_pubkeys) == 0, is_writable = false},
	}
	return new_instruction_signed(token_program_id, base[:], signer_pubkeys, data[:], allocator)
}

// transfer_checked is the short alias of spl_token_transfer_checked.
@(require_results)
transfer_checked :: proc(
	source, mint, destination, authority: Pubkey,
	amount: u64,
	decimals: u8,
	signer_pubkeys: []Pubkey = nil,
	token_program_id := SPL_TOKEN_PROGRAM_ID,
	allocator := context.allocator,
) -> (Instruction, Error) {
	return spl_token_transfer_checked(
		source, mint, destination, authority,
		amount, decimals, signer_pubkeys, token_program_id, allocator,
	)
}

// get_associated_token_address_with_program_id derives the associated token
// account for wallet and mint under token_program_id:
// find_program_address([wallet, token_program_id, mint], ATA program).
@(require_results)
get_associated_token_address_and_bump_with_program_id :: proc(
	wallet, mint, token_program_id: Pubkey,
) -> (Pubkey, u8, Error) {
	wallet_raw := ([PUBKEY_BYTES]u8)(wallet)
	token_raw := ([PUBKEY_BYTES]u8)(token_program_id)
	mint_raw := ([PUBKEY_BYTES]u8)(mint)
	seeds := [3]string{
		string(wallet_raw[:]),
		string(token_raw[:]),
		string(mint_raw[:]),
	}
	return find_program_address(seeds[:], ASSOCIATED_TOKEN_PROGRAM_ID)
}

// get_associated_token_address_with_program_id derives the associated token
// account for a specific token program (for example SPL Token or Token-2022).
@(require_results)
get_associated_token_address_with_program_id :: proc(
	wallet, mint, token_program_id: Pubkey,
) -> (Pubkey, Error) {
	address, _, err := get_associated_token_address_and_bump_with_program_id(
		wallet, mint, token_program_id,
	)
	return address, err
}

// get_associated_token_address derives the SPL Token associated token account
// for wallet and mint.
@(require_results)
get_associated_token_address :: proc(wallet, mint: Pubkey) -> (Pubkey, Error) {
	return get_associated_token_address_with_program_id(wallet, mint, SPL_TOKEN_PROGRAM_ID)
}
