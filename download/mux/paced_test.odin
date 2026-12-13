package mux

import "core:os"
import "core:testing"

@(test)
test_paced_write_and_finish :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-paced-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "paced.bin")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	file, cerr := os.create(path)
	testing.expect(t, cerr == nil, "create failed")
	if cerr != nil {
		return
	}
	defer _ = os.close(file)
	writer: Paced_Writer
	testing.expect(t, paced_new(file, &writer, context.allocator) == nil, "paced_new failed")
	testing.expect(t, paced_write(&writer, []byte{'h','e','l','l','o',' '}) == nil, "paced write failed")
	// Force one queued sync well below the 64 MiB step.
	testing.expect(t, paced_sync_step(&writer) == nil, "sync step failed")
	testing.expect(t, paced_write(&writer, []byte{'w','o','r','l','d'}) == nil, "paced write 2 failed")
	testing.expect_value(t, writer.written, u64(11))
	testing.expect(t, paced_finish(&writer) == nil, "paced finish failed")
	// The file is still open for patching after finish.
	buf := [11]byte{}
	nread, rerr := os.read_at(file, buf[:], 0)
	testing.expect(t, rerr == nil && nread == 11, "read back failed")
	testing.expect_value(t, string(buf[:]), "hello world")
	size_value, size_err := os.file_size(file)
	testing.expect(t, size_err == nil && size_value == 11, "paced file size mismatch")
}

@(test)
test_paced_abort_stops_cleanly :: proc(t: ^testing.T) {
	dir, dir_ok := test_temp_dir(t, "fdm-mux-paced-abort-")
	if !dir_ok {
		return
	}
	defer delete(dir, context.allocator)
	defer _ = os.remove_all(dir)
	path := test_join_path(t, dir, "paced.bin")
	if len(path) == 0 {
		return
	}
	defer delete(path, context.allocator)
	file, cerr := os.create(path)
	testing.expect(t, cerr == nil, "create failed")
	if cerr != nil {
		return
	}
	defer _ = os.close(file)
	writer: Paced_Writer
	testing.expect(t, paced_new(file, &writer, context.allocator) == nil, "paced_new failed")
	testing.expect(t, paced_write(&writer, []byte{'q','u','e','u','e','d'}) == nil, "paced write failed")
	paced_abort(&writer)
	// Abort is idempotent, and writes afterwards are rejected.
	paced_abort(&writer)
	testing.expect(t, paced_write(&writer, []byte{'x'}) != nil, "write after abort accepted")
}