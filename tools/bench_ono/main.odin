package main

// bench_ono measures onaz:ono; see usage() for the command line. It uses only the
// public API of lib/ono, so the same source also builds against an older lib.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/info"
import "core:time"

FULL_RUNS :: 3
FULL_PAIRS :: 5
QUICK_PAIRS :: 3
DEPTHS :: [2]int{1, PIPELINE_DEPTH}

Options :: struct {
	quick:   bool,
	filter:  string,
	compare: string,
}

// Plan is what the options mean for one invocation.
Plan :: struct {
	timing: Timing,
	budget: time.Duration,
	runs:   int,
}

usage :: proc() {
	fmt.eprintln("usage: bench_ono [--quick] [--case <part of a name>] [--compare <other bench_ono>]")
}

plan_for :: proc(o: Options) -> (p: Plan) {
	p.timing = {500 * time.Millisecond, 1500 * time.Millisecond}
	p.budget = 200 * time.Millisecond
	p.runs = FULL_RUNS
	if o.quick {
		p.timing = {100 * time.Millisecond, 300 * time.Millisecond}
		p.budget = 30 * time.Millisecond
		p.runs = 1
	}
	if o.compare != "" {
		p.runs = o.quick ? QUICK_PAIRS : FULL_PAIRS
	}
	return
}

// row_selected matches the filter against the row name "case/dN".
row_selected :: proc(filter, name: string, depth: int) -> bool {
	buf: [64]u8
	return strings.contains(fmt.bprintf(buf[:], "%s/d%d", name, depth), filter)
}

@(private)
print_environment :: proc(o: Options, p: Plan) {
	commit := "unknown"
	dirty := ""
	rev := [?]string{"git", "rev-parse", "--short", "HEAD"}
	state, out, errout, err := os.process_exec({command = rev[:]}, context.allocator)
	defer delete(errout)
	defer delete(out)
	if err == nil && state.success {
		commit = strings.trim_space(string(out))
	}
	status := [?]string{"git", "status", "--porcelain", "--untracked-files=no"}
	status_state, status_out, status_errout, status_err := os.process_exec({command = status[:]}, context.allocator)
	defer delete(status_errout)
	defer delete(status_out)
	if status_err == nil && status_state.success && len(status_out) > 0 {
		dirty = " (with uncommitted changes)"
	}
	fmt.printfln("commit:   %s%s (of the working directory)", commit, dirty)
	fmt.printfln("cpu:      %s, %d logical cores", info.cpu_name(), os.get_processor_core_count())
	fmt.printfln("compiler: odin %s", ODIN_VERSION)
	fmt.printfln("flags:    optimization=%v debug=%v no_bounds_check=%v (LTO is not visible to the program)",
		ODIN_OPTIMIZATION_MODE, ODIN_DEBUG, ODIN_NO_BOUNDS_CHECK)
	fmt.printfln("load:     4 connections per server loop, one client thread each; depths 1 and %d", PIPELINE_DEPTH)
	fmt.printfln("samples:  %v warmup + %v measured; %s = %d",
		p.timing.warmup, p.timing.duration, o.compare != "" ? "pairs" : "runs", p.runs)
	if o.compare != "" {
		fmt.printfln("other:    %s", o.compare)
	}
	fmt.println()
}

@(private)
run_cases :: proc(exe: string, o: Options, p: Plan) -> (ok: bool, rows: int) {
	ok = true
	// base holds the raw req/s per case index and depth for the "vs raw" column.
	base: [len(CASES)][2]f64
	samples := make([]Sample, p.runs)
	defer delete(samples)
	for c, index in CASES {
		for depth, d in DEPTHS {
			if (c.kind == .Upload_10mb && depth != 1) || !case_supported(c) || !row_selected(o.filter, c.name, depth) {
				continue
			}
			if rows == 0 {
				print_run_header()
			}
			rows += 1
			for &s in samples {
				s = run_sample(exe, c, depth, p.timing)
				ok &&= s.ok
			}
			base[index][d] = samples_spread(samples, .Req_S).median
			base_req_s := 0.0
			for other, j in CASES {
				if other.name == c.baseline {
					base_req_s = base[j][d]
				}
			}
			print_run_row(c, depth, samples, base_req_s)
		}
	}
	return
}

@(private)
compare_cases :: proc(exe: string, o: Options, p: Plan) -> (ok: bool, rows: int) {
	ok = true
	this := make([]Sample, p.runs)
	other := make([]Sample, p.runs)
	defer delete(this)
	defer delete(other)
	for c in CASES {
		for depth in DEPTHS {
			if (c.kind == .Upload_10mb && depth != 1) || !case_supported(c) || !row_selected(o.filter, c.name, depth) {
				continue
			}
			rows += 1
			bound, saturated := false, false
			for i in 0 ..< p.runs {
				// Alternate which binary goes first, so drift affects both equally.
				for turn in 0 ..< 2 {
					if (i + turn) % 2 == 0 {
						this[i] = run_sample(exe, c, depth, p.timing)
					} else {
						other[i] = run_sample(o.compare, c, depth, p.timing)
					}
				}
				bound ||= this[i].client_bound || other[i].client_bound
				saturated ||= this[i].saturated || other[i].saturated
			}
			failed := false
			for i in 0 ..< p.runs {
				failed ||= !this[i].ok || !other[i].ok
			}
			ok &&= !failed
			fmt.printfln("%s/d%d%s%s%s", c.name, depth, bound ? " CLIENT-BOUND" : "",
				saturated ? " CPU-SATURATED" : "", failed ? " FAILED" : "")
			if failed {
				for i in 0 ..< p.runs {
					fmt.printfln("    pair %d wrong/missing/timeouts: this %d/%d/%d other %d/%d/%d", i,
						this[i].wrong, this[i].missing, this[i].timeouts,
						other[i].wrong, other[i].missing, other[i].timeouts)
				}
			}
			compare_metric("req/s", this, other, .Req_S)
			if depth == 1 {
				compare_metric("P99 us", this, other, .P99)
			}
			compare_metric("CPU us/req", this, other, .Cpu)
		}
	}
	return
}

