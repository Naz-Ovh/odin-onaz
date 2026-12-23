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
}
