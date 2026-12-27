package ono

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private = "file")
Pool_Slow_Job :: struct {
	port:         int,
	body:         []u8,
	split:        int,
	ready:        ^sync.Sema,
	release:      ^i32,
	finish_after: bool,
	ok:           bool,
	status:       int,
}

// pool_slow_run sends one upload slowly: a head start, then one byte every 50 ms
// until released, then the rest of the body and the answer when asked to finish.
@(private = "file")
pool_slow_run :: proc(data: rawptr) {
	job := cast(^Pool_Slow_Job)data
	client, connected := client_dial(job.port)
	if !connected {
		sync.sema_post(job.ready)
		return
	}
	defer client_close(&client)
	_ = net_set_timeout(&client, 60 * time.Second)
	head := files_test_head("/upload", len(job.body), files_test_boundary(job.body))
	defer delete(head, context.allocator)
	if !client_send_str(&client, head) {
		sync.sema_post(job.ready)
		return
	}
	if !files_test_send_bytes(&client, job.body[:job.split]) {
		sync.sema_post(job.ready)
		return
	}
	sync.sema_post(job.ready)
	idx := job.split
	for sync.atomic_load(job.release) == 0 {
		if job.finish_after && idx < len(job.body) {
			if !files_test_send_bytes(&client, job.body[idx:idx + 1]) {
				return
			}
			idx += 1
		}
		time.sleep(50 * time.Millisecond)
	}
	if !job.finish_after {
		return
	}
	if idx < len(job.body) && !files_test_send_bytes(&client, job.body[idx:]) {
		return
	}
	answer_buf: [64]u8
	status, _, read_ok := wire_read_answer(&client, answer_buf[:])
	job.status = status
	job.ok = read_ok && status == 200
}

// pool_slow_body builds one small upload body whose file data has data_len bytes.
@(private = "file")
pool_slow_body :: proc(data_len: int, fill: u8) -> []u8 {
	data := make([]u8, data_len, context.allocator)
	for i in 0 ..< data_len {
		data[i] = fill
	}
	parts := []Files_Test_Part{{field = "f", filename = "slow.bin", ctype = "application/octet-stream", data = string(data)}}
	body := files_test_build("Ef5-test-boundary", parts)
	delete(data, context.allocator)
	return body
}

// pool_slow_start launches count slow jobs on one shared body and waits until every
// one of them sent its first piece.
@(private = "file")
pool_slow_start :: proc(t: ^testing.T, port: int, body: []u8, split: int, count: int, release: ^i32, finish_after: bool) -> ([]Pool_Slow_Job, [60]^thread.Thread) {
	jobs := make([]Pool_Slow_Job, count, context.allocator)
	threads: [60]^thread.Thread
	ready: sync.Sema
	for i in 0 ..< count {
		jobs[i] = Pool_Slow_Job{port = port, body = body, split = split, ready = &ready, release = release, finish_after = finish_after}
		threads[i] = thread.create_and_start_with_data(&jobs[i], pool_slow_run)
		if threads[i] == nil {
			sync.sema_post(&ready)
		}
	}
	for _ in jobs {
		if !testing.expect(t, sync.sema_wait_with_timeout(&ready, 10 * time.Second), "a slow upload never started") {
			break
		}
	}
	return jobs, threads
}

// pool_slow_join joins the slow job threads of one test.
@(private = "file")
pool_slow_join :: proc(threads: []^thread.Thread) {
	for th in threads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
}

// pool_fast_handler answers at once on a blocking thread.
@(private = "file")
pool_fast_handler :: proc(c: ^Ctx(Files_Test_State)) -> Res {
	_ = c
	return text(200, "ok")
}

// pool_send_once sends one whole upload on a fresh connection and reads its answer.
@(private = "file")
pool_send_once :: proc(t: ^testing.T, port: int, body: []u8) -> (int, bool) {
	client, connected := client_dial(port)
	if !testing.expect(t, connected) {
		return 0, false
	}
	defer client_close(&client)
	_ = net_set_timeout(&client, 60 * time.Second)
	head := files_test_head("/upload", len(body), files_test_boundary(body))
	defer delete(head, context.allocator)
	if !testing.expect(t, client_send_str(&client, head)) {
		return 0, false
	}
	if !testing.expect(t, files_test_send_bytes(&client, body)) {
		return 0, false
	}
	answer_buf: [64]u8
	status, _, read_ok := wire_read_answer(&client, answer_buf[:])
	return status, read_ok
}

