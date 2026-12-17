// Compression wrappers for onaz:pack. Deflate, zlib, and gzip come
// straight from Odin's core:compress/deflate; zstd shells out to the
// standard single-threaded `zstd` CLI (-19 -T1 for reproducibility).
package pack_core

import "core:compress/deflate"
import "core:fmt"
import "core:os"
import "core:strings"

// gzip_compress compresses data into a single-member gzip byte slice.
@(require_results)
gzip_compress :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	out: [dynamic]u8
	err := deflate.compress_gzip(&out, data, .Best, {}, allocator)
	if err != nil {
		delete(out)
		return nil, .Compress_Failed
	}
	return out[:], .None
}

// zlib_compress compresses data into a zlib stream byte slice.
@(require_results)
zlib_compress :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	out: [dynamic]u8
	err := deflate.compress_zlib(&out, data, .Best, {}, allocator)
	if err != nil {
		delete(out)
		return nil, .Compress_Failed
	}
	return out[:], .None
}

// raw_deflate_compress compresses data into a raw DEFLATE stream.
@(require_results)
raw_deflate_compress :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	out: [dynamic]u8
	err := deflate.compress_raw(&out, data, .Best, {}, allocator)
	if err != nil {
		delete(out)
		return nil, .Compress_Failed
	}
	return out[:], .None
}

// zstd_available reports whether the system `zstd` binary is runnable.
@(require_results)
zstd_available :: proc() -> bool {
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = []string{"zstd", "--version"}},
		context.temp_allocator,
	)
	delete(stdout, context.temp_allocator)
	delete(stderr, context.temp_allocator)
	return err == nil && state.exit_code == 0
}

// zstd_compress compresses data deterministically using `zstd -19 -q -T1`.
@(require_results)
zstd_compress :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	tmp_dir, derr := os.temp_directory(context.temp_allocator)
	if derr != nil || len(tmp_dir) == 0 {
		return nil, .Io_Failed
	}
	in_file, ierr := os.create_temp_file(tmp_dir, "onaz-zstd-in-*")
	if ierr != nil {
		return nil, .Io_Failed
	}
	in_path, cerr := strings.clone(os.name(in_file), context.temp_allocator)
	if cerr != nil {
		_ = os.close(in_file)
		_ = os.remove(os.name(in_file))
		return nil, .Alloc_Failed
	}
	defer {
		_ = os.remove(in_path)
	}
	sent := 0
	for sent < len(data) {
		n, werr := os.write(in_file, data[sent:])
		if werr != nil || n == 0 {
			_ = os.close(in_file)
			return nil, .Io_Failed
		}
		sent += n
	}
	if err := os.close(in_file); err != nil {
		return nil, .Io_Failed
	}

	out_path := fmt.tprintf("%s.zst", in_path)
	defer {
		_ = os.remove(out_path)
	}
	state, stdout, stderr, perr := os.process_exec(
		os.Process_Desc{command = []string{"zstd", "-19", "-q", "-T1", "-f", "-o", out_path, in_path}},
		context.temp_allocator,
	)
	delete(stdout, context.temp_allocator)
	delete(stderr, context.temp_allocator)
	if perr != nil {
		return nil, .Tool_Missing
	}
	if state.exit_code != 0 {
		return nil, .Compress_Failed
	}
	compressed, rerr := os.read_entire_file(out_path, allocator)
	if rerr != nil {
		return nil, .Io_Failed
	}
	return compressed, .None
}
