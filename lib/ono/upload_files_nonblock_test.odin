package ono

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:time"
import ono_upload "onaz:ono/upload"

@(private = "file")
files_ping_handler :: proc(c: ^Ctx(Files_Test_State)) -> Res {
	_ = c
	return text(200, "pong")
}

// files_ping_ok asks the ping route once and tells whether it answered pong.
@(private = "file")
files_ping_ok :: proc(port: int) -> bool {
	client, connected := client_dial(port)
	if !connected {
		return false
	}
	defer client_close(&client)
	if !client_send_str(&client, "GET /ping HTTP/1.1\r\nHost: x\r\n\r\n") {
		return false
	}
	buf: [64]u8
	status, answer, read_ok := wire_read_answer(&client, buf[:])
	return read_ok && status == 200 && answer == "pong"
}

// files_ping_many asks the ping route count times on fresh connections.
@(private = "file")
files_ping_many :: proc(port: int, count: int) -> bool {
	for _ in 0 ..< count {
		if !files_ping_ok(port) {
			return false
		}
	}
	return true
}

@(private)
Slow_Case :: struct {
	folder:   string,
	kind:     ono_upload.Hook_Kind,
	delay_ms: int,
	used:     int,
	entered:  sync.Sema,
	go:       sync.Sema,
}

@(private)
slow_case_bits: uintptr

@(private)
slow_test_mu: sync.Mutex

// slow_case_store publishes the active slow case; Release pairs with the hook Acquire load.
@(private)
slow_case_store :: proc(c: ^Slow_Case) {
	sync.atomic_store_explicit(&slow_case_bits, transmute(uintptr)rawptr(c), .Release)
}

// slow_case_load reads the active slow case published by slow_case_store.
@(private)
slow_case_load :: proc() -> ^Slow_Case {
	bits := sync.atomic_load_explicit(&slow_case_bits, .Acquire)
	return cast(^Slow_Case)transmute(rawptr)bits
}

// slow_hook blocks or delays the first matching keeper step of the active case.
@(private)
slow_hook :: proc(folder: string, kind: ono_upload.Hook_Kind) {
	c := slow_case_load()
	if c == nil || folder != c.folder {
		return
	}
	if c.delay_ms > 0 {
		if kind == c.kind && sync.atomic_add(&c.used, 1) == 0 {
			sync.sema_post(&c.entered)
		}
		time.sleep(time.Duration(c.delay_ms) * time.Millisecond)
		return
	}
	if kind != c.kind {
		return
	}
	if sync.atomic_add(&c.used, 1) != 0 {
		return
	}
	sync.sema_post(&c.entered)
	sync.sema_wait(&c.go)
}

// slow_case_arm installs the hook and the case of one slow test. The mutex must be held.
@(private)
slow_case_arm :: proc(c: ^Slow_Case) {
	ono_upload.set_test_hook(slow_hook)
	slow_case_store(c)
}

// slow_case_disarm removes the hook and the case of one slow test.
@(private)
slow_case_disarm :: proc() {
	slow_case_store(nil)
	ono_upload.set_test_hook(nil)
}

