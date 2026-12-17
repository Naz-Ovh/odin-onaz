// Program derived addresses (PDAs) per solana-program's Pubkey rules.
//
// create_program_address hashes seeds || program_id || "ProgramDerivedAddress"
// with SHA-256 and rejects results that land on the Ed25519 curve.
// find_program_address appends a one-byte bump seed and tries 255 down to 1.
package solana_core

import "core:crypto/sha2"

@(private)
PDA_MARKER :: "ProgramDerivedAddress"

@(private, require_results)
hash_seeds :: proc(seeds: []string, program_id: Pubkey) -> [32]u8 {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	for seed in seeds {
		sha2.update(&ctx, transmute([]u8)seed)
	}
	pid := ([32]u8)(program_id)
	sha2.update(&ctx, pid[:])
	marker := transmute([]u8)string(PDA_MARKER)
	sha2.update(&ctx, marker)
	digest: [32]u8
	sha2.final(&ctx, digest[:])
	return digest
}

// create_program_address derives a PDA without bump search. Each seed is at
// most 32 bytes and at most 16 seeds are accepted (including an explicit bump
// seed); violations are .Max_Seed_Length_Exceeded. A hash that is on the
// Ed25519 curve is rejected with .Invalid_Seeds.
@(require_results)
create_program_address :: proc(seeds: []string, program_id: Pubkey) -> (Pubkey, Error) {
	if len(seeds) > MAX_SEEDS {
		return {}, .Max_Seed_Length_Exceeded
	}
	for seed in seeds {
		if len(seed) > MAX_SEED_LEN {
			return {}, .Max_Seed_Length_Exceeded
		}
	}
	digest := hash_seeds(seeds, program_id)
	pubkey := Pubkey(digest)
	if pubkey_is_on_curve(pubkey) {
		return {}, .Invalid_Seeds
	}
	return pubkey, .None
}

// find_program_address searches bump seeds from 255 down to 1 and returns the
// first off-curve PDA and its bump. The supplied seeds must leave room for the
// appended bump seed (at most 15 seeds), matching solana-program's documented
// precondition.
@(require_results)
find_program_address :: proc(seeds: []string, program_id: Pubkey) -> (Pubkey, u8, Error) {
	if len(seeds) >= MAX_SEEDS {
		return {}, 0, .Max_Seed_Length_Exceeded
	}
	for seed in seeds {
		if len(seed) > MAX_SEED_LEN {
			return {}, 0, .Max_Seed_Length_Exceeded
		}
	}
	with_bump: [MAX_SEEDS]string
	for seed, i in seeds {
		with_bump[i] = seed
	}
	bump_byte: [1]u8
	for bump := 255; bump >= 1; bump -= 1 {
		bump_byte[0] = u8(bump)
		with_bump[len(seeds)] = string(bump_byte[:])
		address, err := create_program_address(with_bump[:len(seeds) + 1], program_id)
		if err == .None {
			return address, u8(bump), .None
		}
		if err != .Invalid_Seeds {
			return {}, 0, err
		}
	}
	return {}, 0, .Invalid_Seeds
}