// files_track_active returns how many upload stores of the app are still open.
@(private = "file")
files_track_active :: proc(app: ^App($S)) -> int {
	sync.mutex_lock(&app._files_track.mu)
	defer sync.mutex_unlock(&app._files_track.mu)
	return app._files_track.active
}

// files_wait_track waits until the open upload count of the app is want.
@(private = "file")
files_wait_track :: proc(app: ^App($S), want: int, timeout: time.Duration) -> bool {
	deadline := time.tick_now()
	for files_track_active(app) != want {
		if time.tick_since(deadline) > timeout {
			return false
		}
		time.sleep(5 * time.Millisecond)
	}
	return true
}

@(test)
test_post_files_slow_uploads_do_not_hold_pool :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_slowpool")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{}, App_Options{blocking_threads = 2, blocking_waiting = 16})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	get_blocking(&app, "/block", pool_fast_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	body := pool_slow_body(300, 's')
	defer delete(body, context.allocator)
	release: i32
	jobs, threads := pool_slow_start(t, rs.port, body, len(body) - 40, 60, &release, true)
	defer delete(jobs, context.allocator)
	defer pool_slow_join(threads[:])
	// One normal 5 MiB upload and one blocking handler finish while the slow
	// uploads are still open; their keeper jobs must not hold the pool threads.
	size := 5 * 1024 * 1024
	payload := make([]u8, size, context.allocator)
	for i in 0 ..< size {
		payload[i] = u8(i % 251)
	}
	parts := []Files_Test_Part{{field = "f", filename = "big.bin", ctype = "application/octet-stream", data = string(payload)}}
	big_body := files_test_build("Ef5-test-boundary", parts)
	delete(payload, context.allocator)
	defer delete(big_body, context.allocator)
	began := time.tick_now()
	big_status, big_ok := pool_send_once(t, rs.port, big_body)
	testing.expect(t, big_ok)
	testing.expect_value(t, big_status, 200)
	testing.expect(t, time.tick_since(began) < 30 * time.Second, "the normal upload waited for the slow ones")
	blocker, connected := client_dial(rs.port)
	if testing.expect(t, connected) {
		defer client_close(&blocker)
		_ = net_set_timeout(&blocker, 60 * time.Second)
		began = time.tick_now()
		testing.expect(t, client_send_str(&blocker, "GET /block HTTP/1.1\r\nHost: x\r\n\r\n"))
		answer_buf: [64]u8
		status, _, read_ok := wire_read_answer(&blocker, answer_buf[:])
		testing.expect(t, read_ok)
		testing.expect_value(t, status, 200)
		testing.expect(t, time.tick_since(began) < 30 * time.Second, "the blocking handler waited for the slow uploads")
	}
	sync.atomic_store(&release, 1)
	pool_slow_join(threads[:])
	for i in 0 ..< len(threads) {
		threads[i] = nil
	}
	for job in jobs {
		testing.expectf(t, job.ok, "a slow upload failed with status %d", job.status)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 61)
	testing.expect(t, files_test_wait_count(dir, 61, 5 * time.Second), "not every upload file appeared")
	infos, ok := files_test_infos(dir)
	if testing.expect(t, ok) {
		defer files_test_infos_delete(infos)
		big_found := false
		for info in infos {
			if int(info.size) == size {
				big_found = true
			}
		}
		testing.expect(t, big_found, "the 5 MiB file is missing")
	}
}

@(private = "file")
Pool_Many_Job :: struct {
	port:      int,
	thread_no: int,
	count:     int,
	seed:      u32,
	failures:  ^i32,
}

// pool_many_content builds the checked content of upload number index.
@(private = "file")
pool_many_content :: proc(index: int) -> []u8 {
	content := make([]u8, 240, context.allocator)
	digits := "0123456789"
	v := index
	for pos := 5; pos >= 0; pos -= 1 {
		content[pos] = digits[v % 10]
		v /= 10
	}
	fill := u8('A' + index % 26)
	for i in 6 ..< len(content) {
		content[i] = fill
	}
	return content
}