@(test)
test_post_files_slow_finish_loop_free :: proc(t: ^testing.T) {
	sync.mutex_lock(&slow_test_mu)
	defer sync.mutex_unlock(&slow_test_mu)
	dir := files_test_dir(t, "upload_files_slowfinish")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	get(&app, "/ping", files_ping_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	fin_case := new(Slow_Case)
	defer free(fin_case)
	fin_case^ = Slow_Case{folder = dir, kind = .Finish}
	slow_case_arm(fin_case)
	defer slow_case_disarm()
	parts := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "hello-finisher"}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	head := files_test_head("/upload", len(body), files_test_boundary(body))
	defer delete(head, context.allocator)
	testing.expect(t, client_send_str(&client, head))
	testing.expect(t, files_test_send_bytes(&client, body))
	if !testing.expect(t, sync.sema_wait_with_timeout(&fin_case.entered, 3 * time.Second), "keeper never reached the finish") {
		return
	}
	started := time.tick_now()
	testing.expect(t, files_ping_many(rs.port, 50), "ping failed while the finish was slow")
	testing.expect(t, time.tick_since(started) < 5 * time.Second, "ping waited for the slow finish")
	sync.sema_post(&fin_case.go)
	answer_buf: [64]u8
	status, answer, read_ok := wire_read_answer(&client, answer_buf[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
	testing.expect(t, files_test_wait_count(dir, 1, 3 * time.Second), "finished file never appeared")
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 1)
}

@(test)
test_post_files_slow_write_cut_loop_free :: proc(t: ^testing.T) {
	sync.mutex_lock(&slow_test_mu)
	defer sync.mutex_unlock(&slow_test_mu)
	dir := files_test_dir(t, "upload_files_slowcut")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	get(&app, "/ping", files_ping_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	write_case := new(Slow_Case)
	defer free(write_case)
	write_case^ = Slow_Case{folder = dir, kind = .Write}
	slow_case_arm(write_case)
	defer slow_case_disarm()
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	testing.expect(t, net_set_timeout(&client, 10 * time.Second))
	head := "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Type: multipart/form-data; boundary=Ef5-test-boundary\r\nContent-Length: 10000000\r\n\r\n"
	testing.expect(t, client_send_str(&client, head))
	part_head := "--Ef5-test-boundary\r\nContent-Disposition: form-data; name=\"f\"; filename=\"f.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n"
	testing.expect(t, client_send_str(&client, part_head))
	data := make([]u8, 200 * 1024, context.allocator)
	for i in 0 ..< len(data) {
		data[i] = 'x'
	}
	defer delete(data, context.allocator)
	testing.expect(t, files_test_send_bytes(&client, data))
	if !testing.expect(t, sync.sema_wait_with_timeout(&write_case.entered, 3 * time.Second), "keeper never reached the write") {
		return
	}
	client_close(&client)
	testing.expect(t, files_ping_many(rs.port, 50), "ping failed while the cut was slow")
	sync.sema_post(&write_case.go)
	stop(&rs)
	testing.expect_value(t, files_test_count(dir), 0)
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 0)
}

@(test)
test_post_files_end_pause_client_leaves :: proc(t: ^testing.T) {
	sync.mutex_lock(&slow_test_mu)
	defer sync.mutex_unlock(&slow_test_mu)
	dir := files_test_dir(t, "upload_files_endleaves")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	get(&app, "/ping", files_ping_handler)
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	fin_case := new(Slow_Case)
	defer free(fin_case)
	fin_case^ = Slow_Case{folder = dir, kind = .Finish}
	slow_case_arm(fin_case)
	defer slow_case_disarm()
	parts := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "hello-leaver"}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	head := files_test_head("/upload", len(body), files_test_boundary(body))
	defer delete(head, context.allocator)
	testing.expect(t, client_send_str(&client, head))
	testing.expect(t, files_test_send_bytes(&client, body))
	if !testing.expect(t, sync.sema_wait_with_timeout(&fin_case.entered, 3 * time.Second), "keeper never reached the finish") {
		return
	}
	client_close(&client)
	testing.expect(t, files_ping_many(rs.port, 20), "ping failed while the end was paused")
	sync.sema_post(&fin_case.go)
	testing.expect(t, files_test_wait_count(dir, 0, 3 * time.Second), "file stayed after the client left during end")
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 0)
}

@(test)
test_post_files_end_pause_server_stops :: proc(t: ^testing.T) {
	sync.mutex_lock(&slow_test_mu)
	defer sync.mutex_unlock(&slow_test_mu)
	dir := files_test_dir(t, "upload_files_endstop")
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
	fin_case := new(Slow_Case)
	defer free(fin_case)
	fin_case^ = Slow_Case{folder = dir, kind = .Finish, delay_ms = 300}
	slow_case_arm(fin_case)
	defer slow_case_disarm()
	parts := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "hello-stop"}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	head := files_test_head("/upload", len(body), files_test_boundary(body))
	defer delete(head, context.allocator)
	testing.expect(t, client_send_str(&client, head))
	testing.expect(t, files_test_send_bytes(&client, body))
	if !testing.expect(t, sync.sema_wait_with_timeout(&fin_case.entered, 3 * time.Second), "keeper never reached the finish") {
		return
	}
	stop(&rs)
	testing.expect_value(t, files_test_count(dir), 0)
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 0)
}