@(private)
compare_metric :: proc(label: string, this, other: []Sample, m: Metric) {
	a := make([]f64, len(this))
	b := make([]f64, len(other))
	defer delete(a)
	defer delete(b)
	for i in 0 ..< len(this) {
		a[i] = metric_of(this[i], m)
		b[i] = metric_of(other[i], m)
	}
	print_change(label, a, b)
}

// router_sample measures in this process, or in the other binary when exe is not empty.
@(private, require_results)
router_sample :: proc(exe: string, rc: Router_Case, p: Plan) -> (f64, bool) {
	if exe == "" {
		return router_measure(rc, p.budget)
	}
	budget: [24]u8
	command := [?]string{exe, "--router", rc.name, fmt.bprintf(budget[:], "%d", i64(p.budget))}
	state, out, errout, err := os.process_exec({command = command[:]}, context.allocator)
	defer delete(out)
	defer delete(errout)
	if err != nil || !state.success {
		fmt.eprintln("router run of the other binary failed:", rc.name, string(errout))
		return 0, false
	}
	return parse_router_output(string(out))
}

@(private)
run_router :: proc(exe: string, o: Options, p: Plan) -> (ok: bool, rows: int) {
	ok = true
	this := make([]f64, p.runs)
	other := make([]f64, p.runs)
	defer delete(this)
	defer delete(other)
	for rc in ROUTER_CASES {
		if !strings.contains(rc.name, o.filter) {
			continue
		}
		if rows == 0 {
			fmt.println("\nrouter_match, CPU ns per match, no allocations allowed")
		}
		rows += 1
		failed := false
		for i in 0 ..< p.runs {
			for turn in 0 ..< (o.compare != "" ? 2 : 1) {
				use_other := o.compare != "" && (i + turn) % 2 == 1
				// Both sides of a comparison run in a fresh process.
				value, measured := router_sample(use_other ? o.compare : (o.compare != "" ? exe : ""), rc, p)
				failed ||= !measured
				if use_other {
					other[i] = value
				} else {
					this[i] = value
				}
			}
		}
		ok &&= !failed
		if o.compare != "" {
			fmt.printfln("%s%s", rc.name, failed ? " FAILED" : "")
			print_change("ns/match", this, other)
		} else {
			s := spread_of(this)
			fmt.printfln("%-28s %10.3f ns  (%.3f .. %.3f)%s", rc.name, s.median, s.low, s.high,
				failed ? " FAILED" : "")
		}
	}
	return
}

@(private)
parse_options :: proc(args: []string) -> (o: Options, ok: bool) {
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--quick":
			o.quick = true
		case "--case", "--compare":
			if i + 1 >= len(args) {
				return o, false
			}
			if args[i] == "--case" {
				o.filter = args[i + 1]
			} else {
				o.compare = args[i + 1]
			}
			i += 1
		case:
			return o, false
		}
	}
	return o, true
}

@(private)
bench :: proc(o: Options) -> bool {
	exe, err := os.get_executable_path(context.allocator)
	if err != nil {
		fmt.eprintln("cannot find this executable:", os.error_string(err))
		return false
	}
	defer delete(exe)
	p := plan_for(o)
	print_environment(o, p)
	cases_ok: bool
	case_rows: int
	if o.compare != "" {
		cases_ok, case_rows = compare_cases(exe, o, p)
	} else {
		cases_ok, case_rows = run_cases(exe, o, p)
	}
	channel_ok, channel_rows := run_channel(exe, o, p)
	router_ok, router_rows := run_router(exe, o, p)
	if case_rows + channel_rows + router_rows == 0 {
		fmt.eprintln("no case matches:", o.filter)
		return false
	}
	if !cases_ok || !channel_ok || !router_ok {
		fmt.println("\nRESULT: FAILED")
		return false
	}
	fmt.println("\nRESULT: ok, every answer was checked and correct")
	return true
}

main :: proc() {
	args := os.args[1:]
	// --serve and --router are the internal child modes.
	if len(args) == 2 && args[0] == "--serve" {
		if !serve(args[1]) {
			os.exit(1)
		}
		return
	}
	if len(args) == 3 && args[0] == "--router" {
		budget, parsed := strconv.parse_i64(args[2], 10)
		if !parsed || !router_emit(args[1], time.Duration(budget)) {
			os.exit(1)
		}
		return
	}
	o, ok := parse_options(args)
	if !ok {
		usage()
		os.exit(2)
	}
	if !bench(o) {
		os.exit(1)
	}
}
