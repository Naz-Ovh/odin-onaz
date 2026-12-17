// Built-in multi-threaded HTTP bruteforce runner across all active DB drivers.
package main

import "core:fmt"
import "core:sort"
import "core:thread"
import "core:time"

Stress_Worker :: struct {
	id:        int,
	port:      int,
	drivers:   []string,
	num_reqs:  int,
	ok_count:  int,
	err_count: int,
	latencies: [dynamic]i64,
}

Stress_Summary :: struct {
	total_reqs: int,
	ok_reqs:    int,
	err_reqs:   int,
	wall_ms:    f64,
	rps:        f64,
	p50_us:     i64,
	p95_us:     i64,
	p99_us:     i64,
	vmhwm_kib:  int,
}

@(private)
stress_step :: proc(client: ^Mini_HTTP_Client, w: ^Stress_Worker, step: int, path_buf: []u8, json_buf: []u8, resp_buf: []u8) -> bool {
	cycle := step / 6
	op := step % 6
	drv := w.drivers[cycle % len(w.drivers)]
	id := i64(w.id) * 10_000_000 + i64(cycle) + 1
	switch op {
	case 0:
		path := fmt.bprintf(path_buf, "/api/%s/items", drv)
		payload := fmt.bprintf(json_buf, "{{\"id\":%d,\"name\":\"stress-%d\",\"value\":%d,\"note\":\"n-%d\"}}", id, cycle, cycle * 7, cycle)
		st, _, ok := mini_http_exchange(client, "POST", path, transmute([]u8)payload, resp_buf)
		return ok && st == 201
	case 1:
		path := fmt.bprintf(path_buf, "/api/%s/items/%d", drv, id)
		st, _, ok := mini_http_exchange(client, "GET", path, nil, resp_buf)
		return ok && st == 200
	case 2:
		path := fmt.bprintf(path_buf, "/api/%s/items/%d", drv, id)
		payload := fmt.bprintf(json_buf, "{{\"name\":\"upd-%d\",\"value\":%d,\"note\":null}}", cycle, cycle * 9)
		st, _, ok := mini_http_exchange(client, "PUT", path, transmute([]u8)payload, resp_buf)
		return ok && st == 200
	case 3:
		path := fmt.bprintf(path_buf, "/api/%s/tx-test", drv)
		st, _, ok := mini_http_exchange(client, "POST", path, nil, resp_buf)
		return ok && st == 200
	case 4:
		path := fmt.bprintf(path_buf, "/api/%s/sqli-test", drv)
		st, _, ok := mini_http_exchange(client, "POST", path, nil, resp_buf)
		return ok && st == 200
	case 5:
		path := fmt.bprintf(path_buf, "/api/%s/items/%d", drv, id)
		st, _, ok := mini_http_exchange(client, "DELETE", path, nil, resp_buf)
		return ok && st == 200
	}
	return false
}

@(private)
stress_worker_main :: proc(data: rawptr) {
	w := (^Stress_Worker)(data)
	path_buf: [256]u8
	json_buf: [512]u8
	resp_buf: [16384]u8
	client: Mini_HTTP_Client
	defer mini_http_close(&client)
	if !mini_http_dial(&client, w.port) {
		w.err_count = w.num_reqs
		return
	}
	for step in 0 ..< w.num_reqs {
		if !client.open && !mini_http_dial(&client, w.port) {
			w.err_count += 1
			continue
		}
		t0 := time.tick_now()
		ok := stress_step(&client, w, step, path_buf[:], json_buf[:], resp_buf[:])
		us := i64(time.duration_microseconds(time.tick_since(t0)))
		append(&w.latencies, us)
		if ok {
			w.ok_count += 1
		} else {
			w.err_count += 1
		}
	}
}

run_stress :: proc(app: ^App_State, port, threads_n, total_reqs: int, allocator := context.allocator) -> Stress_Summary {
	drv_buf: [4]string
	drv_cnt := 0
	for s in app.slots {
		if s.enabled {
			drv_buf[drv_cnt] = s.slug
			drv_cnt += 1
		}
	}
	drivers := drv_buf[:drv_cnt]
	nthreads := max(threads_n, 1)
	workers := make([]Stress_Worker, nthreads, allocator)
	threads := make([]^thread.Thread, nthreads, allocator)
	defer {
		for &w in workers {
			delete(w.latencies)
		}
		delete(workers, allocator)
		delete(threads, allocator)
	}
	per := max(total_reqs / nthreads, 6)
	start := time.tick_now()
	for i in 0 ..< nthreads {
		workers[i] = Stress_Worker{
			id = i + 1,
			port = port,
			drivers = drivers,
			num_reqs = per,
			latencies = make([dynamic]i64, 0, per, allocator),
		}
		threads[i] = thread.create_and_start_with_data(rawptr(&workers[i]), stress_worker_main)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	wall_ms := f64(time.duration_nanoseconds(time.tick_since(start))) / 1e6
	all_lats := make([dynamic]i64, 0, per * nthreads, allocator)
	defer delete(all_lats)
	summary := Stress_Summary{wall_ms = wall_ms, vmhwm_kib = read_vmhwm_kib()}
	for w in workers {
		summary.ok_reqs += w.ok_count
		summary.err_reqs += w.err_count
		summary.total_reqs += w.ok_count + w.err_count
		for l in w.latencies {
			append(&all_lats, l)
		}
	}
	if summary.wall_ms > 0 {
		summary.rps = f64(summary.total_reqs) / (summary.wall_ms / 1000.0)
	}
	if len(all_lats) > 0 {
		sort.quick_sort(all_lats[:])
		summary.p50_us = all_lats[len(all_lats) / 2]
		summary.p95_us = all_lats[(len(all_lats) * 95) / 100]
		summary.p99_us = all_lats[(len(all_lats) * 99) / 100]
	}
	return summary
}
