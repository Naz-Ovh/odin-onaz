package main

// Explicit known-good control flow for the constant-time package.
// Each entry names the procedure, the kind of flagged instruction and the
// exact expected count for each optimization. Any new branch, division or
// variable-indexed access changes a count or has no entry, and fails.

Allow_Entry :: struct {
	name:        string,
	kind:        Finding_Kind,
	speed_count: int,
	size_count:  int,
	reason:      string,
}

Public_Entry :: struct {
	name:   string,
	reason: string,
}

// Verification-only procedures that operate on public data. C's ecmult path is
// variable time in public scalars and points, so these symbols are reported
// separately instead of being treated as constant-time procedures.
PUBLIC_PROCEDURES :: []Public_Entry{
	{
		name = "ecmult",
		reason = "verification-only double-scalar multiplication; branches and table indices follow public scalars and points",
	},
	{
		name = "ecmult_wnaf",
		reason = "verification wNAF encoder; branches and indexed writes follow public scalar bits and loop positions",
	},
	{
		name = "ecmult_odd_multiples_table",
		reason = "verification table precompute for a public point; loop indices are public table positions",
	},
	{
		name = "ecmult_table_get_ge",
		reason = "verification wNAF table reader; branch and index depend on the public wNAF digit",
	},
	{
		name = "ecmult_table_get_ge_lambda",
		reason = "verification endomorphism table reader; branch and indices depend on the public wNAF digit",
	},
	{
		name = "ecmult_table_get_ge_storage",
		reason = "verification storage table reader; branch and index depend on the public wNAF digit",
	},
}

ALLOWLIST :: []Allow_Entry{
	{
		name = "fe_sqrt",
		kind = .Jump,
		speed_count = 11,
		size_count = 11,
		reason = "11 fixed public loops in the sqrt addition chain (field.odin:462-514)",
	},
	{
		name = "modinv64_divsteps_59",
		kind = .Jump,
		speed_count = 1,
		size_count = 1,
		reason = "fixed 59-iteration divsteps loop (modinv64.odin:97)",
	},
	{
		name = "modinv64",
		kind = .Jump,
		speed_count = 2,
		size_count = 1,
		reason = "fixed 10-iteration outer loop (modinv64.odin:351); speed also inlines the fixed 59-iteration inner loop",
	},
	{
		name = "modinv64_update_de_62",
		kind = .Jump,
		speed_count = 3,
		size_count = 3,
		reason = "public modulus limb zero checks (modinv64.odin:218,229,240); modulus is public, not secret",
	},
	{
		name = "sc_get_bits_limb32",
		kind = .Indexed,
		speed_count = 1,
		size_count = 1,
		reason = "limb index comes from a public bit position, never from the scalar",
	},
	{
		name = "_sc_read_be64",
		kind = .Indexed,
		speed_count = 1,
		size_count = 1,
		reason = "force_inline helper called only with constant offsets 0, 8, 16, 24 (scalar.odin:70)",
	},
	{
		name = "_sc_write_be64",
		kind = .Indexed,
		speed_count = 1,
		size_count = 1,
		reason = "force_inline helper called only with constant offsets 0, 8, 16, 24 (scalar.odin:82)",
	},
	{
		name = "_ecmult_const_table_get_ge",
		kind = .Jump,
		speed_count = 1,
		size_count = 1,
		reason = "fixed 16-entry comb scan loop; loop position is public (ecmult_const.odin:38)",
	},
	{
		name = "_ecmult_const_table_get_ge",
		kind = .Indexed,
		speed_count = 10,
		size_count = 10,
		reason = "table index is the public loop counter 1..<16 and fixed pre[m] offsets; secret selects via cmov (ecmult_const.odin:38)",
	},
	{
		name = "ecmult_const",
		kind = .Jump,
		speed_count = 6,
		size_count = 8,
		reason = "public point-infinity guard and fixed 26-group loops; scalar bits are read as positions only (ecmult_const.odin:64)",
	},
	{
		name = "ecmult_const",
		kind = .Indexed,
		speed_count = 17,
		size_count = 17,
		reason = "fixed 16-entry pre_a/pre_a_lam reads at public loop positions; group bits select via cmov (ecmult_const.odin:65)",
	},
	{
		name = "_ecmult_gen_gej",
		kind = .Jump,
		speed_count = 4,
		size_count = 6,
		reason = "fixed comb_off/block/tooth/index loop counters are public positions, not scalar bits (ecmult_gen.odin:68)",
	},
	{
		name = "_ecmult_gen_gej",
		kind = .Indexed,
		speed_count = 10,
		size_count = 7,
		reason = "recoded word and table offsets depend only on public comb loop counters; scalar bits are selected via cmov (ecmult_gen.odin:68)",
	},
	{
		name = "_ecmult_gen_scalar_diff",
		kind = .Jump,
		speed_count = 1,
		size_count = 1,
		reason = "fixed COMB_BITS-1 doubling loop; the counter is a public loop position (ecmult_gen.odin:32)",
	},
	{
		name = "ge_table_set_globalz",
		kind = .Jump,
		speed_count = 4,
		size_count = 4,
		reason = "fixed descending loop over the public table length (group.odin:199)",
	},
	{
		name = "ge_table_set_globalz",
		kind = .Indexed,
		speed_count = 15,
		size_count = 5,
		reason = "table index is the public loop position; coordinates are public point data (group.odin:199)",
	},
}
