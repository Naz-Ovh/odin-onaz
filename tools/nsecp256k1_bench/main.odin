// Internal benchmark for lib/crypto/nsecp256k1 arithmetic and multiplication.
// Runs tight loops per operation and reports the minimum over rounds, matching
// the protocol of the libsecp256k1 bench_internal.c and bench_ecmult.c tools.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import "onaz:crypto/nsecp256k1"

Bench_Fixture :: struct {
	fe_a:    nsecp256k1.Fe,
	fe_b:    nsecp256k1.Fe,
	sc_a:    nsecp256k1.Sc,
	sc_b:    nsecp256k1.Sc,
	ge_g:    nsecp256k1.Ge,
	ge_b:    nsecp256k1.Ge,
	gej_a:   nsecp256k1.Gej,
	gej_b:   nsecp256k1.Gej,
	gen_ctx: nsecp256k1.Ecmult_Gen_Context,
	scalars: [64]nsecp256k1.Sc,
	gejs:    [64]nsecp256k1.Gej,
	ges:     [64]nsecp256k1.Ge,
	seed_a:  nsecp256k1.Sc,
	seed_b:  nsecp256k1.Sc,
}

g_sink: u64
g_seed: u64 = 0x243F6A8885A308D3

rng_next :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	s^ = x
	return x * 0x2545F4914F6CDD1D
}

fill_bytes :: proc(s: ^u64, buf: []u8) {
	for i := 0; i < len(buf); {
		v := rng_next(s)
		for j := 0; j < 8 && i < len(buf); j += 1 {
			buf[i] = u8(v >> uint(j * 8))
			i += 1
		}
	}
}

fixture_init :: proc(f: ^Bench_Fixture) {
	// Runtime-seeded inputs keep the compiler from constant-folding the ops.
	s := u64(intrinsics.volatile_load(&g_seed))
	bytes_a, bytes_b: [32]u8
	fill_bytes(&s, bytes_a[:])
	fill_bytes(&s, bytes_b[:])
	_ = nsecp256k1.sc_set_b32(&f.sc_a, &bytes_a)
	_ = nsecp256k1.sc_set_b32(&f.sc_b, &bytes_b)
	nsecp256k1.fe_set_b32_mod(&f.fe_a, &bytes_a)
	nsecp256k1.fe_set_b32_mod(&f.fe_b, &bytes_b)
	_ = nsecp256k1.ge_set_xo_var(&f.ge_b, &f.fe_a, 1)
	f.ge_g = nsecp256k1.GE_G
	nsecp256k1.gej_set_ge(&f.gej_a, &f.ge_b)
	fe_z: nsecp256k1.Fe
	nsecp256k1.fe_set_int(&fe_z, 7)
	nsecp256k1.gej_rescale(&f.gej_a, &fe_z)
	nsecp256k1.gej_set_ge(&f.gej_b, &f.ge_g)
	nsecp256k1.gej_rescale(&f.gej_b, &fe_z)
	nsecp256k1.ecmult_gen_context_init(&f.gen_ctx)
	f.seed_a = f.sc_a
	f.seed_b = f.sc_b
	p: nsecp256k1.Gej
	nsecp256k1.gej_set_ge(&p, &f.ge_g)
	for i in 0 ..< 64 {
		bytes_k: [32]u8
		fill_bytes(&s, bytes_k[:])
		_ = nsecp256k1.sc_set_b32(&f.scalars[i], &bytes_k)
		f.gejs[i] = p
		pc := p
		nsecp256k1.ge_set_gej_var(&f.ges[i], &pc)
		nsecp256k1.gej_add_ge_var(&p, &p, &f.ge_g, nil)
	}
}

fe_sink :: #force_inline proc(p: ^nsecp256k1.Fe) -> u64 {
	return p.n[0] ~ p.n[2] ~ p.n[4]
}

gej_sink :: #force_inline proc(p: ^nsecp256k1.Gej) -> u64 {
	return p.x.n[0] ~ p.y.n[1] ~ p.z.n[2] ~ u64(int(p.infinity))
}

bench_fe_mul :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.fe_a
	b := f.fe_b
	for _ in 0 ..< iters {
		nsecp256k1.fe_mul(&a, &a, &b)
	}
	return fe_sink(&a)
}

bench_fe_sqr :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.fe_a
	for _ in 0 ..< iters {
		nsecp256k1.fe_sqr(&a, &a)
	}
	return fe_sink(&a)
}

