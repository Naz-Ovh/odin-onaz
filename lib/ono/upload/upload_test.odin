package upload

import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import work_pool "onaz:task/work_pool"

@(test)
test_upload_plain_names :: proc(t: ^testing.T) {
	for good in ([4]string{"report.txt", "a", "Photo 1.jpg", "CONSOLE"}) {
		testing.expectf(t, plain_name_ok(good), "%q must be accepted", good)
	}
	for bad in ([13]string{"", "../evil.txt", "sub/evil.txt", "sub\\evil.txt", "..", ".", "a:b", "name.", "name ", "CON", "con.txt", "COM1", "a..b"}) {
		testing.expectf(t, !plain_name_ok(bad), "%q must be refused", bad)
	}
}

@(test)
test_upload_type_rules :: proc(t: ^testing.T) {
	types, ok := prepare_types([]string{"Text/Plain", "image/*", "*"}, context.allocator)
	if !testing.expect(t, ok) {
		return
	}
	defer delete(types, context.allocator)
	testing.expect_value(t, types[0], "text/plain")
	testing.expect(t, type_allowed(types, "text/plain"))
	testing.expect(t, type_allowed(types, "TEXT/Plain"))
	testing.expect(t, type_allowed(types, "image/png"))
	for entry in types {
		delete(entry, context.allocator)
	}
	bad, bad_ok := prepare_types([]string{"no-slash"}, context.allocator)
	testing.expect(t, !bad_ok)
	if bad != nil {
		delete(bad, context.allocator)
	}
	only_images, img_ok := prepare_types([]string{"image/*"}, context.allocator)
	if !testing.expect(t, img_ok) {
		return
	}
	defer delete(only_images, context.allocator)
	testing.expect(t, !type_allowed(only_images, "text/plain"))
	for entry in only_images {
		delete(entry, context.allocator)
	}
	testing.expect_value(t, media_of("text/plain; charset=utf-8"), "text/plain")
	testing.expect_value(t, media_of("  text/html ; x"), "text/html")
}

@(test)
test_upload_stash_position :: proc(t: ^testing.T) {
	stash: Stash
	stash.buf.allocator = context.allocator
	testing.expect(t, stash_append(&stash, transmute([]u8)string("hello world")))
	testing.expect_value(t, string(stash_view(&stash)), "hello world")
	stash_advance(&stash, 6)
	testing.expect_value(t, string(stash_view(&stash)), "world")
	testing.expect(t, cap(stash.buf) > 0)
	stash_advance(&stash, 5)
	testing.expect(t, stash_empty(&stash))
	testing.expect_value(t, cap(stash.buf), 0)
	stash_release(&stash)
}

// tracker_waiter releases one tracker checkout after a short wait.
@(private = "file")
tracker_waiter :: proc(data: rawptr) {
	tr := cast(^Tracker)data
	time.sleep(50 * time.Millisecond)
	tracker_checkin(tr)
}

@(test)
test_upload_tracker_wait :: proc(t: ^testing.T) {
	tr: Tracker
	testing.expect(t, tracker_checkout(&tr))
	worker := thread.create_and_start_with_data(&tr, tracker_waiter)
	if !testing.expect(t, worker != nil) {
		tracker_checkin(&tr)
		return
	}
	defer thread.destroy(worker)
	started := time.tick_now()
	tracker_wait(&tr)
	testing.expect(t, time.tick_since(started) >= 40 * time.Millisecond)
	thread.join(worker)
}

@(private = "file")
upload_pkg_dir :: proc(t: ^testing.T, name: string) -> string {
	path := strings.concatenate({"build/.tmp/", name}, context.allocator)
	_ = os.remove_all(path)
	if !testing.expect(t, os.make_directory_all(path) == nil) {
		return path
	}
	return path
}

@(test)
test_upload_rename_no_replace :: proc(t: ^testing.T) {
	dir := upload_pkg_dir(t, "upload_pkg_publish")
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	temp_path := strings.concatenate({dir, "/temp.bin"}, context.allocator)
	defer delete(temp_path, context.allocator)
	final_path := strings.concatenate({dir, "/final.bin"}, context.allocator)
	defer delete(final_path, context.allocator)
	testing.expect(t, os.write_entire_file(temp_path, transmute([]u8)string("complete")) == nil)
	testing.expect_value(t, rename_no_replace(temp_path, final_path, context.allocator), .Done)
	data, rerr := os.read_entire_file_from_path(final_path, context.allocator)
	if testing.expect(t, rerr == nil) {
		testing.expect_value(t, string(data), "complete")
		delete(data, context.allocator)
	}
	testing.expect(t, os.write_entire_file(temp_path, transmute([]u8)string("other")) == nil)
	testing.expect_value(t, rename_no_replace(temp_path, final_path, context.allocator), .Exist)
	data2, rerr2 := os.read_entire_file_from_path(final_path, context.allocator)
	if testing.expect(t, rerr2 == nil) {
		testing.expect_value(t, string(data2), "complete")
		delete(data2, context.allocator)
	}
}

