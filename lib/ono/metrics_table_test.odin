package ono

import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"

@(private)
met_contains :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 || len(needle) > len(haystack) {
		return false
	}
	for i in 0 ..= len(haystack) - len(needle) {
		if haystack[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

@(test)
test_metrics_count_write_and_zero_series :: proc(t: ^testing.T) {
	routes := [2]string{"/a", "/b"}
	buckets := [4]f64{0.005, 0.01, 0.1, 1}
	m: Metrics_Table
	if !testing.expect_value(t, metrics_init(&m, routes[:], 4, buckets[:], "app_"), "") {
		return
	}
	defer metrics_destroy(&m)
	for i in 0 ..< 4 {
		testing.expect_value(t, uintptr(m.shards[i]) % METRICS_SHARD_ALIGN, uintptr(0))
		if i < 3 {
			diff := i64(uintptr(m.shards[i + 1]) - uintptr(m.shards[i]))
			testing.expectf(t, diff >= METRICS_SHARD_ALIGN, "shards %d and %d too close: %d", i, i + 1, diff)
		}
	}

	metrics_begin(&m, 0)
	metrics_begin(&m, 0)
	metrics_begin(&m, 2)
	out: [dynamic]u8
	defer delete(out)
	_ = append(&out, ..transmute([]u8)string("head "))
	testing.expect(t, metrics_write(&m, &out), "write with in progress")
	text := string(out[:])
	testing.expect(t, met_contains(text, "head "), "write kept old text")
	testing.expect(t, met_contains(text, "\napp_http_requests_in_progress 3\n"), "in progress gauge")
	clear(&out)

	metrics_end(&m, 0, 0, "GET", 200, 3_000_000, 10)
	metrics_end(&m, 0, 0, "GET", 200, 3_000_000, 20)
	metrics_end(&m, 2, 1, "POST", 404, 2_000_000_000, 0)
	metrics_end(&m, 3, -1, "BREW", 500, 0, 0)
	metrics_end(&m, 0, 0, "TRACE", 201, 1_000_000, 5)
	metrics_begin(&m, 1)
	metrics_end(&m, 1, -1, "GET", 200, 1_000_000, 0)

	testing.expect(t, metrics_write(&m, &out), "write")
	text = string(out[:])
	testing.expect(t, met_contains(text, `app_http_requests_total{method="GET",route="/a",status="200"} 2`), "GET /a 200")
	testing.expect(t, met_contains(text, `app_http_requests_total{method="other",route="/a",status="201"} 1`), "other /a 201")
	testing.expect(t, met_contains(text, `app_http_requests_total{method="POST",route="/b",status="404"} 1`), "POST /b 404")
	testing.expect(t, met_contains(text, `app_http_requests_total{method="other",route="",status="500"} 1`), "other no route 500")
	testing.expect(t, met_contains(text, `app_http_requests_total{method="GET",route="",status="200"} 1`), "GET no route 200")
	testing.expect(t, !met_contains(text, `app_http_requests_total{method="GET",route="/b",status="200"`), "zero series left out")
	testing.expect(t, met_contains(text, `app_http_request_duration_seconds_bucket{route="/a",le="0.005"} 3`), "histogram le .005")
	testing.expect(t, met_contains(text, `app_http_request_duration_seconds_bucket{route="/a",le="+Inf"} 3`), "histogram inf")
	testing.expect(t, met_contains(text, `app_http_request_duration_seconds_count{route="/a"} 3`), "histogram count")
	testing.expect(t, met_contains(text, `app_http_request_duration_seconds_sum{route="/a"} 0.007`), "histogram sum")
	testing.expect(t, met_contains(text, `app_http_request_duration_seconds_bucket{route="/b",le="1"} 0`), "slow bucket")
	testing.expect(t, met_contains(text, `app_http_response_body_bytes_total{route="/a"} 35`), "body bytes")
	testing.expect(t, !met_contains(text, `app_http_response_body_bytes_total{route="/b"`), "zero body bytes left out")
	testing.expect(t, !met_contains(text, "\napp_http_requests_in_progress "), "zero gauge left out")
}

@(test)
test_metrics_escape_prefix_and_empty :: proc(t: ^testing.T) {
	routes := [1]string{"/q\"x\\y\nz"}
	buckets := [1]f64{0.1}
	m: Metrics_Table
	if !testing.expect_value(t, metrics_init(&m, routes[:], 1, buckets[:], "my_app_"), "") {
		return
	}
	defer metrics_destroy(&m)
	out: [dynamic]u8
	defer delete(out)
	testing.expect(t, metrics_write(&m, &out), "empty write")
	empty_text := string(out[:])
	testing.expect(t, !met_contains(empty_text, "\nmy_app_http_requests_total{"), "no request series yet")
	clear(&out)
	metrics_begin(&m, 0)
	metrics_end(&m, 0, 0, "GET", 200, 20_000_000, 4)
	testing.expect(t, metrics_write(&m, &out), "escaped write")
	text := string(out[:])
	testing.expect(t, met_contains(text, "route=\"/q\\\"x\\\\y\\nz\""), "escaped route label")
	testing.expect(t, met_contains(text, `my_app_http_request_duration_seconds_bucket{route="/q\"x\\y\nz",le="0.1"} 1`), "escaped histogram label")
}

@(test)
test_metrics_init_problems_and_memory :: proc(t: ^testing.T) {
	routes := [2]string{"/a", "/b"}
	buckets := [3]f64{0.1, 0.2, 0.5}
	m: Metrics_Table
	testing.expect(t, metrics_init(&m, routes[:], 0, buckets[:], "") != "", "zero loops")
	testing.expect(t, metrics_init(&m, routes[:], 1, nil, "") != "", "no buckets")
	bad := [2]f64{0.2, 0.1}
	testing.expect(t, metrics_init(&m, routes[:], 1, bad[:], "") != "", "unsorted buckets")
	neg := [1]f64{-1}
	testing.expect(t, metrics_init(&m, routes[:], 1, neg[:], "") != "", "negative bucket")
	nan := [1]f64{transmute(f64)u64(0x7ff8000000000000)}
	testing.expect(t, metrics_init(&m, routes[:], 1, nan[:], "") != "", "NaN bucket")
	testing.expect(t, metrics_init(&m, routes[:], 1, buckets[:], "1bad") != "", "bad prefix")
	testing.expect(t, metrics_init(&m, routes[:], 1, buckets[:], "a-b") != "", "bad prefix char")

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	hundred: [100]string
	for i in 0 ..< len(hundred) {
		hundred[i] = "/api/items/:id"
	}
	many_buckets: [15]f64 = {0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 25, 50, 100, 500}
	if !testing.expect_value(t, metrics_init(&m, hundred[:], 2, many_buckets[:], "app_", alloc), "") {
		return
	}
	per_loop := len(m.block) / 2
	testing.expectf(t, per_loop <= 48 * 1024, "100 routes cost %d bytes per loop", per_loop)
	testing.expect(t, m.req_cap == 1024, "request table capacity")
	metrics_destroy(&m)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}

@(private)
Met_Worker :: struct {
	m:     ^Metrics_Table,
	loop:  int,
	count: int,
}

@(private)
met_worker_proc :: proc(data: rawptr) {
	w := cast(^Met_Worker)data
	for _ in 0 ..< w.count {
		metrics_begin(w.m, w.loop)
		metrics_end(w.m, w.loop, 0, "GET", 200, 2_000_000, 7)
	}
}

@(private)
Met_Reader :: struct {
	m:       ^Metrics_Table,
	stop:    int,
	ready:   int,
	scrapes: int,
	failed:  int,
}

@(private)
met_reader_proc :: proc(data: rawptr) {
	r := cast(^Met_Reader)data
	out: [dynamic]u8
	defer delete(out)
	sync.atomic_store(&r.ready, 1)
	for sync.atomic_load(&r.stop) == 0 {
		clear(&out)
		if !metrics_write(r.m, &out) || len(out) == 0 {
			r.failed += 1
		}
		r.scrapes += 1
	}
}

@(test)
test_metrics_concurrent_four_writers_one_reader :: proc(t: ^testing.T) {
	routes := [2]string{"/x", "/y"}
	buckets := [5]f64{0.001, 0.01, 0.1, 1, 10}
	m: Metrics_Table
	if !testing.expect_value(t, metrics_init(&m, routes[:], 4, buckets[:], ""), "") {
		return
	}
	defer metrics_destroy(&m)
	reader := Met_Reader{m = &m}
	reader_thread := thread.create_and_start_with_data(cast(rawptr)&reader, met_reader_proc)
	if !testing.expect(t, reader_thread != nil, "reader thread") {
		return
	}
	for sync.atomic_load(&reader.ready) == 0 {
		// Wait until the reader is running before the writers start.
	}
	workers: [4]Met_Worker
	threads: [4]^thread.Thread
	count := 4000
	for i in 0 ..< 4 {
		workers[i] = Met_Worker{m = &m, loop = i, count = count}
		threads[i] = thread.create_and_start_with_data(cast(rawptr)&workers[i], met_worker_proc)
		if !testing.expect(t, threads[i] != nil, "worker thread") {
			return
		}
	}
	for i in 0 ..< 4 {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
	sync.atomic_store(&reader.stop, 1)
	thread.join(reader_thread)
	thread.destroy(reader_thread)
	testing.expect_value(t, reader.failed, 0)
	testing.expect(t, reader.scrapes > 0, "reader did not scrape")

	out: [dynamic]u8
	defer delete(out)
	testing.expect(t, metrics_write(&m, &out), "final write")
	text := string(out[:])
	total := 4 * count
	testing.expect(t, met_contains(text, `http_requests_total{method="GET",route="/x",status="200"} 16000`), "exact total")
	testing.expect(t, met_contains(text, `http_request_duration_seconds_count{route="/x"} 16000`), "exact histogram count")
	testing.expect(t, met_contains(text, `http_response_body_bytes_total{route="/x"} 112000`), "exact body bytes")
	testing.expect(t, met_contains(text, `http_request_duration_seconds_sum{route="/x"} 32`), "exact duration sum")
	testing.expect(t, !met_contains(text, "\nhttp_requests_in_progress "), "in progress back to zero")
	_ = total
}