@(test)
test_post_files_large_slow_disk_no_413 :: proc(t: ^testing.T) {
	sync.mutex_lock(&slow_test_mu)
	defer sync.mutex_unlock(&slow_test_mu)
	dir := files_test_dir(t, "upload_files_slowlarge")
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
	write_case := new(Slow_Case)
	defer free(write_case)
	write_case^ = Slow_Case{folder = dir, kind = .Write, delay_ms = 2}
	slow_case_arm(write_case)
	defer slow_case_disarm()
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
	testing.expect(t, files_test_wait_count(dir, 1, 3 * time.Second), "large file never appeared")
	infos, ok := files_test_infos(dir)
	if !testing.expect(t, ok) {
		return
	}
	defer files_test_infos_delete(infos)
	if len(infos) == 1 {
		testing.expect_value(t, int(infos[0].size), size)
	}
}

@(private = "file")
Files_Block_State :: struct {
	entered: sync.Sema,
	go:      sync.Sema,
}

// files_block_handler holds one blocking pool thread until the test releases it.
@(private = "file")
files_block_handler :: proc(c: ^Ctx(Files_Block_State)) -> Res {
	_ = c
	sync.sema_post(&c.app.entered)
	sync.sema_wait(&c.app.go)
	return text(200, "blocked")
}

// files_block_release_twice frees both held blocking handlers of the pool-full test.
@(private = "file")
files_block_release_twice :: proc(data: rawptr) {
	st := cast(^Files_Block_State)data
	sync.sema_post(&st.go)
	sync.sema_post(&st.go)
}

// files_block_ok is the post_files handler of the pool-full test.
@(private = "file")
files_block_ok :: proc(c: ^Ctx(Files_Block_State), files: []Saved_File) -> Res {
	_ = c
	_ = files
	return text(200, "ok")
}

