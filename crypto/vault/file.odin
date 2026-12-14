#+build !freestanding
#+build !js
// File-based vault persistence. Excluded on js/wasm and freestanding targets,
// where core:os file I/O is unavailable.
package vault

import "core:crypto"
import "core:mem"
import "core:os"
import "core:strings"
import types "onaz:chain/evm/types"

// MAX_BLOB_FILE_BYTES caps load_file input. Vault blobs wrap key
// material (tens of bytes; header+tag add 74), so 1 MiB is orders of
// magnitude of headroom — the same cap keystore_parse puts on JSON
// input — while keeping a hostile multi-GB file from OOMing the
// loader before any header check can run.
MAX_BLOB_FILE_BYTES :: 1 << 20

// save_file writes a private temporary file beside path, syncs and renames it.
// On POSIX the containing directory is also synced after the rename.
@(require_results)
save_file :: proc(path: string, blob: []u8) -> Error {
	when !crypto.HAS_RAND_BYTES {
		return .Random_Failed
	}
	if len(path) == 0 {
		return .Io_Error
	}
	random: [16]u8
	crypto.rand_bytes(random[:])
	hexname: [32]u8
	_, hex_err := types.hex_encode_buf(random[:], hexname[:])
	if hex_err != .None {
		return .Invalid_Params
	}
	temp_path, alloc_err := strings.concatenate({path, ".tmp-", string(hexname[:])})
	if alloc_err != nil {
		return .Out_Of_Memory
	}
	defer delete(temp_path)
	f, err := os.open(temp_path, {.Write, .Create, .Excl}, {.Read_User, .Write_User})
	if err != nil {
		return .Io_Error
	}
	count, write_err := os.write(f, blob)
	flush_err := os.flush(f)
	sync_err := os.sync(f)
	close_err := os.close(f)
	if write_err != nil || count != len(blob) || flush_err != nil || sync_err != nil || close_err != nil {
		_ = os.remove(temp_path)
		return .Io_Error
	}
	if os.rename(temp_path, path) != nil {
		_ = os.remove(temp_path)
		return .Io_Error
	}
	when ODIN_OS == .Linux || ODIN_OS == .Darwin {
		dir := os.dir(path)
		if len(dir) == 0 {
			dir = "."
		}
		d, open_err := os.open(dir)
		if open_err != nil {
			return .Io_Error
		}
		dir_err := os.sync(d)
		dir_close_err := os.close(d)
		if dir_err != nil || dir_close_err != nil {
			return .Io_Error
		}
	}
	return .None
}

// load_file reads a complete blob of at most MAX_BLOB_FILE_BYTES.
// The caller owns the returned allocation.
@(require_results)
load_file :: proc(path: string, allocator := context.allocator) -> ([]u8, Error) {
	f, open_err := os.open(path)
	if open_err != nil {
		return nil, .Io_Error
	}
	size, size_err := os.file_size(f)
	close_err := os.close(f)
	if size_err != nil || close_err != nil {
		return nil, .Io_Error
	}
	if size < 0 || size > MAX_BLOB_FILE_BYTES {
		return nil, .Invalid_Params
	}
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		return nil, .Io_Error
	}
	if len(data) > MAX_BLOB_FILE_BYTES {
		// File grew between stat and read; refuse and wipe the copy.
		if len(data) > 0 {
			mem.zero_explicit(raw_data(data), len(data))
		}
		delete(data, allocator)
		return nil, .Invalid_Params
	}
	return data, .None
}
