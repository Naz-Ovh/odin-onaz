package ono

import "core:log"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import ono_upload "onaz:ono/upload"

@(private)
Files_Test_State :: struct {
	calls:            int,
	nfiles:           int,
	seen_bytes:       u64,
	title:            [64]u8,
	title_len:        int,
	given:            [128]u8,
	given_len:        int,
	second_given:     [128]u8,
	second_given_len: int,
	field:            [128]u8,
	field_len:        int,
	ctype:            [128]u8,
	ctype_len:        int,
}

@(private)
Files_Test_Part :: struct {
	field:    string,
	filename: string,
	ctype:    string,
	data:     string,
}

@(private)
files_test_copy :: proc(dst: []u8, s: string) -> int {
	n := min(len(dst), len(s))
	copy(dst[:n], transmute([]u8)s)
	return n
}

@(private)
files_test_record :: proc(c: ^Ctx(Files_Test_State), files: []Saved_File) {
	c.app.nfiles = len(files)
	total: u64 = 0
	for f in files {
		total += f.bytes
	}
	c.app.seen_bytes = total
	if len(files) > 0 {
		c.app.given_len = files_test_copy(c.app.given[:], files[0].given_name)
		c.app.field_len = files_test_copy(c.app.field[:], files[0].field)
		c.app.ctype_len = files_test_copy(c.app.ctype[:], files[0].content_type)
	}
	if len(files) > 1 {
		c.app.second_given_len = files_test_copy(c.app.second_given[:], files[1].given_name)
	}
	if title, found := form_value(c, "title"); found {
		c.app.title_len = files_test_copy(c.app.title[:], title)
	}
}

@(private)
files_test_ok :: proc(c: ^Ctx(Files_Test_State), files: []Saved_File) -> Res {
	_ = sync.atomic_add(&c.app.calls, 1)
	files_test_record(c, files)
	return text(200, "ok")
}

@(private)
files_test_err_handler :: proc(c: ^Ctx(Files_Test_State), files: []Saved_File) -> Res {
	files_test_record(c, files)
	return err(422, "handler refused")
}

@(private)
files_test_concurrent :: proc(c: ^Ctx(Files_Test_State), files: []Saved_File) -> Res {
	_ = files
	_ = sync.atomic_add(&c.app.calls, 1)
	return text(200, "ok")
}

@(private)
files_name_write :: proc(buf: []u8, s: string) -> string {
	n := copy(buf, transmute([]u8)s)
	return string(buf[:n])
}

@(private)
files_name_fixed :: proc(r: ^Request, given: string, buf: []u8) -> string {
	_ = r
	_ = given
	return files_name_write(buf, "fixed.txt")
}

@(private)
files_name_traversal :: proc(r: ^Request, given: string, buf: []u8) -> string {
	_ = r
	_ = given
	return files_name_write(buf, "../evil.txt")
}

@(private)
files_name_subdir :: proc(r: ^Request, given: string, buf: []u8) -> string {
	_ = r
	_ = given
	return files_name_write(buf, "sub/evil.txt")
}

@(private)
files_test_dir :: proc(t: ^testing.T, name: string) -> string {
	path := strings.concatenate({"build/.tmp/", name}, context.allocator)
	_ = os.remove_all(path)
	if !testing.expect(t, os.make_directory_all(path) == nil) {
		return path
	}
	return path
}

@(private)
files_test_subdir :: proc(t: ^testing.T, root, name: string) -> string {
	path := strings.concatenate({root, "/", name}, context.allocator)
	if !testing.expect(t, os.make_directory_all(path) == nil) {
		return path
	}
	return path
}

@(private)
files_test_clean :: proc(dir: string) {
	_ = os.remove_all(dir)
	delete(dir, context.allocator)
}

@(private)
files_test_infos :: proc(dir: string) -> ([]os.File_Info, bool) {
	infos, err := os.read_all_directory_by_path(dir, context.allocator)
	if err != nil {
		return nil, false
	}
	return infos, true
}

