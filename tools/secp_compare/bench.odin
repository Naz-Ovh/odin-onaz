package main

import "core:fmt"
import "core:time"

BENCH_ROUNDS :: 31
BENCH_TARGET_NS :: 30_000_000.0

Bench_Kind :: enum {
	Sign,
	Sign_Recoverable,
	Verify,
	Recover,
	Public_Key_Create,
	ECDH,
}

Bench_Entry :: struct {
	kind:  Bench_Kind,
	label: string,
}

BENCH_ENTRIES := [6]Bench_Entry{
	{kind = .Sign, label = "sign"},
	{kind = .Sign_Recoverable, label = "sign_recoverable"},
	{kind = .Verify, label = "verify"},
	{kind = .Recover, label = "recover"},
	{kind = .Public_Key_Create, label = "public_key_create"},
	{kind = .ECDH, label = "ecdh"},
}

Bench_Fixture :: struct {
	ref:      Reference,
	cand:     Candidate,
	key:      Secret_Key,
	key_b:    Secret_Key,
	hash:     [32]u8,
	sig:      Signature,
	rec:      Recoverable_Signature,
	pub_comp: Public_Key_Compressed,
	pub_b:    Public_Key_Compressed,
}

Bench_Stats :: struct {
	best:   f64,
	median: f64,
}

@(private)
bench_mix :: proc(sink: u64, value: u8) -> u64 {
	return (sink * 1099511628211) ~ u64(value)
}

