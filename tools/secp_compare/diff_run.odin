package main

import "core:fmt"

DEFAULT_COUNT :: 20000
DEFAULT_SEED :: u64(1)

run_diff_command :: proc(seed: u64, count: int, self_test: bool) -> int {
	if self_test {
		return run_self_test()
	}
	ref_ctx, rerr := reference_init()
	if rerr != .None {
		fmt.eprintfln("diff: reference init failed: %s", error_name(rerr))
		return 1
	}
	defer reference_destroy(&ref_ctx)
	cand_ctx, cerr := candidate_init()
	if cerr != .None {
		fmt.eprintfln("diff: candidate init failed: %s", error_name(cerr))
		return 1
	}
	defer candidate_destroy(&cand_ctx)
	d := Diff_State{ref = ref_ctx, cand = cand_ctx, seed = seed}
	if !run_edges(&d) {
		fmt.eprintfln("diff: FAILED edges seed=%d mismatches=%d", seed, d.mismatches)
		return 1
	}
	if !run_random(&d, count, seed) {
		fmt.eprintfln("diff: FAILED random seed=%d count=%d mismatches=%d", seed, count, d.mismatches)
		return 1
	}
	fmt.printfln("diff: ok seed=%d count=%d mismatches=0", seed, count)
	return 0
}