@(private)
files_test_infos_delete :: proc(infos: []os.File_Info) {
	for info in infos {
		os.file_info_delete(info, context.allocator)
	}
	delete(infos, context.allocator)
}

@(private)
files_test_count :: proc(dir: string) -> int {
	infos, ok := files_test_infos(dir)
	if !ok {
		return -1
	}
	defer files_test_infos_delete(infos)
	return len(infos)
}

@(private)
files_test_wait_count :: proc(dir: string, want: int, timeout: time.Duration) -> bool {
	deadline := time.tick_now()
	for files_test_count(dir) != want {
		if time.tick_since(deadline) > timeout {
			return false
		}
		time.sleep(5 * time.Millisecond)
	}
	return true
}

@(private)
files_test_wait_temp :: proc(dir: string, timeout: time.Duration) -> bool {
	deadline := time.tick_now()
	for {
		infos, ok := files_test_infos(dir)
		if ok {
			found := false
			for info in infos {
				if strings.has_prefix(info.name, ".ono-tmp-") {
					found = true
				}
			}
			files_test_infos_delete(infos)
			if found {
				return true
			}
		}
		if time.tick_since(deadline) > timeout {
			return false
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(private)
files_test_read :: proc(path: string) -> ([]u8, bool) {
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		return nil, false
	}
	return data, true
}

@(private)
files_test_join :: proc(dir, name: string) -> string {
	return strings.concatenate({dir, "/", name}, context.allocator)
}

@(private)
files_test_build :: proc(boundary: string, parts: []Files_Test_Part) -> []u8 {
	buf := make([dynamic]u8, 0, 1024, context.allocator)
	for part in parts {
		append(&buf, ..transmute([]u8)string("--"))
		append(&buf, ..transmute([]u8)boundary)
		append(&buf, ..transmute([]u8)string("\r\nContent-Disposition: form-data; name=\""))
		append(&buf, ..transmute([]u8)part.field)
		append(&buf, ..transmute([]u8)string("\""))
		if len(part.filename) > 0 {
			append(&buf, ..transmute([]u8)string("; filename=\""))
			append(&buf, ..transmute([]u8)part.filename)
			append(&buf, ..transmute([]u8)string("\""))
		}
		append(&buf, ..transmute([]u8)string("\r\n"))
		if len(part.ctype) > 0 {
			append(&buf, ..transmute([]u8)string("Content-Type: "))
			append(&buf, ..transmute([]u8)part.ctype)
			append(&buf, ..transmute([]u8)string("\r\n"))
		}
		append(&buf, ..transmute([]u8)string("\r\n"))
		append(&buf, ..transmute([]u8)part.data)
		append(&buf, ..transmute([]u8)string("\r\n"))
	}
	append(&buf, ..transmute([]u8)string("--"))
	append(&buf, ..transmute([]u8)boundary)
	append(&buf, ..transmute([]u8)string("--\r\n"))
	out := make([]u8, len(buf), context.allocator)
	copy(out, buf[:])
	delete(buf)
	return out
}

@(private)
files_test_boundary :: proc(body: []u8) -> string {
	return "multipart/form-data; boundary=Ef5-test-boundary"
}

@(private)
files_test_send_bytes :: proc(c: ^Socket_Client, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(c.sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

@(private)
files_test_head :: proc(path: string, body_len: int, boundary_line: string) -> string {
	builder := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&builder)
	strings.write_string(&builder, "POST ")
	strings.write_string(&builder, path)
	strings.write_string(&builder, " HTTP/1.1\r\nHost: x\r\nContent-Type: ")
	strings.write_string(&builder, boundary_line)
	strings.write_string(&builder, "\r\nContent-Length: ")
	digits: [20]u8
	strings.write_string(&builder, body_len_itoa(body_len, digits[:]))
	strings.write_string(&builder, "\r\n\r\n")
	return strings.clone(strings.to_string(builder), context.allocator)
}

@(private)
body_len_itoa :: proc(value: int, buf: []u8) -> string {
	if value == 0 {
		if len(buf) > 0 {
			buf[0] = '0'
			return string(buf[:1])
		}
		return ""
	}
	tmp: [20]u8
	pos := len(tmp)
	v := value
	for v > 0 {
		pos -= 1
		tmp[pos] = u8('0' + v % 10)
		v /= 10
	}
	n := copy(buf, tmp[pos:])
	return string(buf[:n])
}

@(private)
files_test_send_path :: proc(port: int, path: string, body: []u8, split: int, answer_buf: []u8) -> (status: int, answer_len: int, ok: bool) {
	client, connected := client_dial(port)
	if !connected {
		return 0, 0, false
	}
	defer client_close(&client)
	head := files_test_head(path, len(body), files_test_boundary(body))
	defer delete(head, context.allocator)
	if !client_send_str(&client, head) {
		return 0, 0, false
	}
	if split < 0 {
		if !files_test_send_bytes(&client, body) {
			return 0, 0, false
		}
	} else {
		if !files_test_send_bytes(&client, body[:split]) {
			return 0, 0, false
		}
		time.sleep(2 * time.Millisecond)
		if !files_test_send_bytes(&client, body[split:]) {
			return 0, 0, false
		}
	}
	tmp := make([]u8, 512, context.allocator)
	defer delete(tmp, context.allocator)
	st, ans, read_ok := wire_read_answer(&client, tmp)
	if !read_ok {
		return st, 0, false
	}
	answer_len = copy(answer_buf, transmute([]u8)ans)
	return st, answer_len, true
}

@(private)
files_test_send :: proc(port: int, body: []u8, split: int, answer_buf: []u8) -> (int, int, bool) {
	return files_test_send_path(port, "/upload", body, split, answer_buf)
}

@(private)
files_test_expect :: proc(t: ^testing.T, port: int, path: string, body: []u8, want_status: int, want_answer: string) {
	answer_buf: [512]u8
	status, answer_len, ok := files_test_send_path(port, path, body, -1, answer_buf[:])
	if !testing.expect(t, ok, "no answer") {
		return
	}
	testing.expect_value(t, status, want_status)
	testing.expect_value(t, string(answer_buf[:answer_len]), want_answer)
}

@(test)
test_post_files_two_files_and_fields :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_two")
	defer files_test_clean(dir)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/upload", files_test_ok, Save_Options{folder = dir})) {
		return
	}
	testing.expect_value(t, app_error(&app), "")
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	parts := []Files_Test_Part{
		{field = "title", data = "hello"},
		{field = "doc", filename = "a.txt", ctype = "text/plain", data = "alpha-content"},
		{field = "bin", filename = "b.bin", ctype = "application/octet-stream", data = "\x00\x01\x02Z"},
		{field = "empty", filename = "empty.txt", ctype = "text/plain", data = ""},
	}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	files_test_expect(t, rs.port, "/upload", body, 200, "ok")
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 1)
	testing.expect_value(t, app.state.nfiles, 3)
	testing.expect_value(t, string(app.state.title[:app.state.title_len]), "hello")
	testing.expect_value(t, string(app.state.given[:app.state.given_len]), "a.txt")
	testing.expect_value(t, string(app.state.second_given[:app.state.second_given_len]), "b.bin")
	testing.expect_value(t, string(app.state.field[:app.state.field_len]), "doc")
	testing.expect_value(t, string(app.state.ctype[:app.state.ctype_len]), "text/plain")
	testing.expect_value(t, app.state.seen_bytes, u64(len("alpha-content") + 4))
	infos, ok := files_test_infos(dir)
	if !testing.expect(t, ok) {
		return
	}
	defer files_test_infos_delete(infos)
	testing.expect_value(t, len(infos), 3)
	found_text := false
	found_bin := false
	found_empty := false
	for info in infos {
		testing.expect_value(t, len(info.name), 32)
		testing.expect(t, strings.index_byte(info.name, '.') < 0, "random name has a dot")
		path := files_test_join(dir, info.name)
		data, rok := files_test_read(path)
		delete(path, context.allocator)
		if !testing.expect(t, rok) {
			continue
		}
		if string(data) == "alpha-content" {
			found_text = true
		} else if len(data) == 4 && data[0] == 0 && data[3] == 'Z' {
			found_bin = true
		} else if len(data) == 0 {
			found_empty = true
		}
		delete(data, context.allocator)
	}
	testing.expect(t, found_text && found_bin && found_empty)
}