@(private)
bench_batch_ref :: proc(f: ^Bench_Fixture, kind: Bench_Kind, iters: int) -> (ns: i64, sink: u64, errors: int) {
	sink = 0
	errors = 0
	start := time.tick_now()
	switch kind {
	case .Sign:
		for _ in 0 ..< iters {
			out, err := ref_sign(&f.ref, f.hash, f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	case .Sign_Recoverable:
		for _ in 0 ..< iters {
			out, err := ref_sign_recoverable(&f.ref, f.hash, f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out.r[0])
		}
	case .Verify:
		for _ in 0 ..< iters {
			ok := ref_verify(&f.ref, f.hash, f.sig, f.pub_comp[:])
			sink = bench_mix(sink, 1 if ok else 0)
		}
	case .Recover:
		for _ in 0 ..< iters {
			out, err := ref_recover_compressed(&f.ref, f.hash, f.rec)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	case .Public_Key_Create:
		for _ in 0 ..< iters {
			out, err := ref_public_key_create_compressed(&f.ref, f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	case .ECDH:
		for _ in 0 ..< iters {
			out, err := ref_ecdh(&f.ref, f.pub_b[:], f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	}
	ns = i64(time.tick_diff(start, time.tick_now()))
	return ns, sink, errors
}

@(private)
bench_batch_cand :: proc(f: ^Bench_Fixture, kind: Bench_Kind, iters: int) -> (ns: i64, sink: u64, errors: int) {
	sink = 0
	errors = 0
	start := time.tick_now()
	switch kind {
	case .Sign:
		for _ in 0 ..< iters {
			out, err := cand_sign(&f.cand, f.hash, f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	case .Sign_Recoverable:
		for _ in 0 ..< iters {
			out, err := cand_sign_recoverable(&f.cand, f.hash, f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out.r[0])
		}
	case .Verify:
		for _ in 0 ..< iters {
			ok := cand_verify(&f.cand, f.hash, f.sig, f.pub_comp[:])
			sink = bench_mix(sink, 1 if ok else 0)
		}
	case .Recover:
		for _ in 0 ..< iters {
			out, err := cand_recover_compressed(&f.cand, f.hash, f.rec)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	case .Public_Key_Create:
		for _ in 0 ..< iters {
			out, err := cand_public_key_create_compressed(&f.cand, f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	case .ECDH:
		for _ in 0 ..< iters {
			out, err := cand_ecdh(&f.cand, f.pub_b[:], f.key)
			if err != .None {
				errors += 1
			}
			sink = bench_mix(sink, out[0])
		}
	}
	ns = i64(time.tick_diff(start, time.tick_now()))
	return ns, sink, errors
}

@(private)
bench_stats :: proc(samples: [BENCH_ROUNDS]i64, iters: int) -> Bench_Stats {
	values: [BENCH_ROUNDS]f64
	for i in 0 ..< BENCH_ROUNDS {
		values[i] = f64(samples[i]) / f64(iters)
	}
	best := values[0]
	for i in 1 ..< BENCH_ROUNDS {
		if values[i] < best {
			best = values[i]
		}
	}
	sorted := values
	for i in 1 ..< BENCH_ROUNDS {
		v := sorted[i]
		j := i
		for j > 0 && sorted[j - 1] > v {
			sorted[j] = sorted[j - 1]
			j -= 1
		}
		sorted[j] = v
	}
	return Bench_Stats{best = best, median = sorted[BENCH_ROUNDS / 2]}
}

@(private)
bench_init_fixture :: proc(f: ^Bench_Fixture) -> bool {
	rng := rand_new(0x5ec9256b)
	f.key = rand_scalar(&rng)
	f.key_b = rand_scalar(&rng)
	f.hash = rand_hash(&rng)
	ref_ctx, rerr := reference_init()
	if rerr != .None {
		return false
	}
	f.ref = ref_ctx
	cand_ctx, cerr := candidate_init()
	if cerr != .None {
		reference_destroy(&f.ref)
		return false
	}
	f.cand = cand_ctx
	pub, perr := ref_public_key_create_compressed(&f.ref, f.key)
	if perr != .None {
		return false
	}
	f.pub_comp = pub
	pub_b, b_err := ref_public_key_create_compressed(&f.ref, f.key_b)
	if b_err != .None {
		return false
	}
	f.pub_b = pub_b
	sig, serr := ref_sign(&f.ref, f.hash, f.key)
	if serr != .None {
		return false
	}
	f.sig = sig
	rec, rec_err := ref_sign_recoverable(&f.ref, f.hash, f.key)
	if rec_err != .None {
		return false
	}
	f.rec = rec
	return true
}

run_bench :: proc() -> int {
	f: Bench_Fixture
	if !bench_init_fixture(&f) {
		fmt.eprintln("bench: fixture setup failed")
		return 1
	}
	defer reference_destroy(&f.ref)
	defer candidate_destroy(&f.cand)
	all_ok := true
	for entry in BENCH_ENTRIES {
		// Warm up both sides and calibrate a batch size near the target duration.
		_, _, warm_ref_err := bench_batch_ref(&f, entry.kind, 32)
		_, _, warm_cand_err := bench_batch_cand(&f, entry.kind, 32)
		if warm_ref_err != 0 || warm_cand_err != 0 {
			fmt.eprintfln("bench: %s warmup reported an error", entry.label)
			return 1
		}
		cal_ns, _, cal_errs := bench_batch_ref(&f, entry.kind, 64)
		if cal_errs != 0 || cal_ns <= 0 {
			fmt.eprintfln("bench: %s calibration failed", entry.label)
			return 1
		}
		per_op := f64(cal_ns) / 64.0
		iters := int(BENCH_TARGET_NS / per_op)
		if iters < 16 {
			iters = 16
		}
		if iters > 200_000 {
			iters = 200_000
		}
		ref_samples: [BENCH_ROUNDS]i64
		cand_samples: [BENCH_ROUNDS]i64
		ref_sink: u64 = 0
		cand_sink: u64 = 0
		for r in 0 ..< BENCH_ROUNDS {
			ref_ns: i64
			cand_ns: i64
			ref_batch_sink: u64
			cand_batch_sink: u64
			ref_errs: int
			cand_errs: int
			if r % 2 == 0 {
				ref_ns, ref_batch_sink, ref_errs = bench_batch_ref(&f, entry.kind, iters)
				cand_ns, cand_batch_sink, cand_errs = bench_batch_cand(&f, entry.kind, iters)
			} else {
				cand_ns, cand_batch_sink, cand_errs = bench_batch_cand(&f, entry.kind, iters)
				ref_ns, ref_batch_sink, ref_errs = bench_batch_ref(&f, entry.kind, iters)
			}
			if ref_errs != 0 || cand_errs != 0 {
				fmt.eprintfln("bench: %s reported an error in round %d", entry.label, r)
				return 1
			}
			ref_samples[r] = ref_ns
			cand_samples[r] = cand_ns
			ref_sink = (ref_sink << 1) ~ ref_batch_sink
			cand_sink = (cand_sink << 1) ~ cand_batch_sink
		}
		if ref_sink != cand_sink {
			fmt.eprintfln("bench: %s result mismatch", entry.label)
			all_ok = false
			continue
		}
		ref_stats := bench_stats(ref_samples, iters)
		cand_stats := bench_stats(cand_samples, iters)
		fmt.printfln(
			"bench %-18s rounds=%d iters=%-6d C best=%9.1f ns med=%9.1f ns  cand best=%9.1f ns med=%9.1f ns  ratio best=%.3f median=%.3f  sink=%016x",
			entry.label,
			BENCH_ROUNDS,
			iters,
			ref_stats.best,
			ref_stats.median,
			cand_stats.best,
			cand_stats.median,
			cand_stats.best / ref_stats.best,
			cand_stats.median / ref_stats.median,
			cand_sink,
		)
	}
	if !all_ok {
		return 1
	}
	fmt.println("bench: ok")
	return 0
}
