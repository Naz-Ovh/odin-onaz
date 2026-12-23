package main

import "base:intrinsics"
import "onaz:crypto/nsecp256k1"

fe_value :: #force_inline proc(a: ^nsecp256k1.Fe) -> u64 {
	return a.n[0] ~ a.n[1] ~ a.n[2] ~ a.n[3] ~ a.n[4]
}

bench_fe_normalize :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x243F6A8885A308D3)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]nsecp256k1.Fe, total, context.allocator)
	defer delete(inputs)
	fixed := fixed_fe()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = fixed
		} else {
			inputs[i] = random_fe(&rng)
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.fe_normalize(&cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= fe_value(&cur)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

Fe_Mul_Input :: struct {
	a: nsecp256k1.Fe,
	b: nsecp256k1.Fe,
}

bench_fe_mul :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x13198A2E03707344)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]Fe_Mul_Input, total, context.allocator)
	defer delete(inputs)
	fixed_a := fixed_fe()
	fixed_b := fixed_fe()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = Fe_Mul_Input{a = fixed_a, b = fixed_b}
		} else {
			inputs[i] = Fe_Mul_Input{a = random_fe(&rng), b = random_fe(&rng)}
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		result: nsecp256k1.Fe
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.fe_mul(&result, &cur.a, &cur.b)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= fe_value(&result)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

Fe_Cmov_Input :: struct {
	r:    nsecp256k1.Fe,
	a:    nsecp256k1.Fe,
	flag: u8,
}

bench_fe_cmov :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0xA4093822299F31D0)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]Fe_Cmov_Input, total, context.allocator)
	defer delete(inputs)
	fixed_r := fixed_fe()
	fixed_a := fixed_fe()
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = Fe_Cmov_Input{r = fixed_r, a = fixed_a, flag = 0}
		} else {
			inputs[i] = Fe_Cmov_Input{
				r = random_fe(&rng),
				a = random_fe(&rng),
				flag = u8(rng_next(&rng) & 1),
			}
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.fe_cmov(&cur.r, &cur.a, int(cur.flag))
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= fe_value(&cur.r)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}