// pool_many_run sends count small uploads with random piece sizes on one thread.
@(private = "file")
pool_many_run :: proc(data: rawptr) {
	job := cast(^Pool_Many_Job)data
	state := job.seed
	for n in 0 ..< job.count {
		index := job.thread_no * job.count + n
		content := pool_many_content(index)
		parts := []Files_Test_Part{{field = "f", filename = "f.bin", ctype = "application/octet-stream", data = string(content)}}
		body := files_test_build("Ef5-test-boundary", parts)
		delete(content, context.allocator)
		client, connected := client_dial(job.port)
		if !connected {
			sync.atomic_add(job.failures, 1)
			delete(body, context.allocator)
			continue
		}
		_ = net_set_timeout(&client, 20 * time.Second)
		head := files_test_head("/upload", len(body), files_test_boundary(body))
		if !client_send_str(&client, head) {
			sync.atomic_add(job.failures, 1)
		} else {
			off := 0
			pieces := 0
			for off < len(body) {
				state = state * 1664525 + 1013904223
				chunk := 1 + int((state >> 16) % 113)
				end := min(off + chunk, len(body))
				if !files_test_send_bytes(&client, body[off:end]) {
					sync.atomic_add(job.failures, 1)
					break
				}
				off = end
				pieces += 1
				if pieces % 8 == 0 {
					time.sleep(time.Millisecond)
				}
			}
			answer_buf: [64]u8
			status, _, read_ok := wire_read_answer(&client, answer_buf[:])
			if !read_ok || status != 200 {
				sync.atomic_add(job.failures, 1)
			}
		}
		delete(head, context.allocator)
		client_close(&client)
		delete(body, context.allocator)
	}
}

@(test)
test_post_files_many_small_random_pieces :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_many")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_concurrent, Save_Options{folder = dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	failures: i32
	jobs: [4]Pool_Many_Job
	threads: [4]^thread.Thread
	for i in 0 ..< len(jobs) {
		jobs[i] = Pool_Many_Job{port = rs.port, thread_no = i, count = 250, seed = u32(12345 + i * 777), failures = &failures}
		threads[i] = thread.create_and_start_with_data(&jobs[i], pool_many_run)
		if threads[i] == nil {
			sync.atomic_add(&failures, 1)
		}
	}
	for th in threads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
	testing.expect_value(t, sync.atomic_load(&failures), 0)
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 1000)
	testing.expect(t, files_test_wait_count(dir, 1000, 10 * time.Second), "not every small file appeared")
	infos, ok := files_test_infos(dir)
	if !testing.expect(t, ok) {
		return
	}
	defer files_test_infos_delete(infos)
	seen: [1000]bool
	parsed := 0
	for info in infos {
		path := files_test_join(dir, info.name)
		content, rok := files_test_read(path)
		delete(path, context.allocator)
		if !testing.expect(t, rok) {
			continue
		}
		if !testing.expect_value(t, len(content), 240) {
			delete(content, context.allocator)
			continue
		}
		index := 0
		for pos in 0 ..< 6 {
			index = index * 10 + int(content[pos] - '0')
		}
		fill := u8('A' + index % 26)
		same := index >= 0 && index < 1000 && !seen[index]
		for i in 6 ..< len(content) {
			if content[i] != fill {
				same = false
			}
		}
		testing.expect(t, same, "a small file content differs")
		if index >= 0 && index < 1000 {
			seen[index] = true
			parsed += 1
		}
		delete(content, context.allocator)
	}
	testing.expect_value(t, parsed, 1000)
}

// pool_open_held dials one upload and sends its head and most of its body.
@(private = "file")
pool_open_held :: proc(t: ^testing.T, port: int, head: string, body: []u8) -> (Socket_Client, bool) {
	client, connected := client_dial(port)
	if !testing.expect(t, connected) {
		return {}, false
	}
	_ = net_set_timeout(&client, 15 * time.Second)
	if !testing.expect(t, client_send_str(&client, head)) {
		client_close(&client)
		return {}, false
	}
	if !testing.expect(t, files_test_send_bytes(&client, body[:len(body) - 8])) {
		client_close(&client)
		return {}, false
	}
	return client, true
}

