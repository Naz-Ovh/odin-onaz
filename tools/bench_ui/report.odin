// TSV output/parsing, baseline comparison and status flags.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

TSV_HEADER :: "name\tmedian_us\tmin_us\tp99_us\tpainted_px\tchecksum\tallocs\tbytes\n"

append_tsv :: proc(sb: ^strings.Builder, results: []Result) {
	fmt.sbprint(sb, TSV_HEADER)
	for i in 0 ..< len(results) {
		r := &results[i]
		fmt.sbprintf(
			sb, "%s\t%.3f\t%.3f\t%.3f\t%d\t%016x\t%d\t%d\n",
			result_name(r), r.median_us, r.min_us, r.p99_us,
			r.painted_px, r.checksum, r.allocs, r.bytes,
		)
	}
}

@(require_results)
write_out_file :: proc(path, tsv: string) -> bool {
	if err := os.write_entire_file(path, tsv); err != nil {
		fmt.eprintfln("bench_ui: write %s failed: %v", path, err)
		return false
	}
	return true
}

@(require_results)
split_tabs8 :: proc(line: string, out: ^[8]string) -> bool {
	start := 0
	n := 0
	for i in 0 ..< len(line) {
		if line[i] == '\t' {
			if n >= 8 {
				return false
			}
			out[n] = line[start:i]
			n += 1
			start = i + 1
		}
	}
	if n != 7 {
		return false
	}
	out[7] = line[start:]
	return true
}

// parse_tsv parses benchmark TSV bytes into owned Result rows.
@(require_results)
parse_tsv :: proc(data: []u8) -> ([]Result, bool) {
	rows: [dynamic]Result
	text := string(data)
	pos := 0
	for pos < len(text) {
		end := pos
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		line := strings.trim_space(text[pos:end])
		if len(line) > 0 && !strings.has_prefix(line, "name\t") && line[0] != '#' {
			fields: [8]string
			if !split_tabs8(line, &fields) {
				delete(rows)
				return nil, false
			}
			median, ok1 := strconv.parse_f64(fields[1])
			min_us, ok2 := strconv.parse_f64(fields[2])
			p99, ok3 := strconv.parse_f64(fields[3])
			painted, ok4 := strconv.parse_i64(fields[4], 10)
			checksum, ok5 := strconv.parse_u64_of_base(fields[5], 16)
			allocs, ok6 := strconv.parse_i64(fields[6], 10)
			bytes, ok7 := strconv.parse_i64(fields[7], 10)
			if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 || !ok7 {
				delete(rows)
				return nil, false
			}
			r := result_from_name(fields[0])
			r.median_us = median
			r.min_us = min_us
			r.p99_us = p99
			r.painted_px = painted
			r.checksum = checksum
			r.allocs = allocs
			r.bytes = bytes
			append(&rows, r)
		}
		pos = end + 1
	}
	return rows[:], true
}

Row_Compare :: struct {
	checksum_changed: bool,
	memory_more:      bool,
	old_allocs:       i64,
	new_allocs:       i64,
	old_bytes:        i64,
	new_bytes:        i64,
}

@(require_results)
compare_row :: proc(old, new: ^Result) -> Row_Compare {
	return Row_Compare{
		checksum_changed = old.checksum != new.checksum,
		memory_more      = new.allocs > old.allocs || new.bytes > old.bytes,
		old_allocs       = old.allocs,
		new_allocs       = new.allocs,
		old_bytes        = old.bytes,
		new_bytes        = new.bytes,
	}
}

@(require_results)
comparison_failed :: proc(c: Row_Compare) -> bool {
	return c.checksum_changed || c.memory_more
}

@(require_results)
comparison_status :: proc(c: Row_Compare) -> (checksum, memory: string) {
	checksum = "CHANGED" if c.checksum_changed else "ok"
	memory = "MORE" if c.memory_more else "ok"
	return checksum, memory
}

@(require_results)
ratio_string :: proc(buf: []u8, now_us, base_us: f64) -> string {
	if base_us <= 0 {
		return "n/a"
	}
	return fmt.bprintf(buf, "%.3f", now_us / base_us)
}

@(require_results)
compare_against :: proc(results: []Result, path: string) -> bool {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		fmt.eprintfln("bench_ui: read %s failed: %v", path, rerr)
		return false
	}
	defer delete(data)
	rows, ok := parse_tsv(data)
	if !ok {
		fmt.eprintfln("bench_ui: baseline %s is not a bench_ui TSV", path)
		return false
	}
	defer delete(rows)
	fmt.printfln("# against %s: ratio = current / baseline (>1 is slower)", path)
	fmt.println("name\tmin_ratio\tmedian_ratio\tchecksum\tmemory\told_allocs\tnew_allocs\told_bytes\tnew_bytes")
	all_ok := true
	for i in 0 ..< len(results) {
		r := &results[i]
		name := result_name(r)
		found := -1
		for j in 0 ..< len(rows) {
			if result_name(&rows[j]) == name {
				found = j
				break
			}
		}
		if found < 0 {
			fmt.printfln("%s\t-\t-\tMISSING\t-\t-\t-\t-\t-", name)
			all_ok = false
			continue
		}
		b := &rows[found]
		min_buf: [32]u8
		median_buf: [32]u8
		min_s := ratio_string(min_buf[:], r.min_us, b.min_us)
		median_s := ratio_string(median_buf[:], r.median_us, b.median_us)
		c := compare_row(b, r)
		checksum_s, memory_s := comparison_status(c)
		fmt.printfln(
			"%s\t%s\t%s\t%s\t%s\t%d\t%d\t%d\t%d",
			name, min_s, median_s, checksum_s, memory_s,
			c.old_allocs, c.new_allocs, c.old_bytes, c.new_bytes,
		)
		if comparison_failed(c) {
			all_ok = false
		}
	}
	return all_ok
}

@(require_results)
output_results :: proc(opts: Options, ordered: []Result) -> bool {
	if len(ordered) == 0 {
		fmt.eprintfln("bench_ui: filter %q matched no cases", opts.filter)
		return false
	}
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	append_tsv(&sb, ordered)
	tsv := strings.to_string(sb)
	ok := true
	if opts.out_path != "" {
		if !write_out_file(opts.out_path, tsv) {
			ok = false
		}
	}
	if opts.against_path != "" {
		if !compare_against(ordered, opts.against_path) {
			ok = false
		}
	} else {
		fmt.print(tsv)
	}
	return ok
}
