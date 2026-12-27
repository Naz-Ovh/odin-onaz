package main

// bench_web load: an HTTP/1.1 keep-alive load generator on onaz:net/loop.
// It checks every answer, warms up, measures, and prints one JSON line.

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

usage :: proc() {
	fmt.eprintln("usage: load --port <n> [--host 127.0.0.1] [--connections n] [--depth n] [--loops n]")
	fmt.eprintln("            [--seconds f] [--warmup-seconds f] [--method M] [--path P]")
	fmt.eprintln("            [--header 'Name: value']... [--body text] [--expect-status n]")
	fmt.eprintln("            [--expect-body-length n] [--expect-body text] [--expect-content-type t]")
	fmt.eprintln("            [--expect-header 'Name: value']... [--ws] [--ws-payload-length n]")
	fmt.eprintln("       load --self-test")
}

// value_after returns the argument after a flag or reports the error itself.
@(require_results)
value_after :: proc(args: []string, i: ^int, flag: string) -> (string, bool) {
	if i^ + 1 >= len(args) {
		fmt.eprintln("missing value for", flag)
		usage()
		return "", false
	}
	i^ += 1
	return args[i^], true
}

// parse_int_flag parses an integer flag value.
@(require_results)
parse_int_flag :: proc(text: string) -> (int, bool) {
	return strconv.parse_int(text, 10)
}

// parse_options reads the command line; ok is false on any problem.
parse_options :: proc(args: []string) -> (o: Options, self_test: bool, ok: bool) {
	o = Options{
		host = "127.0.0.1",
		connections = 1,
		depth = 1,
		loops = 1,
		seconds = 3,
		warmup_seconds = 1,
		grace_seconds = 2,
		method = "GET",
		path = "/",
		expect_status = 200,
		expect_len = -1,
		ws_payload_len = 125,
	}
	headers: [dynamic]string
	expect_headers: [dynamic]Expect_Header
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--self-test":
			self_test = true
		case "--ws":
			o.ws = true
		case "--host", "--method", "--path", "--body", "--expect-body", "--expect-content-type":
			flag := args[i]
			value, got := value_after(args, &i, flag)
			if !got {
				return o, self_test, false
			}
			switch flag {
			case "--host":
				o.host = value
			case "--method":
				o.method = value
			case "--path":
				o.path = value
			case "--body":
				o.body = value
				o.has_body = true
			case "--expect-body":
				o.expect_body = value
				o.has_expect_body = true
			case "--expect-content-type":
				o.expect_content_type = value
			}
		case "--header":
			value, got := value_after(args, &i, "--header")
			if !got {
				return o, self_test, false
			}
			if _, err := append(&headers, value); err != nil {
				fmt.eprintln("out of memory")
				return o, self_test, false
			}
		case "--expect-header":
			value, got := value_after(args, &i, "--expect-header")
			if !got {
				return o, self_test, false
			}
			colon := strings.index_byte(value, ':')
			if colon <= 0 {
				fmt.eprintln("bad --expect-header:", value)
				return o, self_test, false
			}
			if _, err := append(&expect_headers, Expect_Header{name = strings.trim_space(value[:colon]), value = strings.trim_space(value[colon + 1:])}); err != nil {
				fmt.eprintln("out of memory")
				return o, self_test, false
			}
		case "--port", "--connections", "--depth", "--loops", "--expect-status", "--expect-body-length", "--ws-payload-length":
			flag := args[i]
			value, got := value_after(args, &i, flag)
			if !got {
				return o, self_test, false
			}
			n, good := parse_int_flag(value)
			if !good {
				fmt.eprintln("bad integer for", flag, ":", value)
				return o, self_test, false
			}
			switch flag {
			case "--port":
				o.port = n
			case "--connections":
				o.connections = n
			case "--depth":
				o.depth = n
			case "--loops":
				o.loops = n
			case "--expect-status":
				o.expect_status = n
			case "--expect-body-length":
				o.expect_len = n
			case "--ws-payload-length":
				o.ws_payload_len = n
			}
		case "--seconds", "--warmup-seconds", "--grace-seconds":
			flag := args[i]
			value, got := value_after(args, &i, flag)
			if !got {
				return o, self_test, false
			}
			f, good := strconv.parse_f64(value)
			if !good {
				fmt.eprintln("bad number for", flag, ":", value)
				return o, self_test, false
			}
			switch flag {
			case "--seconds":
				o.seconds = f
			case "--warmup-seconds":
				o.warmup_seconds = f
			case "--grace-seconds":
				o.grace_seconds = f
			}
		case:
			fmt.eprintln("unknown argument:", args[i])
			usage()
			return o, self_test, false
		}
	}
	if o.connections < 1 || o.depth < 1 || o.loops < 1 || o.seconds <= 0 || o.warmup_seconds < 0 || o.grace_seconds < 0 || o.ws_payload_len < 1 || o.expect_status < 100 || o.expect_status > 999 {
		fmt.eprintln("bad numeric settings")
		return o, self_test, false
	}
	if !self_test && (o.port < 1 || o.port > 65535) {
		fmt.eprintln("bad --port")
		return o, self_test, false
	}
	o.headers = headers[:]
	o.expect_headers = expect_headers[:]
	return o, self_test, true
}