@(test)
test_post_files_one_byte_at_a_time :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_bytes")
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
	parts := []Files_Test_Part{
		{field = "title", data = "x"},
		{field = "f", filename = "f.txt", ctype = "text/plain", data = "byte-by-byte"},
	}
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
	for b in body {
		one := [1]u8{b}
		if !testing.expect(t, files_test_send_bytes(&client, one[:])) {
			return
		}
		time.sleep(time.Millisecond)
	}
	answer_buf: [64]u8
	status, ans, read_ok := wire_read_answer(&client, answer_buf[:])
	testing.expect(t, read_ok)
	testing.expect_value(t, status, 200)
	testing.expect_value(t, ans, "ok")
	testing.expect_value(t, app.state.nfiles, 1)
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
			testing.expect_value(t, string(data), "byte-by-byte")
			delete(data, context.allocator)
		}
	}
}

@(test)
test_post_files_boundary_splits :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_splits")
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
	parts := []Files_Test_Part{
		{field = "title", data = "split"},
		{field = "f", filename = "f.txt", ctype = "text/plain", data = "split-content-here"},
	}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	answer_buf: [64]u8
	for split in 0 ..< len(body) {
		status, _, ok := files_test_send(rs.port, body, split, answer_buf[:])
		if !testing.expectf(t, ok && status == 200, "split %d gave status %d", split, status) {
			return
		}
	}
	testing.expect_value(t, files_test_count(dir), len(body))
}

