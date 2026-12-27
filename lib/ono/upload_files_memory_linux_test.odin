#+build linux
package ono

import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private = "file")
Mem_Job :: struct {
	port:   int,
	ready:  ^sync.Sema,
	go:     ^sync.Sema,
	ok:     bool,
	status: int,
}

// mem_job_run streams one 20 MiB file without holding it in memory.
@(private = "file")
mem_job_run :: proc(data: rawptr) {
	job := cast(^Mem_Job)data
	client, connected := client_dial(job.port)
	if !connected {
		sync.sema_post(job.ready)
		return
	}
	defer client_close(&client)
	sync.sema_post(job.ready)
	sync.sema_wait(job.go)
	part_head := "--Ef5-test-boundary\r\nContent-Disposition: form-data; name=\"f\"; filename=\"big.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n"
	trailer := "\r\n--Ef5-test-boundary--\r\n"
	size := 20 * 1024 * 1024
	total := len(part_head) + size + len(trailer)
	head := files_test_head("/upload", total, files_test_boundary(nil))
	defer delete(head, context.allocator)
	if !client_send_str(&client, head) {
		return
	}
	if !client_send_str(&client, part_head) {
		return
	}
	chunk: [64 * 1024]u8
	for i in 0 ..< len(chunk) {
		chunk[i] = 'm'
	}
	sent := 0
	for sent < size {
		if !files_test_send_bytes(&client, chunk[:]) {
			return
		}
		sent += len(chunk)
	}
	if !client_send_str(&client, trailer) {
		return
	}
	answer_buf: [512]u8
	status, _, read_ok := wire_read_answer(&client, answer_buf[:])
	job.status = status
	job.ok = read_ok && status == 200
}

// tracked_current returns the live tracked heap of an allocator, or -1 without tracking.
@(private = "file")
tracked_current :: proc(alloc: mem.Allocator) -> i64 {
	if alloc.procedure != mem.tracking_allocator_proc {
		return -1
	}
	tr := cast(^mem.Tracking_Allocator)alloc.data
	sync.mutex_lock(&tr.mutex)
	current := tr.current_memory_allocated
	sync.mutex_unlock(&tr.mutex)
	return current
}

@(test)
test_post_files_memory_bounded :: proc(t: ^testing.T) {
	sync.mutex_lock(&slow_test_mu)
	defer sync.mutex_unlock(&slow_test_mu)
	dir := files_test_dir(t, "upload_files_memory")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{}, App_Options{max_body_bytes = 64 * 1024 * 1024})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_concurrent, Save_Options{folder = dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	write_case := new(Slow_Case)
	defer free(write_case)
	write_case^ = Slow_Case{folder = dir, kind = .Write, delay_ms = 2}
	slow_case_arm(write_case)
	defer slow_case_disarm()
	before_kib := upload_load_memory_kib("VmRSS:")
	before_tracked := tracked_current(app.allocator)
	jobs: [10]Mem_Job
	threads: [10]^thread.Thread
	ready, go: sync.Sema
	for i in 0 ..< 10 {
		jobs[i] = Mem_Job{port = rs.port, ready = &ready, go = &go}
		threads[i] = thread.create_and_start_with_data(&jobs[i], mem_job_run)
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
	time.sleep(700 * time.Millisecond)
	during_kib := upload_load_memory_kib("VmRSS:")
	for i in 0 ..< 10 {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
		testing.expectf(t, jobs[i].ok, "memory upload %d failed with status %d", i, jobs[i].status)
	}
	// The tracked heap of this app measures the uploads alone; RSS of the whole
	// test process also counts the parallel tests. AddressSanitizer quarantines
	// freed blocks, so under it only the tracked heap is meaningful.
	during_tracked := tracked_current(app.allocator)
	if before_tracked >= 0 && during_tracked >= 0 {
		testing.expectf(t, during_tracked - before_tracked < 32 * 1024 * 1024, "tracked heap grew by %d bytes during ten 20 MiB uploads", during_tracked - before_tracked)
	} else if before_kib > 0 && during_kib > 0 {
		testing.expectf(t, during_kib - before_kib < 128 * 1024, "RSS grew by %d KiB during ten 20 MiB uploads", during_kib - before_kib)
	}
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 10)
	testing.expect_value(t, files_test_count(dir), 10)
}