bench_fe_half :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.fe_a
	for _ in 0 ..< iters {
		nsecp256k1.fe_half(&a)
	}
	return fe_sink(&a)
}

bench_fe_normalize :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.fe_a
	for _ in 0 ..< iters {
		nsecp256k1.fe_normalize(&a)
	}
	return fe_sink(&a)
}

bench_fe_inv :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.fe_a
	b := f.fe_b
	for _ in 0 ..< iters {
		nsecp256k1.fe_inv(&a, &a)
		nsecp256k1.fe_add(&a, &b)
	}
	return fe_sink(&a)
}

bench_fe_inv_var :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.fe_a
	b := f.fe_b
	for _ in 0 ..< iters {
		nsecp256k1.fe_inv_var(&a, &a)
		nsecp256k1.fe_add(&a, &b)
	}
	return fe_sink(&a)
}

bench_sc_mul :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.sc_a
	b := f.sc_b
	for _ in 0 ..< iters {
		nsecp256k1.sc_mul(&a, &a, &b)
	}
	return a.d[0] ~ a.d[2]
}

bench_sc_split_lambda :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	a := f.sc_a
	b := f.sc_b
	r1, r2: nsecp256k1.Sc
	for _ in 0 ..< iters {
		nsecp256k1.sc_split_lambda(&r1, &r2, &a)
		_ = nsecp256k1.sc_add(&a, &r1, &b)
	}
	return r1.d[0] ~ r2.d[1]
}

bench_gej_double :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r := f.gej_a
	for _ in 0 ..< iters {
		nsecp256k1.gej_double(&r, &r)
	}
	return gej_sink(&r)
}

bench_gej_double_var :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r := f.gej_a
	for _ in 0 ..< iters {
		nsecp256k1.gej_double_var(&r, &r, nil)
	}
	return gej_sink(&r)
}

bench_gej_add_var :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r := f.gej_a
	b := f.gej_b
	for _ in 0 ..< iters {
		nsecp256k1.gej_add_var(&r, &r, &b, nil)
	}
	return gej_sink(&r)
}

bench_gej_add_ge_var :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r := f.gej_a
	b := f.ge_b
	for _ in 0 ..< iters {
		nsecp256k1.gej_add_ge_var(&r, &r, &b, nil)
	}
	return gej_sink(&r)
}

bench_gej_add_ge :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r := f.gej_a
	b := f.ge_b
	for _ in 0 ..< iters {
		nsecp256k1.gej_add_ge(&r, &r, &b)
	}
	return gej_sink(&r)
}

bench_ecmult_1p :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r: nsecp256k1.Gej
	sink: u64 = 0
	for i in 0 ..< iters {
		k := (i ~ (i >> 6)) & 31
		nsecp256k1.ecmult(&r, &f.gejs[k], &f.scalars[(k + 17) & 63], nil)
		sink ~= gej_sink(&r)
	}
	return sink
}

bench_ecmult_0p_g :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r: nsecp256k1.Gej
	zero := nsecp256k1.SC_ZERO
	sink: u64 = 0
	for i in 0 ..< iters {
		k := (i ~ (i >> 6)) & 31
		nsecp256k1.ecmult(&r, nil, &zero, &f.scalars[(k + 17) & 63])
		sink ~= gej_sink(&r)
	}
	return sink
}

bench_ecmult_1p_g :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r: nsecp256k1.Gej
	sink: u64 = 0
	for i in 0 ..< iters {
		k := (i ~ (i >> 6)) & 31
		nsecp256k1.ecmult(&r, &f.gejs[k], &f.scalars[(k + 17) & 63], &f.scalars[(k + 41) & 63])
		sink ~= gej_sink(&r)
	}
	return sink
}

bench_ecmult_const :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r: nsecp256k1.Gej
	sink: u64 = 0
	for i in 0 ..< iters {
		k := (i ~ (i >> 6)) & 31
		nsecp256k1.ecmult_const(&r, &f.ges[k], &f.scalars[(k + 17) & 63])
		sink ~= gej_sink(&r)
	}
	return sink
}

bench_ecmult_gen :: proc(f: ^Bench_Fixture, iters: int) -> u64 {
	r: nsecp256k1.Gej
	ctx := f.gen_ctx
	sink: u64 = 0
	for i in 0 ..< iters {
		k := (i ~ (i >> 6)) & 31
		nsecp256k1.ecmult_gen(&ctx, &r, &f.scalars[(k + 17) & 63])
		sink ~= gej_sink(&r)
	}
	return sink
}