@(test)
test_post_files_limits :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_limits")
	defer files_test_clean(dir)
	file_dir := files_test_subdir(t, dir, "file")
	defer delete(file_dir, context.allocator)
	total_dir := files_test_subdir(t, dir, "total")
	defer delete(total_dir, context.allocator)
	count_dir := files_test_subdir(t, dir, "count")
	defer delete(count_dir, context.allocator)
	text_dir := files_test_subdir(t, dir, "text")
	defer delete(text_dir, context.allocator)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	one_file := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "12345"}}
	two_files := []Files_Test_Part{
		{field = "a", filename = "a.txt", ctype = "text/plain", data = "12345"},
		{field = "b", filename = "b.txt", ctype = "text/plain", data = "12345"},
	}
	if !testing.expect(t, post_files(&app, "/file", files_test_ok, Save_Options{folder = file_dir, max_file_bytes = 4})) {
		return
	}
	if !testing.expect(t, post_files(&app, "/total", files_test_ok, Save_Options{folder = total_dir, max_total_bytes = 8})) {
		return
	}
	if !testing.expect(t, post_files(&app, "/count", files_test_ok, Save_Options{folder = count_dir, max_files = 1})) {
		return
	}
	if !testing.expect(t, post_files(&app, "/text", files_test_ok, Save_Options{folder = text_dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	one := files_test_build("Ef5-test-boundary", one_file)
	defer delete(one, context.allocator)
	files_test_expect(t, rs.port, "/file", one, 413, "file too large")
	testing.expect(t, files_test_wait_count(file_dir, 0, 3 * time.Second), "file stayed after the file limit")
	two := files_test_build("Ef5-test-boundary", two_files)
	defer delete(two, context.allocator)
	files_test_expect(t, rs.port, "/total", two, 413, "upload too large")
	testing.expect(t, files_test_wait_count(total_dir, 0, 3 * time.Second), "file stayed after the total limit")
	files_test_expect(t, rs.port, "/count", two, 413, "too many files")
	testing.expect(t, files_test_wait_count(count_dir, 0, 3 * time.Second), "file stayed after the count limit")
	big_text := make([]u8, ono_upload.MAX_TEXT_BYTES + 1, context.allocator)
	for i in 0 ..< len(big_text) {
		big_text[i] = 'x'
	}
	defer delete(big_text, context.allocator)
	text_parts := []Files_Test_Part{{field = "title", data = string(big_text)}}
	text_body := files_test_build("Ef5-test-boundary", text_parts)
	defer delete(text_body, context.allocator)
	files_test_expect(t, rs.port, "/text", text_body, 413, "form fields too large")
	testing.expect(t, files_test_wait_count(text_dir, 0, 3 * time.Second), "file stayed after the text limit")
}

@(test)
test_post_files_wrong_type_and_broken :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_types")
	defer files_test_clean(dir)
	typed_dir := files_test_subdir(t, dir, "typed")
	defer delete(typed_dir, context.allocator)
	any_dir := files_test_subdir(t, dir, "any")
	defer delete(any_dir, context.allocator)
	app := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app)
	if !testing.expect(t, post_files(&app, "/typed", files_test_ok, Save_Options{folder = typed_dir, types = []string{"image/*"}})) {
		return
	}
	if !testing.expect(t, post_files(&app, "/any", files_test_ok, Save_Options{folder = any_dir})) {
		return
	}
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	defer stop(&rs)
	text_file := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "hello"}}
	body := files_test_build("Ef5-test-boundary", text_file)
	defer delete(body, context.allocator)
	files_test_expect(t, rs.port, "/typed", body, 415, "unsupported file type")
	testing.expect_value(t, files_test_count(typed_dir), 0)
	truncated := transmute([]u8)string("--Ef5-test-boundary\r\nContent-Disposition: form-data; name=\"f\"; filename=\"f.txt\"\r\nContent-Type: text/plain\r\n\r\nhello")
	answer_buf: [512]u8
	status, _, ok := files_test_send_path(rs.port, "/any", truncated, -1, answer_buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 400)
	testing.expect_value(t, files_test_count(any_dir), 0)
	garbage := transmute([]u8)string("not multipart at all")
	status, _, ok = files_test_send_path(rs.port, "/any", garbage, -1, answer_buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 400)
	testing.expect_value(t, files_test_count(any_dir), 0)
}