@(test)
test_upload_store_feed_and_finish :: proc(t: ^testing.T) {
	dir := upload_pkg_dir(t, "upload_pkg_store")
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	pool: work_pool.Pool
	if !testing.expect_value(t, work_pool.pool_init(&pool, work_pool.Options{max_threads = 2}), .None) {
		return
	}
	defer work_pool.pool_destroy(&pool)
	tracker: Tracker
	store, sok := new_store(
		Config{folder = dir, max_file = 1 << 20, max_total = 1 << 20, max_text = 1024, max_files = 4},
		context.allocator, &pool, &tracker, nil, nil, nil, nil,
	)
	if !testing.expect(t, sok) {
		return
	}
	if f := init_parser(store, "Bnd"); f.status != 0 {
		free_now(store)
		testing.expect(t, false, "parser init failed")
		return
	}
	if !testing.expect(t, start_store(store), "keeper was refused") {
		free_now(store)
		return
	}
	body := "--Bnd\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nhello\r\n--Bnd\r\nContent-Disposition: form-data; name=\"f\"; filename=\"given.txt\"\r\nContent-Type: text/plain\r\n\r\nfile-body\r\n--Bnd--\r\n"
	blocked, fail := feed(store, nil, transmute([]u8)body)
	testing.expect(t, !blocked)
	testing.expect_value(t, fail.status, u16(0))
	blocked, fail = finish_input(store, nil)
	testing.expect(t, !blocked)
	testing.expect_value(t, fail.status, u16(0))
	deadline := time.tick_now()
	for !ready_to_finish(store) && time.tick_since(deadline) < 3 * time.Second {
		time.sleep(5 * time.Millisecond)
	}
	if !testing.expect(t, ready_to_finish(store), "store never became ready") {
		handoff_cleanup(store)
		tracker_wait(&tracker)
		return
	}
	testing.expect_value(t, len(pairs_list(store)), 1)
	testing.expect_value(t, pairs_list(store)[0].value, "hello")
	files := files_list(store)
	testing.expect_value(t, len(files), 1)
	if len(files) == 1 {
		testing.expect_value(t, files[0].given, "given.txt")
		testing.expect_value(t, files[0].bytes, u64(9))
		data, rerr := os.read_entire_file_from_path(files[0].final_path, context.allocator)
		if testing.expect(t, rerr == nil) {
			testing.expect_value(t, string(data), "file-body")
			delete(data, context.allocator)
		}
	}
	handoff_free(store)
	tracker_wait(&tracker)
}

@(test)
test_upload_start_limit_refused :: proc(t: ^testing.T) {
	pool: work_pool.Pool
	if !testing.expect_value(t, work_pool.pool_init(&pool, work_pool.Options{max_threads = 1}), .None) {
		return
	}
	defer work_pool.pool_destroy(&pool)
	tracker: Tracker
	tracker.limit = 1
	first, fok := new_store(Config{folder = "build/.tmp", max_files = 1}, context.allocator, &pool, &tracker, nil, nil, nil, nil)
	if !testing.expect(t, fok) {
		return
	}
	second, sok := new_store(Config{folder = "build/.tmp", max_files = 1}, context.allocator, &pool, &tracker, nil, nil, nil, nil)
	if !testing.expect(t, sok) {
		free_now(first)
		return
	}
	testing.expect(t, start_store(first))
	testing.expect(t, !start_store(second), "a store over the upload limit was accepted")
	free_now(second)
	handoff_cleanup(first)
	tracker_wait(&tracker)
	third, tok := new_store(Config{folder = "build/.tmp", max_files = 1}, context.allocator, &pool, &tracker, nil, nil, nil, nil)
	if testing.expect(t, tok) {
		testing.expect(t, start_store(third), "the limit stayed taken after the first store was freed")
		handoff_cleanup(third)
		tracker_wait(&tracker)
	}
}