Bench_Proc :: proc(f: ^Bench_Fixture, iters: int) -> u64

OP_INFO :: []struct {
	name:  string,
	run:   Bench_Proc,
	iters: int,
}{
	{name = "fe_mul", run = bench_fe_mul, iters = 1_000_000},
	{name = "fe_sqr", run = bench_fe_sqr, iters = 1_000_000},
	{name = "fe_half", run = bench_fe_half, iters = 1_000_000},
	{name = "fe_normalize", run = bench_fe_normalize, iters = 500_000},
	{name = "fe_inv", run = bench_fe_inv, iters = 1_000},
	{name = "fe_inv_var", run = bench_fe_inv_var, iters = 2_000},
	{name = "sc_mul", run = bench_sc_mul, iters = 300_000},
	{name = "sc_split_lambda", run = bench_sc_split_lambda, iters = 50_000},
	{name = "gej_double", run = bench_gej_double, iters = 500_000},
	{name = "gej_double_var", run = bench_gej_double_var, iters = 500_000},
	{name = "gej_add_var", run = bench_gej_add_var, iters = 100_000},
	{name = "gej_add_ge_var", run = bench_gej_add_ge_var, iters = 150_000},
	{name = "gej_add_ge", run = bench_gej_add_ge, iters = 100_000},
	{name = "ecmult_1p", run = bench_ecmult_1p, iters = 2_000},
	{name = "ecmult_0p_g", run = bench_ecmult_0p_g, iters = 2_000},
	{name = "ecmult_1p_g", run = bench_ecmult_1p_g, iters = 2_000},
	{name = "ecmult_const", run = bench_ecmult_const, iters = 1_500},
	{name = "ecmult_gen", run = bench_ecmult_gen, iters = 3_000},
}

run_op :: proc(bench: Bench_Proc, iters: int, rounds: int) -> (best_ns: f64, best_cycles: f64) {
	f: Bench_Fixture
	fixture_init(&f)
	best_ticks: i64 = max(i64)
	best_cyc: u64 = max(u64)
	for _ in 0 ..< rounds {
		t0 := time.tick_now()
		c0 := u64(intrinsics.read_cycle_counter())
		sink := bench(&f, iters)
		c1 := u64(intrinsics.read_cycle_counter())
		t1 := time.tick_now()
		intrinsics.volatile_store(&g_sink, sink)
		ns := time.duration_nanoseconds(time.tick_diff(t0, t1))
		if ns < best_ticks {
			best_ticks = ns
		}
		cyc := c1 - c0
		if cyc < best_cyc {
			best_cyc = cyc
		}
	}
	return f64(best_ticks) / f64(iters), f64(best_cyc) / f64(iters)
}

main :: proc() {
	arg_filter := ""
	scale_num := 1
	scale_den := 1
	rounds := 7
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		if arg == "--op" && i + 1 < len(args) {
			i += 1
			arg_filter = args[i]
		} else if arg == "--rounds" && i + 1 < len(args) {
			i += 1
			v, ok := strconv.parse_int(args[i])
			if ok && v > 0 {
				rounds = v
			}
		} else if arg == "--iters" && i + 1 < len(args) {
			i += 1
			v, ok := strconv.parse_int(args[i])
			if ok && v > 0 {
				scale_num = v
				scale_den = 100
			}
		} else {
			fmt.eprintln("usage: nsecp256k1_bench [--op name] [--rounds N] [--iters N]")
			os.exit(2)
		}
	}
	found := len(arg_filter) == 0
	fmt.printfln("%-16s %12s %12s %12s", "operation", "ns/op", "cycles/op", "iters")
	for info in OP_INFO {
		if len(arg_filter) > 0 && info.name != arg_filter {
			continue
		}
		found = true
		iters := info.iters * scale_num / scale_den
		if iters < 1 {
			iters = 1
		}
		ns, cyc := run_op(info.run, iters, rounds)
		fmt.printfln("%-16s %12.3f %12.1f %12d", info.name, ns, cyc, iters)
	}
	if !found {
		fmt.eprintfln("nsecp256k1_bench: unknown operation %s", arg_filter)
		os.exit(2)
	}
}
