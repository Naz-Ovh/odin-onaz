package ono

import "core:os"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import ono_upload "onaz:ono/upload"

@(test)
test_post_files_bad_names :: proc(t: ^testing.T) {
	for good in ([4]string{"report.txt", "a", "Photo 1.jpg", "CONSOLE"}) {
		testing.expectf(t, ono_upload.plain_name_ok(good), "%q must be accepted", good)
	}
	for bad in ([13]string{"", "../evil.txt", "sub/evil.txt", "sub\\evil.txt", "..", ".", "a:b", "name.", "name ", "CON", "con.txt", "COM1", "a..b"}) {
		testing.expectf(t, !ono_upload.plain_name_ok(bad), "%q must be refused", bad)
	}
	dir := files_test_dir(t, "upload_files_badname")
	defer files_test_clean(dir)
	sub_dir := files_test_subdir(t, dir, "subroute")
	defer delete(sub_dir, context.allocator)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/trav", files_test_ok, Save_Options{folder = dir, name = files_name_traversal})) {
		return
	}
	if !testing.expect(t, post_files(&app, "/sub", files_test_ok, Save_Options{folder = sub_dir, name = files_name_subdir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	parts := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "hello"}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	files_test_expect(t, rs.port, "/trav", body, 500, "invalid file name")
	testing.expect_value(t, files_test_count(dir), 1)
	testing.expect_value(t, files_test_count(sub_dir), 0)
	evil := files_test_join("build/.tmp", "evil.txt")
	defer delete(evil, context.allocator)
	if os.exists(evil) {
		testing.expect(t, false, "a traversal file was written outside the folder")
		_ = os.remove(evil)
	}
	files_test_expect(t, rs.port, "/sub", body, 500, "invalid file name")
	testing.expect_value(t, files_test_count(sub_dir), 0)
}

@(test)
test_post_files_existing_name_and_custom_name :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_existing")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir, name = files_name_fixed})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	first := files_test_build("Ef5-test-boundary", []Files_Test_Part{{field = "f", filename = "given.txt", ctype = "text/plain", data = "first"}})
	defer delete(first, context.allocator)
	files_test_expect(t, rs.port, "/upload", first, 200, "ok")
	testing.expect_value(t, string(app.state.given[:app.state.given_len]), "given.txt")
	fixed_path := files_test_join(dir, "fixed.txt")
	defer delete(fixed_path, context.allocator)
	data, rok := files_test_read(fixed_path)
	if testing.expect(t, rok) {
		testing.expect_value(t, string(data), "first")
		delete(data, context.allocator)
	}
	second := files_test_build("Ef5-test-boundary", []Files_Test_Part{{field = "f", filename = "other.txt", ctype = "text/plain", data = "second"}})
	defer delete(second, context.allocator)
	answer_buf: [512]u8
	status, _, ok := files_test_send(rs.port, second, -1, answer_buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 409)
	data2, rok2 := files_test_read(fixed_path)
	if testing.expect(t, rok2) {
		testing.expect_value(t, string(data2), "first")
		delete(data2, context.allocator)
	}
	testing.expect(t, files_test_wait_count(dir, 1, 3 * time.Second), "the refused file stayed after its answer")
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 1)
}

@(test)
test_post_files_handler_error_removes :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_handlererr")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_err_handler, Save_Options{folder = dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	parts := []Files_Test_Part{
		{field = "a", filename = "a.txt", ctype = "text/plain", data = "one"},
		{field = "b", filename = "b.txt", ctype = "text/plain", data = "two"},
	}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	files_test_expect(t, rs.port, "/upload", body, 422, "handler refused")
	testing.expect(t, files_test_wait_count(dir, 0, 3 * time.Second), "files stayed after the handler refused")
}

