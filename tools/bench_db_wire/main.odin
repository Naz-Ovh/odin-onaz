package main

import "core:fmt"
import "core:os"
import "core:time"

PG_DATAROW_ITERS  :: 1_000_000
PG_PIPELINE_ITERS :: 10_000
PG_POOL_ITERS     :: 1_000_000
PG_SCAN_ITERS     :: 1_000_000
MY_TEXT_ITERS     :: 1_000_000
MY_BINARY_ITERS   :: 1_000_000
MY_ZSTD_ITERS     :: 50_000
MY_POOL_ITERS     :: 1_000_000
MY_SCAN_ITERS     :: 1_000_000

g_sink: u64

Result :: struct {
	name:     string,
	ops:      f64,
	cpu_ms:   f64,
	ns_op:    f64,
	rows_s:   f64,
	peak_kib: int,
	note:     string,
}

current_peak_rss_kb :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil || len(data) == 0 {
			return 0
		}
		defer delete(data)
		needle := "VmHWM:"
		for i := 0; i + len(needle) <= len(data); i += 1 {
			match := true
			for j in 0 ..< len(needle) {
				if data[i + j] != needle[j] {
					match = false
					break
				}
			}
			if !match {
				continue
			}
			k := i + len(needle)
			for k < len(data) && (data[k] == ' ' || data[k] == '\t') {
				k += 1
			}
			v := 0
			for k < len(data) && data[k] >= '0' && data[k] <= '9' {
				v = v * 10 + int(data[k] - '0')
				k += 1
			}
			return v
		}
		return 0
	} else {
		return 0
	}
}

reset_peak_rss :: proc() {
	when ODIN_OS == .Linux {
		_ = os.write_entire_file("/proc/self/clear_refs", []u8{'5', '\n'})
	}
}

finish_result :: proc(
	name: string,
	iters: int,
	units_per_op: f64,
	cpu0: f64,
	wall_start: time.Tick,
	peak_kib: int,
	note: string,
) -> Result {
	res := Result{name = name, ops = f64(iters), peak_kib = peak_kib, note = note}
	if iters <= 0 {
		return res
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu0
	if cpu_s <= 0 {
		cpu_s = wall_s
	}
	if wall_s <= 0 {
		wall_s = 1.0e-12
	}
	res.cpu_ms = cpu_s * 1000.0
	res.ns_op = cpu_s * 1.0e9 / f64(iters)
	res.rows_s = (units_per_op * f64(iters)) / wall_s
	return res
}

print_result :: proc(r: Result) {
	fmt.printfln(
		"%-34s  %10.0f  %10.3f  %10.2f  %13.0f  %10d  %s",
		r.name,
		r.ops,
		r.cpu_ms,
		r.ns_op,
		r.rows_s,
		r.peak_kib,
		r.note,
	)
}

main :: proc() {
	fmt.println("db wire benchmark: odin run tools/bench_db_wire -collection:onaz=. -o:speed")
	fmt.println("Case                                  Ops     CPU ms      ns/op       Rows/s  VmHWM KiB  Notes")
	fmt.println("--------------------------------  --------  ---------  ---------  -----------  ----------  ---------------------------")
	results := [11]Result{
		bench_pg_datarow(PG_DATAROW_ITERS),
		bench_pg_pipeline(PG_PIPELINE_ITERS),
		bench_pg_pool(PG_POOL_ITERS),
		bench_pg_scan(PG_SCAN_ITERS),
		bench_pg_manual(PG_SCAN_ITERS),
		bench_my_text_row(MY_TEXT_ITERS),
		bench_my_binary_row(MY_BINARY_ITERS),
		bench_my_zstd(MY_ZSTD_ITERS),
		bench_my_pool(MY_POOL_ITERS),
		bench_my_scan(MY_SCAN_ITERS),
		bench_my_manual(MY_SCAN_ITERS),
	}
	ok := true
	for r in results {
		if r.ops <= 0 || r.ns_op <= 0 {
			ok = false
		}
		print_result(r)
	}
	fmt.printfln("checksum: %d", g_sink)
	if !ok {
		fmt.eprintln("one or more benchmark cases failed")
		os.exit(1)
	}
}
