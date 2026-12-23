package main

import "base:intrinsics"
import "onaz:crypto/nsecp256k1"

sc_value :: #force_inline proc(a: ^nsecp256k1.Sc) -> u64 {
	return a.d[0] ~ a.d[1] ~ a.d[2] ~ a.d[3]
}

Sc_Pair_Input :: struct {
	a: nsecp256k1.Sc,
	b: nsecp256k1.Sc,
}

bench_sc_mul :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x082EFA98EC4E6C89)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]Sc_Pair_Input, total, context.allocator)
	defer delete(inputs)
	fixed_a := fixed_sc()
	fixed_b := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = Sc_Pair_Input{a = fixed_a, b = fixed_b}
		} else {
			inputs[i] = Sc_Pair_Input{a = random_sc(&rng), b = random_sc(&rng)}
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		result: nsecp256k1.Sc
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.sc_mul(&result, &cur.a, &cur.b)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= sc_value(&result)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

bench_sc_add :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x452821E638D01377)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]Sc_Pair_Input, total, context.allocator)
	defer delete(inputs)
	fixed_a := fixed_sc()
	fixed_b := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = Sc_Pair_Input{a = fixed_a, b = fixed_b}
		} else {
			inputs[i] = Sc_Pair_Input{a = random_sc(&rng), b = random_sc(&rng)}
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		result: nsecp256k1.Sc
		overflow := false
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		overflow = nsecp256k1.sc_add(&result, &cur.a, &cur.b)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= sc_value(&result) ~ (overflow ? 1 : 0)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

bench_sc_negate :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0xBE5466CF34E90C6C)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]nsecp256k1.Sc, total, context.allocator)
	defer delete(inputs)
	fixed := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = fixed
		} else {
			inputs[i] = random_sc(&rng)
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		result: nsecp256k1.Sc
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.sc_negate(&result, &cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= sc_value(&result)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

bench_sc_is_high :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0xC0AC29B7C97C50DD)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]nsecp256k1.Sc, total, context.allocator)
	defer delete(inputs)
	fixed := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = fixed
		} else {
			inputs[i] = random_sc(&rng)
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		high := false
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		high = nsecp256k1.sc_is_high(&cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= (high ? 1 : 0)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

Sc_Cond_Input :: struct {
	r:    nsecp256k1.Sc,
	flag: u8,
}

bench_sc_cond_negate :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x3F84D5B5B5470917)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]Sc_Cond_Input, total, context.allocator)
	defer delete(inputs)
	fixed_r := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = Sc_Cond_Input{r = fixed_r, flag = 0}
		} else {
			inputs[i] = Sc_Cond_Input{r = random_sc(&rng), flag = u8(rng_next(&rng) & 1)}
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		sign_code := 0
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		sign_code = nsecp256k1.sc_cond_negate(&cur.r, int(cur.flag))
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= sc_value(&cur.r) ~ u64(sign_code)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

bench_sc_split_lambda :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x9216D5D98979FB1B)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]nsecp256k1.Sc, total, context.allocator)
	defer delete(inputs)
	fixed := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = fixed
		} else {
			inputs[i] = random_sc(&rng)
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		r1: nsecp256k1.Sc
		r2: nsecp256k1.Sc
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.sc_split_lambda(&r1, &r2, &cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= sc_value(&r1) ~ sc_value(&r2)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

bench_sc_inverse :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0xD1310BA698DFB5AC)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]nsecp256k1.Sc, total, context.allocator)
	defer delete(inputs)
	fixed := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = fixed
		} else {
			inputs[i] = random_sc(&rng)
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		result: nsecp256k1.Sc
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.sc_inverse(&result, &cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= sc_value(&result)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

bench_sc_inverse_var :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x2FFD72DBD01ADFB7)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]nsecp256k1.Sc, total, context.allocator)
	defer delete(inputs)
	fixed := fixed_sc()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = fixed
		} else {
			inputs[i] = random_sc(&rng)
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		result: nsecp256k1.Sc
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.sc_inverse_var(&result, &cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= sc_value(&result)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}