@(test)
test_post_files_upload_limit_503 :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_poolfull")
	defer files_test_clean(dir)
	app := app_init(Files_Block_State, Files_Block_State{}, App_Options{blocking_threads = 1, blocking_waiting = 1, max_file_uploads = 1})
	defer app_destroy(&app)
	get_blocking(&app, "/block", files_block_handler)
	if !testing.expect(t, post_files(&app, "/upload", files_block_ok, Save_Options{folder = dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	defer files_block_release_twice(&app.state)
	blocker, connected_b := client_dial(rs.port)
	if !testing.expect(t, connected_b) {
		return
	}
	defer client_close(&blocker)
	testing.expect(t, net_set_timeout(&blocker, 10 * time.Second))
	testing.expect(t, client_send_str(&blocker, "GET /block HTTP/1.1\r\nHost: x\r\n\r\n"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 3 * time.Second), "blocking handler never entered") {
		return
	}
	parts := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "hello-limit"}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	first, connected1 := client_dial(rs.port)
	if !testing.expect(t, connected1) {
		return
	}
	defer client_close(&first)
	testing.expect(t, net_set_timeout(&first, 10 * time.Second))
	head := files_test_head("/upload", len(body), files_test_boundary(body))
	defer delete(head, context.allocator)
	testing.expect(t, client_send_str(&first, head))
	testing.expect(t, files_test_send_bytes(&first, body[:len(body) - 8]))
	second, connected2 := client_dial(rs.port)
	if !testing.expect(t, connected2) {
		return
	}
	defer client_close(&second)
	testing.expect(t, net_set_timeout(&second, 10 * time.Second))
	testing.expect(t, client_send_str(&second, head))
	buf: [128]u8
	status, _, read_ok := wire_read_answer(&second, buf[:])
	testing.expect(t, read_ok, "over-limit upload got no answer")
	testing.expect_value(t, status, 503)
	sync.sema_post(&app.state.go)
	answer_buf: [64]u8
	status_b, _, ok_b := wire_read_answer(&blocker, answer_buf[:])
	testing.expect(t, ok_b)
	testing.expect_value(t, status_b, 200)
	testing.expect(t, files_test_send_bytes(&first, body[len(body) - 8:]))
	status1, _, ok1 := wire_read_answer(&first, answer_buf[:])
	testing.expect(t, ok1)
	testing.expect_value(t, status1, 200)
	// The finished upload frees its slot, so the next one is accepted again.
	deadline := time.tick_now()
	accepted := false
	for time.tick_since(deadline) < 3 * time.Second {
		retry_status, _, retry_ok := files_test_send(rs.port, body, -1, answer_buf[:])
		if retry_ok && retry_status == 200 {
			accepted = true
			break
		}
		time.sleep(10 * time.Millisecond)
	}
	testing.expect(t, accepted, "the upload limit stayed taken after the first upload ended")
}

@(test)
test_post_files_chunked_body :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_chunked")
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
	parts := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "chunked-content"}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	head := "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Type: multipart/form-data; boundary=Ef5-test-boundary\r\nTransfer-Encoding: chunked\r\n\r\n"
	testing.expect(t, client_send_str(&client, head))
	half := len(body) / 2
	for segment in ([2][]u8{body[:half], body[half:]}) {
		size_line := fmt.aprintf("%x\r\n", len(segment), allocator = context.allocator)
		testing.expect(t, client_send_str(&client, size_line))
		delete(size_line, context.allocator)
		testing.expect(t, files_test_send_bytes(&client, segment))
		testing.expect(t, client_send_str(&client, "\r\n"))
	}
	testing.expect(t, client_send_str(&client, "0\r\n\r\n"))
	buf: [64]u8
	status, answer, read_ok := wire_read_answer(&client, buf[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
	testing.expect(t, files_test_wait_count(dir, 1, 3 * time.Second), "chunked file never appeared")
}

@(private = "file")
End_Pause_State :: struct {
	late:  Late(End_Pause_State),
	ready: sync.Sema,
	ok:    bool,
	ends:  int,
	cuts:  int,
}

// end_pause_end pauses on the first call and answers on the second.
@(private = "file")
end_pause_end :: proc(c: ^Ctx(End_Pause_State)) -> Res {
	if sync.atomic_add(&c.app.ends, 1) == 0 {
		c.app.late, c.app.ok = upload_pause(c)
		sync.sema_post(&c.app.ready)
		return later()
	}
	return text(200, "ok")
}

// end_pause_cut counts the cleanup calls of the end-pause tests.
@(private = "file")
end_pause_cut :: proc(c: ^Ctx(End_Pause_State)) {
	// Sequential consistency makes the cut visible to the test thread.
	sync.atomic_add(&c.app.cuts, 1)
}

@(test)
test_upload_end_pause_resume :: proc(t: ^testing.T) {
	app := app_init(End_Pause_State, End_Pause_State{})
	defer app_destroy(&app)
	callbacks := Upload(End_Pause_State){
		piece = proc(c: ^Ctx(End_Pause_State), data: []u8) -> Res {
			_ = c
			_ = data
			return nil
		},
		end = end_pause_end,
		cut = end_pause_cut,
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	defer client_close(&client)
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second), "end never paused") {
		return
	}
	testing.expect(t, app.state.ok)
	testing.expect_value(t, sync.atomic_load(&app.state.ends), 1)
	testing.expect(t, upload_resume(app.state.late))
	buf: [64]u8
	status, answer, read_ok := wire_read_answer(&client, buf[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, answer, "ok")
	testing.expect_value(t, sync.atomic_load(&app.state.ends), 2)
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 0)
}

@(test)
test_upload_end_pause_client_leaves :: proc(t: ^testing.T) {
	app := app_init(End_Pause_State, End_Pause_State{})
	defer app_destroy(&app)
	callbacks := Upload(End_Pause_State){
		end = end_pause_end,
		cut = end_pause_cut,
	}
	if !testing.expect(t, post_upload(&app, "/upload", callbacks)) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	testing.expect(t, client_send_str(&client, "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Length: 3\r\n\r\nabc"))
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.ready, 3 * time.Second), "end never paused") {
		return
	}
	client_close(&client)
	time.sleep(100 * time.Millisecond)
	testing.expect(t, upload_resume(app.state.late))
	started := time.tick_now()
	for sync.atomic_load(&app.state.cuts) == 0 && time.tick_since(started) < 3 * time.Second {
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.cuts), 1)
	testing.expect_value(t, sync.atomic_load(&app.state.ends), 1)
}
