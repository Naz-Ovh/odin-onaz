// -versus mode: alternate two bench_ui binaries round by round and compare.
package main

import "core:fmt"
import "core:os"

Versus_Entry :: struct {
	name_buf:       [96]u8,
	name_len:       int,
	other_min:      f64,
	own_min:        f64,
	other_checksum: u64,
	own_checksum:   u64,
	other_allocs:   i64,
	own_allocs:     i64,
	other_bytes:    i64,
	own_bytes:      i64,
	has_other:      bool,
	has_own:        bool,
	other_drift:    bool,
	own_drift:      bool,
}

@(require_results)
versus_name :: proc(e: ^Versus_Entry) -> string {
	return string(e.name_buf[:e.name_len])
}

@(require_results)
versus_find :: proc(entries: ^[dynamic]Versus_Entry, name: string) -> int {
	for i in 0 ..< len(entries^) {
		if versus_name(&entries^[i]) == name {
			return i
		}
	}
	return -1
}

@(require_results)
versus_find_or_add :: proc(entries: ^[dynamic]Versus_Entry, name: string) -> int {
	idx := versus_find(entries, name)
	if idx >= 0 {
		return idx
	}
	e: Versus_Entry
	n := min(len(name), len(e.name_buf))
	src := transmute([]u8)name
	copy(e.name_buf[:n], src[:n])
	e.name_len = n
	append(entries, e)
	return len(entries^) - 1
}

versus_accumulate :: proc(entries: ^[dynamic]Versus_Entry, rows: []Result, own_side: bool) {
	for i in 0 ..< len(rows) {
		row := &rows[i]
		idx := versus_find_or_add(entries, result_name(row))
		e := &entries^[idx]
		if own_side {
			if !e.has_own {
				e.has_own = true
				e.own_min = row.min_us
				e.own_checksum = row.checksum
				e.own_allocs = row.allocs
				e.own_bytes = row.bytes
			} else {
				if row.min_us < e.own_min { e.own_min = row.min_us }
				if row.checksum != e.own_checksum { e.own_drift = true }
				if row.allocs > e.own_allocs { e.own_allocs = row.allocs }
				if row.bytes > e.own_bytes { e.own_bytes = row.bytes }
			}
		} else {
			if !e.has_other {
				e.has_other = true
				e.other_min = row.min_us
				e.other_checksum = row.checksum
				e.other_allocs = row.allocs
				e.other_bytes = row.bytes
			} else {
				if row.min_us < e.other_min { e.other_min = row.min_us }
				if row.checksum != e.other_checksum { e.other_drift = true }
				if row.allocs > e.other_allocs { e.other_allocs = row.allocs }
				if row.bytes > e.other_bytes { e.other_bytes = row.bytes }
			}
		}
	}
}

@(require_results)
versus_run_child :: proc(bin, filter_arg, frames_arg: string) -> ([]Result, bool) {
	cmd: [4]string
	n := 0
	cmd[n] = bin
	n += 1
	if filter_arg != "" {
		cmd[n] = filter_arg
		n += 1
	}
	if frames_arg != "" {
		cmd[n] = frames_arg
		n += 1
	}
	state, stdout, stderr, exec_err := os.process_exec(
		os.Process_Desc{command = cmd[:n]}, context.allocator,
	)
	defer delete(stdout)
	defer delete(stderr)
	if exec_err != nil {
		fmt.eprintfln("bench_ui: child %s failed to start: %v", bin, exec_err)
		if len(stderr) > 0 { fmt.eprint(string(stderr)) }
		return nil, false
	}
	if !state.exited || !state.success || state.exit_code != 0 {
		fmt.eprintfln("bench_ui: child %s failed (exit %d)", bin, state.exit_code)
		if len(stderr) > 0 { fmt.eprint(string(stderr)) }
		return nil, false
	}
	rows, parsed := parse_tsv(stdout)
	if !parsed || len(rows) == 0 {
		if rows != nil { delete(rows) }
		fmt.eprintfln("bench_ui: child %s produced no valid TSV rows", bin)
		if len(stderr) > 0 { fmt.eprint(string(stderr)) }
		return nil, false
	}
	return rows, true
}

@(require_results)
versus_print :: proc(entries: []Versus_Entry, other_path: string, rounds: int) -> bool {
	fmt.printfln("# versus %s: %d rounds, ratio = own / other (>1 is slower)", other_path, rounds)
	fmt.println("name\tother_min_us\town_min_us\tratio\tchecksum\tmemory\tother_allocs\town_allocs\tother_bytes\town_bytes")
	all_ok := true
	for i in 0 ..< len(entries) {
		e := &entries[i]
		name := versus_name(e)
		if !e.has_other || !e.has_own {
			fmt.printfln("%s\t-\t-\t-\tMISSING\t-\t-\t-\t-\t-", name)
			all_ok = false
			continue
		}
		ratio_buf: [32]u8
		ratio := ratio_string(ratio_buf[:], e.own_min, e.other_min)
		c := Row_Compare{
			checksum_changed = e.other_checksum != e.own_checksum || e.other_drift || e.own_drift,
			memory_more      = e.own_allocs > e.other_allocs || e.own_bytes > e.other_bytes,
			old_allocs       = e.other_allocs,
			new_allocs       = e.own_allocs,
			old_bytes        = e.other_bytes,
			new_bytes        = e.own_bytes,
		}
		checksum_s, memory_s := comparison_status(c)
		fmt.printfln(
			"%s\t%.3f\t%.3f\t%s\t%s\t%s\t%d\t%d\t%d\t%d",
			name, e.other_min, e.own_min, ratio, checksum_s, memory_s,
			e.other_allocs, e.own_allocs, e.other_bytes, e.own_bytes,
		)
		if comparison_failed(c) {
			all_ok = false
		}
	}
	return all_ok
}

@(require_results)
run_versus :: proc(opts: Options) -> bool {
	own_bin := os.args[0]
	filter_arg := ""
	if opts.filter != "" {
		filter_arg = fmt.aprintf("-filter:%s", opts.filter)
	}
	defer if filter_arg != "" {
		delete(filter_arg)
	}
	frames_arg := ""
	if opts.frames > 0 {
		frames_arg = fmt.aprintf("-frames:%d", opts.frames)
	}
	defer if frames_arg != "" {
		delete(frames_arg)
	}

	entries: [dynamic]Versus_Entry
	defer delete(entries)
	for round in 0 ..< opts.rounds {
		for pass in 0 ..< 2 {
			own_turn := (pass == 0) == (round % 2 == 0)
			bin := own_bin if own_turn else opts.versus_path
			rows, ok := versus_run_child(bin, filter_arg, frames_arg)
			if !ok {
				side := "own" if own_turn else "other"
				fmt.eprintfln("bench_ui: versus round %d %s child failed", round + 1, side)
				return false
			}
			versus_accumulate(&entries, rows, own_turn)
			delete(rows)
		}
	}
	return versus_print(entries[:], opts.versus_path, opts.rounds)
}
