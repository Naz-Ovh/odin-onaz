package main

import "core:fmt"

run_vectors :: proc() -> int {
	ref_ctx, rerr := reference_init()
	if rerr != .None {
		fmt.eprintfln("vectors: reference init failed: %s", error_name(rerr))
		return 1
	}
	defer reference_destroy(&ref_ctx)
	cand_ctx, cerr := candidate_init()
	if cerr != .None {
		fmt.eprintfln("vectors: candidate init failed: %s", error_name(cerr))
		return 1
	}
	defer candidate_destroy(&cand_ctx)
	d := Diff_State{ref = ref_ctx, cand = cand_ctx, seed = 0}
	ecdsa_failed := run_ecdsa_vectors(&d)
	ecdh_failed := run_ecdh_vectors(&d)
	if ecdsa_failed != 0 || ecdh_failed != 0 || d.mismatches != 0 {
		fmt.eprintfln("vectors: FAILED mismatches=%d", d.mismatches)
		return 1
	}
	fmt.println("vectors: ok")
	return 0
}