@(test)
test_post_files_upload_limit_frees_slots :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_limit")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{}, App_Options{max_file_uploads = 2})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	body := pool_slow_body(64, 'h')
	defer delete(body, context.allocator)
	head := files_test_head("/upload", len(body), files_test_boundary(body))
	defer delete(head, context.allocator)
	first, fok := pool_open_held(t, rs.port, head, body)
	if !testing.expect(t, fok) {
		return
	}
	defer client_close(&first)
	second, sok := pool_open_held(t, rs.port, head, body)
	if !testing.expect(t, sok) {
		return
	}
	testing.expect(t, files_wait_track(&app, 2, 3 * time.Second), "the two held uploads were not counted")
	third, tok := client_dial(rs.port)
	if testing.expect(t, tok) {
		defer client_close(&third)
		_ = net_set_timeout(&third, 15 * time.Second)
		testing.expect(t, client_send_str(&third, head))
		answer_buf: [64]u8
		status, _, read_ok := wire_read_answer(&third, answer_buf[:])
		testing.expect(t, read_ok, "the over-limit upload got no answer")
		testing.expect_value(t, status, 503)
	}
	testing.expect(t, files_test_send_bytes(&first, body[len(body) - 8:]))
	answer_buf: [64]u8
	status, _, read_ok := wire_read_answer(&first, answer_buf[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect(t, files_wait_track(&app, 1, 3 * time.Second), "the ended upload kept its slot")
	probe_status, probe_ok := pool_send_once(t, rs.port, body)
	testing.expect(t, probe_ok)
	testing.expect_value(t, probe_status, 200)
	testing.expect(t, files_wait_track(&app, 1, 3 * time.Second), "the probe kept its slot")
	client_close(&second)
	testing.expect(t, files_wait_track(&app, 0, 3 * time.Second), "the cut upload kept its slot")
	probe_status, probe_ok = pool_send_once(t, rs.port, body)
	testing.expect(t, probe_ok)
	testing.expect_value(t, probe_status, 200)
	testing.expect(t, files_wait_track(&app, 0, 3 * time.Second), "the second probe kept its slot")
	fail_one, fok2 := pool_open_held(t, rs.port, head, body)
	if !testing.expect(t, fok2) {
		return
	}
	defer client_close(&fail_one)
	hold_one, hok := pool_open_held(t, rs.port, head, body)
	if !testing.expect(t, hok) {
		return
	}
	testing.expect(t, files_wait_track(&app, 2, 3 * time.Second), "the held uploads were not counted again")
	junk := transmute([]u8)string("junkjunk")
	testing.expect(t, files_test_send_bytes(&fail_one, junk))
	status, _, read_ok = wire_read_answer(&fail_one, answer_buf[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 400)
	testing.expect(t, files_wait_track(&app, 1, 3 * time.Second), "the failed upload kept its slot")
	probe_status, probe_ok = pool_send_once(t, rs.port, body)
	testing.expect(t, probe_ok)
	testing.expect_value(t, probe_status, 200)
	client_close(&hold_one)
	testing.expect(t, files_wait_track(&app, 0, 3 * time.Second), "the last held upload kept its slot")
	testing.expect(t, files_test_wait_count(dir, 4, 3 * time.Second), "unexpected files after the limit test")
}

@(test)
test_post_files_stop_many_slow_uploads :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_stopmany")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{}, App_Options{blocking_threads = 2})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	body := pool_slow_body(50000, 's')
	defer delete(body, context.allocator)
	release: i32
	jobs, threads := pool_slow_start(t, rs.port, body, len(body) - 100, 60, &release, false)
	defer delete(jobs, context.allocator)
	defer pool_slow_join(threads[:])
	time.sleep(300 * time.Millisecond)
	testing.expect(t, files_test_wait_temp(dir, 3 * time.Second), "no temporary file appeared")
	began := time.tick_now()
	stop(&rs)
	testing.expect(t, time.tick_since(began) < 10 * time.Second, "stop waited for the slow uploads")
	sync.atomic_store(&release, 1)
	pool_slow_join(threads[:])
	for i in 0 ..< len(threads) {
		threads[i] = nil
	}
	testing.expect_value(t, files_test_count(dir), 0)
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 0)
}