@(test)
test_post_files_client_leaves_no_file :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_leaves")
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
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		return
	}
	testing.expect(t, net_set_timeout(&client, 10 * time.Second))
	head := "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Type: multipart/form-data; boundary=Ef5-test-boundary\r\nContent-Length: 10000000\r\n\r\n"
	testing.expect(t, client_send_str(&client, head))
	part_head := "--Ef5-test-boundary\r\nContent-Disposition: form-data; name=\"f\"; filename=\"f.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n"
	testing.expect(t, client_send_str(&client, part_head))
	data := make([]u8, 100 * 1024, context.allocator)
	for i in 0 ..< len(data) {
		data[i] = 'x'
	}
	defer delete(data, context.allocator)
	testing.expect(t, files_test_send_bytes(&client, data))
	testing.expect(t, files_test_wait_temp(dir, 3 * time.Second), "temporary file never appeared")
	client_close(&client)
	testing.expect(t, files_test_wait_count(dir, 0, 3 * time.Second), "file stayed after the client left")
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 0)
}

@(test)
test_post_files_stop_during_upload :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_stop")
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
	client, connected := client_dial(rs.port)
	if !testing.expect(t, connected) {
		stop(&rs)
		return
	}
	defer client_close(&client)
	testing.expect(t, net_set_timeout(&client, 10 * time.Second))
	head := "POST /upload HTTP/1.1\r\nHost: x\r\nContent-Type: multipart/form-data; boundary=Ef5-test-boundary\r\nContent-Length: 10000000\r\n\r\n"
	testing.expect(t, client_send_str(&client, head))
	part_head := "--Ef5-test-boundary\r\nContent-Disposition: form-data; name=\"f\"; filename=\"f.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n"
	testing.expect(t, client_send_str(&client, part_head))
	data := make([]u8, 100 * 1024, context.allocator)
	for i in 0 ..< len(data) {
		data[i] = 'y'
	}
	defer delete(data, context.allocator)
	testing.expect(t, files_test_send_bytes(&client, data))
	testing.expect(t, files_test_wait_temp(dir, 3 * time.Second), "temporary file never appeared")
	stop(&rs)
	testing.expect_value(t, files_test_count(dir), 0)
	testing.expect_value(t, sync.atomic_load(&app.state.calls), 0)
}

