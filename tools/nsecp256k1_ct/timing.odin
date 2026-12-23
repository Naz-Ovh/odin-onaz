package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

SAMPLES_FIELD :: 150_000
SAMPLES_FAST :: 100_000
SAMPLES_SPLIT :: 30_000
SAMPLES_INVERSE :: 15_000
SAMPLES_INVERSE_VAR :: 20_000
SAMPLES_FE_INV :: 12_000
SAMPLES_GEJ_ADD_GE :: 60_000
SAMPLES_ECMULT_GEN :: 10_000
SAMPLES_ECMULT_CONST :: 8_000

Timing_Op :: struct {
	name:    string,
	control: bool,
}

TIMING_OPS :: []Timing_Op{
	{name = "fe_normalize", control = false},
	{name = "fe_mul", control = false},
	{name = "fe_cmov", control = false},
	{name = "fe_inv", control = false},
	{name = "sc_mul", control = false},
	{name = "sc_add", control = false},
	{name = "sc_negate", control = false},
	{name = "sc_cond_negate", control = false},
	{name = "sc_is_high", control = false},
	{name = "sc_split_lambda", control = false},
	{name = "sc_inverse", control = false},
	{name = "sc_inverse_var", control = true},
	{name = "gej_add_ge", control = false},
	{name = "ecmult_const", control = false},
	{name = "ecmult_gen", control = false},
}

run_bench_child :: proc(op: string) {
	stats: Bench_Stats
	switch op {
	case "fe_normalize":
		stats = bench_fe_normalize(SAMPLES_FIELD)
	case "fe_mul":
		stats = bench_fe_mul(SAMPLES_FIELD)
	case "fe_cmov":
		stats = bench_fe_cmov(SAMPLES_FIELD)
	case "fe_inv":
		stats = bench_fe_inv(SAMPLES_FE_INV)
	case "sc_mul":
		stats = bench_sc_mul(SAMPLES_FAST)
	case "sc_add":
		stats = bench_sc_add(SAMPLES_FAST)
	case "sc_negate":
		stats = bench_sc_negate(SAMPLES_FAST)
	case "sc_cond_negate":
		stats = bench_sc_cond_negate(SAMPLES_FAST)
	case "sc_is_high":
		stats = bench_sc_is_high(SAMPLES_FAST)
	case "sc_split_lambda":
		stats = bench_sc_split_lambda(SAMPLES_SPLIT)
	case "sc_inverse":
		stats = bench_sc_inverse(SAMPLES_INVERSE)
	case "sc_inverse_var":
		stats = bench_sc_inverse_var(SAMPLES_INVERSE_VAR)
	case "gej_add_ge":
		stats = bench_gej_add_ge(SAMPLES_GEJ_ADD_GE)
	case "ecmult_const":
		stats = bench_ecmult_const(SAMPLES_ECMULT_CONST)
	case "ecmult_gen":
		stats = bench_ecmult_gen(SAMPLES_ECMULT_GEN)
	case:
		fmt.eprintfln("nsecp256k1_ct: unknown bench operation %s", op)
		os.exit(2)
	}
	print_bench_values(stats)
}

Parsed_Stats :: struct {
	t:     f64,
	n0:    int,
	n1:    int,
	kept:  int,
	total: int,
	mean0: f64,
	mean1: f64,
	ok:    bool,
}

parse_stats_line :: proc(text: string) -> Parsed_Stats {
	fields, fields_err := strings.fields(text, context.allocator)
	if fields_err != nil || len(fields) != 7 {
		return Parsed_Stats{}
	}
	defer delete(fields)
	t_val, ok_t := strconv.parse_f64(fields[0])
	n0_val, ok0 := strconv.parse_int(fields[1])
	n1_val, ok1 := strconv.parse_int(fields[2])
	kept_val, ok2 := strconv.parse_int(fields[3])
	total_val, ok3 := strconv.parse_int(fields[4])
	mean0_val, ok4 := strconv.parse_f64(fields[5])
	mean1_val, ok5 := strconv.parse_f64(fields[6])
	if !(ok_t && ok0 && ok1 && ok2 && ok3 && ok4 && ok5) {
		return Parsed_Stats{}
	}
	return Parsed_Stats{
		t = t_val,
		n0 = n0_val,
		n1 = n1_val,
		kept = kept_val,
		total = total_val,
		mean0 = mean0_val,
		mean1 = mean1_val,
		ok = true,
	}
}

build_bench_binary :: proc(work_dir: string, opt: Opt) -> (path: string, ok: bool) {
	bench_path, join_ok := join_path(work_dir, "nsecp256k1_ct_bench")
	if !join_ok {
		return "", false
	}
	out_flag := fmt.tprintf("-out:%s", bench_path)
	cmd := []string{
		"odin",
		"build",
		"tools/nsecp256k1_ct",
		"-collection:onaz=lib",
		opt_flag(opt),
		out_flag,
	}
	out, cmd_ok := run_command(cmd)
	if !cmd_ok {
		return "", false
	}
	if out != nil {
		delete(out)
	}
	return bench_path, true
}

run_child_stats :: proc(bench_path, op_name: string) -> (stats: Parsed_Stats, ok: bool) {
	out, cmd_ok := run_command([]string{bench_path, "__bench", op_name})
	if !cmd_ok {
		return stats, false
	}
	defer delete(out)
	stats = parse_stats_line(string(out))
	if !stats.ok {
		fmt.eprintfln("nsecp256k1_ct: invalid timing output for %s", op_name)
		return stats, false
	}
	return stats, true
}

format_line :: proc(label, op_name: string, stats: Parsed_Stats) {
	fmt.printfln(
		"[%s] %-15s t=%+.2f n0=%d n1=%d kept=%d/%d mean_cycles=%.1f/%.1f",
		label,
		op_name,
		stats.t,
		stats.n0,
		stats.n1,
		stats.kept,
		stats.total,
		stats.mean0,
		stats.mean1,
	)
}

run_timing_check :: proc(opt: Opt) -> int {
	fmt.printfln("== timing check (opt=%s, dudect Welch t-test, TSC cycles) ==", opt_name(opt))
	fmt.println("fixed vs random secrets, interleaved, 5-95% cropped; |t|>10 finding, 4.5..10 warning")
	work_dir, work_ok := make_work_dir()
	if !work_ok {
		return 1
	}
	defer _ = os.remove_all(work_dir)
	bench_path, build_ok := build_bench_binary(work_dir, opt)
	if !build_ok {
		return 1
	}
	findings := 0
	warnings := 0
	control_ok := false
	for op in TIMING_OPS {
		stats, child_ok := run_child_stats(bench_path, op.name)
		if !child_ok {
			return 1
		}
		abs_t := math.abs(stats.t)
		if op.control {
			control_ok = abs_t > 10.0
			if control_ok {
				format_line("self-check PASS", op.name, stats)
			} else {
				format_line("self-check FAIL", op.name, stats)
			}
		} else if abs_t > 10.0 {
			findings += 1
			format_line("FINDING", op.name, stats)
		} else if abs_t >= 4.5 {
			warnings += 1
			format_line("WARNING", op.name, stats)
		} else {
			format_line("ok", op.name, stats)
		}
	}
	if !control_ok {
		fmt.println("timing result: FAIL (self-check sc_inverse_var did not leak as expected)")
		return 1
	}
	if findings > 0 {
		fmt.printfln("timing result: %d finding(s), %d warning(s)", findings, warnings)
		return 1
	}
	fmt.printfln("timing result: clean (%d finding(s), %d warning(s))", findings, warnings)
	return 0
}