// setup_driver builds the endpoint, the wire bytes and the worker table.
setup_driver :: proc(d: ^Driver, o: Options) -> bool {
	d.opts = o
	addr := net.parse_address(o.host)
	if addr == nil {
		fmt.eprintln("cannot parse host:", o.host)
		return false
	}
	d.endpoint = net.Endpoint{address = addr, port = o.port}
	start := time.tick_now()
	warmup := time.Duration(o.warmup_seconds * f64(time.Second))
	measured := time.Duration(o.seconds * f64(time.Second))
	d.measure_tick = time.tick_add(start, warmup)
	d.stop_tick = time.tick_add(d.measure_tick, measured)
	if !build_plan_bytes(d) {
		return false
	}
	d.workers = make([]Worker, o.loops)
	base := o.connections / o.loops
	extra := o.connections % o.loops
	for i in 0 ..< o.loops {
		count := base
		if i < extra {
			count += 1
		}
		d.workers[i].driver = d
		d.workers[i].conns = make([]Conn, count)
		for j in 0 ..< count {
			d.workers[i].conns[j].worker = &d.workers[i]
		}
	}
	return true
}

// free_driver releases the driver tables and buffers.
free_driver :: proc(d: ^Driver) {
	for i in 0 ..< len(d.workers) {
		if len(d.workers[i].conns) > 0 {
			delete(d.workers[i].conns)
		}
	}
	if len(d.workers) > 0 {
		delete(d.workers)
	}
	free_plan_bytes(d)
}

// print_result writes the one JSON line of a finished run.
print_result :: proc(d: ^Driver, requests, wrong, missing: u64) {
	hist: Histogram
	merge_histograms(d, &hist)
	errors := wrong + missing
	answered: u64
	for &w in d.workers {
		answered += w.answered
	}
	req_s := 0.0
	if d.opts.seconds > 0 {
		req_s = f64(requests) / d.opts.seconds
	}
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	fmt.sbprintf(&b, "{{\"requests\":%d,\"answered\":%d,\"errors\":%d,\"wrong\":%d,\"missing\":%d,\"seconds\":%.3f,\"req_s\":%.3f,\"p50_us\":%.3f,\"p95_us\":%.3f,\"p99_us\":%.3f,\"max_us\":%.3f,\"connections\":%d,\"depth\":%d,\"loops\":%d}}",
		requests, answered, errors, wrong, missing, d.opts.seconds, req_s,
		hist_percentile(&hist, 50) / 1000, hist_percentile(&hist, 95) / 1000,
		hist_percentile(&hist, 99) / 1000, f64(hist.max_ns) / 1000,
		d.opts.connections, d.opts.depth, d.opts.loops)
	fmt.println(strings.to_string(b))
}

main :: proc() {
	o, self_test, ok := parse_options(os.args[1:])
	if !ok {
		os.exit(2)
	}
	if self_test {
		if !run_self_test() {
			os.exit(1)
		}
		return
	}
	d: Driver
	if !setup_driver(&d, o) {
		os.exit(2)
	}
	defer free_driver(&d)
	requests, wrong, missing, started := run_driver(&d)
	print_result(&d, requests, wrong, missing)
	if !started || wrong + missing > 0 || requests == 0 {
		os.exit(1)
	}
}
