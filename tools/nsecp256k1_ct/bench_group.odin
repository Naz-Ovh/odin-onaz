package main

import "base:intrinsics"
import "onaz:crypto/nsecp256k1"

gej_value :: #force_inline proc(p: ^nsecp256k1.Gej) -> u64 {
	return p.x.n[0] ~ p.y.n[1] ~ p.z.n[2] ~ u64(int(p.infinity))
}

bench_fe_inv :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x6A09E667F3BCC908)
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
		nsecp256k1.fe_inv(&cur, &cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= fe_value(&cur)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

Gen_Point_Input :: struct {
	a: nsecp256k1.Gej,
	b: nsecp256k1.Ge,
}

make_point_pool :: proc(rng: ^Rng) -> (gejs: [256]nsecp256k1.Gej, ges: [256]nsecp256k1.Ge) {
	for i in 0 ..< 256 {
		for {
			x := random_fe(rng)
			odd := int(rng_next(rng) & 1)
			ok := nsecp256k1.ge_set_xo_var(&ges[i], &x, odd)
			if ok {
				break
			}
		}
		nsecp256k1.gej_set_ge(&gejs[i], &ges[i])
	}
	return gejs, ges
}

bench_gej_add_ge :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0xBB67AE8584CAA73B)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]Gen_Point_Input, total, context.allocator)
	defer delete(inputs)
	pool_gejs, pool_ges := make_point_pool(&rng)
	fixed_a: nsecp256k1.Gej
	g := nsecp256k1.GE_G
	nsecp256k1.gej_set_ge(&fixed_a, &g)
	fixed_b := g
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = Gen_Point_Input{a = fixed_a, b = fixed_b}
		} else {
			idx := int(rng_next(&rng) & 255)
			inputs[i] = Gen_Point_Input{a = pool_gejs[idx], b = pool_ges[idx]}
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
		nsecp256k1.gej_add_ge(&cur.a, &cur.a, &cur.b)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= gej_value(&cur.a)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

Const_Mul_Input :: struct {
	a: nsecp256k1.Ge,
	q: nsecp256k1.Sc,
}

bench_ecmult_const :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0x3C6EF372FE94F82B)
	classes := make([]u8, total, context.allocator)
	defer delete(classes)
	inputs := make([]Const_Mul_Input, total, context.allocator)
	defer delete(inputs)
	fixed_q := fixed_sc()
	fixed_g := nsecp256k1.GE_G
	for i in 0 ..< total {
		bit := u8(rng_next(&rng) & 1)
		classes[i] = bit
		if bit == 0 {
			inputs[i] = Const_Mul_Input{a = fixed_g, q = fixed_q}
		} else {
			inputs[i] = Const_Mul_Input{a = fixed_g, q = random_sc(&rng)}
		}
	}
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		out: nsecp256k1.Gej
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.ecmult_const(&out, &cur.a, &cur.q)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= gej_value(&out)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}

bench_ecmult_gen :: proc(total_samples: int) -> Bench_Stats {
	total := total_samples
	rng := rng_make(0xA54FF53A5F1D36F1)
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
	ctx: nsecp256k1.Ecmult_Gen_Context
	nsecp256k1.ecmult_gen_context_init(&ctx)
	times := make([]u64, total, context.allocator)
	defer delete(times)
	sink: u64 = 0
	for i in 0 ..< total {
		cur := inputs[i]
		out: nsecp256k1.Gej
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t0 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		nsecp256k1.ecmult_gen(&ctx, &out, &cur)
		intrinsics.atomic_signal_fence(.Seq_Cst)
		t1 := u64(intrinsics.read_cycle_counter())
		intrinsics.atomic_signal_fence(.Seq_Cst)
		times[i] = t1 - t0
		sink ~= gej_value(&out)
	}
	intrinsics.volatile_store(&g_bench_sink, sink)
	return compute_stats(times, classes)
}
