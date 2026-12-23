package main

import "core:fmt"

Self_Fixture :: struct {
	key:        Secret_Key,
	key_two:    Secret_Key,
	tweak:      [32]u8,
	hash:       [32]u8,
	pub_comp:   Public_Key_Compressed,
	pub_uncomp: Public_Key_Uncompressed,
	pub_two:    Public_Key_Compressed,
	sig:        Signature,
	rec:        Recoverable_Signature,
}

@(private)
SELF_TEST_OPS := [19]Op{
	.Secret_Key_Verify,
	.Public_Key_Create_Compressed,
	.Public_Key_Create_Uncompressed,
	.Public_Key_Create_XY,
	.Public_Key_Compress,
	.Public_Key_Decompress,
	.Public_Key_Verify,
	.Secret_Key_Tweak_Add,
	.Public_Key_Tweak_Add,
	.Sign,
	.Verify,
	.Sign_Recoverable,
	.Recover_Compressed,
	.Recover_Compressed_Allow_High_S,
	.Recover_Uncompressed,
	.Recover_Uncompressed_Allow_High_S,
	.Recover_XY,
	.Recover_XY_Allow_High_S,
	.ECDH,
}

@(private)
init_self_fixture :: proc(d: ^Diff_State) -> (Self_Fixture, bool) {
	f: Self_Fixture
	f.key[31] = 1
	f.key_two[31] = 5
	f.tweak[31] = 3
	for i in 0 ..< 32 {
		f.hash[i] = u8((i * 11 + 5) & 0xff)
	}
	var_comp, cerr := ref_public_key_create_compressed(&d.ref, f.key)
	if cerr != .None {
		return {}, false
	}
	f.pub_comp = var_comp
	var_uncomp, uerr := ref_public_key_create_uncompressed(&d.ref, f.key)
	if uerr != .None {
		return {}, false
	}
	f.pub_uncomp = var_uncomp
	var_two, terr := ref_public_key_create_compressed(&d.ref, f.key_two)
	if terr != .None {
		return {}, false
	}
	f.pub_two = var_two
	var_sig, serr := ref_sign(&d.ref, f.hash, f.key)
	if serr != .None {
		return {}, false
	}
	f.sig = var_sig
	var_rec, rerr := ref_sign_recoverable(&d.ref, f.hash, f.key)
	if rerr != .None {
		return {}, false
	}
	f.rec = var_rec
	return f, true
}

@(private)
run_selftest_case :: proc(d: ^Diff_State, op: Op, f: Self_Fixture) -> bool {
	pc := f.pub_comp
	pu := f.pub_uncomp
	pt := f.pub_two
	switch op {
	case .None:
		return false
	case .Secret_Key_Verify:
		return check_secret_key_verify(d, f.key, true, true)
	case .Public_Key_Create_Compressed:
		_, ok := check_create_compressed(d, f.key, .None, true)
		return ok
	case .Public_Key_Create_Uncompressed:
		_, ok := check_create_uncompressed(d, f.key, .None, true)
		return ok
	case .Public_Key_Create_XY:
		_, ok := check_create_xy(d, f.key, .None, true)
		return ok
	case .Public_Key_Compress:
		_, ok := check_compress(d, pc[:], .None, true)
		return ok
	case .Public_Key_Decompress:
		_, ok := check_decompress(d, pu[:], .None, true)
		return ok
	case .Public_Key_Verify:
		return check_public_key_verify(d, pc[:], true, true)
	case .Secret_Key_Tweak_Add:
		_, ok := check_seckey_tweak(d, f.key, f.tweak, .None, true)
		return ok
	case .Public_Key_Tweak_Add:
		_, ok := check_pubkey_tweak(d, f.pub_comp, f.tweak, .None, true)
		return ok
	case .Sign:
		_, ok := check_sign(d, f.hash, f.key, .None, true)
		return ok
	case .Verify:
		return check_verify(d, f.hash, f.sig, pc[:], true, true)
	case .Sign_Recoverable:
		_, ok := check_sign_recoverable(d, f.hash, f.key, .None, true)
		return ok
	case .Recover_Compressed:
		_, ok := check_recover_compressed(d, f.hash, f.rec, .None, true)
		return ok
	case .Recover_Compressed_Allow_High_S:
		_, ok := check_recover_compressed_high(d, f.hash, f.rec, .None, true)
		return ok
	case .Recover_Uncompressed:
		_, ok := check_recover_uncompressed(d, f.hash, f.rec, .None, true)
		return ok
	case .Recover_Uncompressed_Allow_High_S:
		_, ok := check_recover_uncompressed_high(d, f.hash, f.rec, .None, true)
		return ok
	case .Recover_XY:
		_, ok := check_recover_xy(d, f.hash, f.rec, .None, true)
		return ok
	case .Recover_XY_Allow_High_S:
		_, ok := check_recover_xy_high(d, f.hash, f.rec, .None, true)
		return ok
	case .ECDH:
		_, ok := check_ecdh(d, pt[:], f.key, .None, true)
		return ok
	}
	return false
}

run_self_test :: proc() -> int {
	ref_ctx, rerr := reference_init()
	if rerr != .None {
		fmt.eprintfln("self-test: reference init failed: %s", error_name(rerr))
		return 1
	}
	defer reference_destroy(&ref_ctx)
	cand_ctx, cerr := candidate_init()
	if cerr != .None {
		fmt.eprintfln("self-test: candidate init failed: %s", error_name(cerr))
		return 1
	}
	defer candidate_destroy(&cand_ctx)
	d := Diff_State{ref = ref_ctx, cand = cand_ctx, suppress = true}
	fixture, ok := init_self_fixture(&d)
	if !ok {
		fmt.eprintln("self-test: cannot build fixtures")
		return 1
	}
	candidate_corrupt_op = .None
	for op in SELF_TEST_OPS {
		d.mismatches = 0
		passed := run_selftest_case(&d, op, fixture)
		if !passed || d.mismatches != 0 {
			fmt.eprintfln("self-test: baseline check failed for %s", op_name(op))
			return 1
		}
	}
	caught: int = 0
	for op in SELF_TEST_OPS {
		candidate_corrupt_op = op
		d.mismatches = 0
		passed := run_selftest_case(&d, op, fixture)
		candidate_corrupt_op = .None
		if !passed && d.mismatches > 0 {
			caught += 1
		} else {
			fmt.eprintfln("self-test: corruption was not caught for %s", op_name(op))
		}
	}
	if caught != len(SELF_TEST_OPS) {
		fmt.eprintfln("self-test: caught %d/%d corruptions", caught, len(SELF_TEST_OPS))
		return 1
	}
	fmt.printfln("self-test: caught %d/%d corruptions", caught, len(SELF_TEST_OPS))
	return 0
}