@(test)
test_post_files_large_single_send :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_large")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	size := 3 * 1024 * 1024
	payload := make([]u8, size, context.allocator)
	for i in 0 ..< size {
		payload[i] = u8(i % 251)
	}
	defer delete(payload, context.allocator)
	parts := []Files_Test_Part{{field = "f", filename = "big.bin", ctype = "application/octet-stream", data = string(payload)}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	files_test_expect(t, rs.port, "/upload", body, 200, "ok")
	infos, ok := files_test_infos(dir)
	if !testing.expect(t, ok) {
		return
	}
	defer files_test_infos_delete(infos)
	testing.expect_value(t, len(infos), 1)
	if len(infos) == 1 {
		path := files_test_join(dir, infos[0].name)
		data, rok := files_test_read(path)
		delete(path, context.allocator)
		if testing.expect(t, rok) {
			testing.expect_value(t, len(data), size)
			same := len(data) == size
			if same {
				for i in 0 ..< size {
					if data[i] != payload[i] {
						same = false
						break
					}
				}
			}
			testing.expect(t, same, "large file content differs")
			delete(data, context.allocator)
		}
	}
}

@(private = "file")
Files_Test_Job :: struct {
	port:   int,
	index:  int,
	body:   []u8,
	ready:  ^sync.Sema,
	go:     ^sync.Sema,
	ok:     bool,
	status: int,
}

@(private = "file")
files_test_job_run :: proc(data: rawptr) {
	job := cast(^Files_Test_Job)data
	client, connected := client_dial(job.port)
	if !connected {
		sync.sema_post(job.ready)
		return
	}
	defer client_close(&client)
	_ = net_set_timeout(&client, 30 * time.Second)
	sync.sema_post(job.ready)
	sync.sema_wait(job.go)
	head := files_test_head("/upload", len(job.body), files_test_boundary(job.body))
	defer delete(head, context.allocator)
	if !client_send_str(&client, head) {
		return
	}
	if !files_test_send_bytes(&client, job.body) {
		return
	}
	answer_buf: [512]u8
	status, _, read_ok := wire_read_answer(&client, answer_buf[:])
	job.status = status
	job.ok = read_ok && status == 200
}

@(test)
test_post_files_ten_concurrent :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_concurrent")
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
	size := 2 * 1024 * 1024
	jobs: [10]Files_Test_Job
	threads: [10]^thread.Thread
	ready, go: sync.Sema
	for i in 0 ..< 10 {
		payload := make([]u8, size, context.allocator)
		for j in 0 ..< size {
			payload[j] = u8(i + 1)
		}
		parts := []Files_Test_Part{{field = "f", filename = "big.bin", ctype = "application/octet-stream", data = string(payload)}}
		body := files_test_build("Ef5-test-boundary", parts)
		delete(payload, context.allocator)
		jobs[i] = Files_Test_Job{port = rs.port, index = i, body = body, ready = &ready, go = &go}
		threads[i] = thread.create_and_start_with_data(&jobs[i], files_test_job_run)
		if threads[i] == nil {
			sync.sema_post(&ready)
		}
	}
	for _ in jobs {
		sync.sema_wait(&ready)
	}
	for _ in jobs {
		sync.sema_post(&go)
	}
	for i in 0 ..< 10 {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
		testing.expectf(t, jobs[i].ok, "upload %d failed with status %d", i, jobs[i].status)
		delete(jobs[i].body, context.allocator)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 10)
	infos, ok := files_test_infos(dir)
	if !testing.expect(t, ok) {
		return
	}
	defer files_test_infos_delete(infos)
	testing.expect_value(t, len(infos), 10)
	marks := 0
	for info in infos {
		testing.expect_value(t, int(info.size), size)
		path := files_test_join(dir, info.name)
		data, rok := files_test_read(path)
		delete(path, context.allocator)
		if testing.expect(t, rok) && len(data) > 0 {
			marks |= 1 << uint(data[0])
			delete(data, context.allocator)
		}
	}
	testing.expect_value(t, marks, (1 << 11) - 2)
}