@(test)
test_post_files_folder_checks :: proc(t: ^testing.T) {
	missing := "build/.tmp/upload_files_missing_dir_xyz"
	_ = os.remove_all(missing)
	app := app_init(Files_Test_State, Files_Test_State{})
	ok := post_files(&app, "/upload", files_test_ok, Save_Options{folder = missing})
	testing.expect(t, !ok)
	testing.expect(t, strings.contains(app_error(&app), "does not exist"), app_error(&app))
	app_destroy(&app)
	file_path := "build/.tmp/upload_files_afile"
	_ = os.remove(file_path)
	testing.expect(t, os.write_entire_file(file_path, transmute([]u8)string("x")) == nil)
	app2 := app_init(Files_Test_State, Files_Test_State{})
	ok2 := post_files(&app2, "/upload", files_test_ok, Save_Options{folder = file_path})
	testing.expect(t, !ok2)
	testing.expect(t, strings.contains(app_error(&app2), "not a directory"), app_error(&app2))
	app_destroy(&app2)
	_ = os.remove(file_path)
	dir := files_test_dir(t, "upload_files_folderok")
	defer files_test_clean(dir)
	app3 := app_init(Files_Test_State, Files_Test_State{})
	defer app_destroy(&app3)
	testing.expect(t, !post_files(&app3, "/neg", files_test_ok, Save_Options{folder = dir, max_files = -1}))
	testing.expect(t, len(app_error(&app3)) > 0)
}

@(test)
test_post_files_readonly_folder :: proc(t: ^testing.T) {
	dir := files_test_dir(t, "upload_files_readonly")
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
	readonly := os.Permissions{.Read_User, .Execute_User, .Read_Group, .Execute_Group, .Read_Other, .Execute_Other}
	testing.expect(t, os.change_mode(dir, readonly) == nil)
	probe := strings.concatenate({dir, "/probe"}, context.allocator)
	defer delete(probe, context.allocator)
	if os.write_entire_file(probe, "x") == nil {
		// An administrator writes into a read-only folder too, so there is no disk error to test.
		testing.expect(t, os.remove(probe) == nil)
		testing.expect(t, os.change_mode(dir, os.Permissions_Default_Directory) == nil)
		log.info("skipped: this user may write into a read-only folder")
		return
	}
	parts := []Files_Test_Part{{field = "f", filename = "f.txt", ctype = "text/plain", data = "hello"}}
	body := files_test_build("Ef5-test-boundary", parts)
	defer delete(body, context.allocator)
	answer_buf: [512]u8
	status, answer_len, ok := files_test_send(rs.port, body, -1, answer_buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, status, 500)
	answer := string(answer_buf[:answer_len])
	testing.expect(t, !strings.contains(answer, dir), "the answer names the folder")
	testing.expect(t, os.change_mode(dir, os.Permissions_Default_Directory) == nil)
	testing.expect_value(t, files_test_count(dir), 0)
}

