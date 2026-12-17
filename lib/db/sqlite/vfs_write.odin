// Writable VFS operations: memory growth, positional writes, truncate, sync
// and the sibling rollback journal file.
package sqlite

import "base:runtime"
import "core:os"
import "core:strings"

JOURNAL_MAGIC :: [8]u8{0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7}
JOURNAL_SECTOR_SIZE :: 512

// memory_vfs_init_rw prepares an empty writable memory-backed VFS.
@(require_results)
memory_vfs_init_rw :: proc(vfs: ^Memory_VFS, allocator := context.allocator) -> Error {
	if vfs == nil {
		return .Invalid_Argument
	}
	vfs^ = {}
	buf, aerr := make([dynamic]u8, 0, 4096, allocator)
	if aerr != nil {
		vfs^ = {}
		return .Out_Of_Memory
	}
	vfs.owned = buf
	vfs.writable = true
	vfs.allocator = allocator
	vfs.data = vfs.owned[:]
	return .None
}

// memory_vfs_init_rw_bytes prepares a writable memory VFS seeded with bytes.
@(require_results)
memory_vfs_init_rw_bytes :: proc(
	vfs: ^Memory_VFS,
	initial: []u8,
	allocator := context.allocator,
) -> Error {
	if vfs == nil {
		return .Invalid_Argument
	}
	vfs^ = {}
	buf, aerr := make([dynamic]u8, 0, len(initial) + 4096, allocator)
	if aerr != nil {
		vfs^ = {}
		return .Out_Of_Memory
	}
	if len(initial) > 0 {
		if _, e := append(&buf, ..initial); e != nil {
			delete(buf)
			vfs^ = {}
			return .Out_Of_Memory
		}
	}
	vfs.owned = buf
	vfs.writable = true
	vfs.allocator = allocator
	vfs.data = vfs.owned[:]
	return .None
}

// memory_vfs_destroy frees owned writable storage; read-only data is untouched.
memory_vfs_destroy :: proc(vfs: ^Memory_VFS) {
	if vfs == nil {
		return
	}
	if vfs.writable && vfs.allocator.procedure != nil {
		delete(vfs.owned)
	}
	vfs^ = {}
}

// file_vfs_open_rw opens or creates a read-write database file and rolls back
// any hot sibling journal left by an interrupted commit.
@(require_results)
file_vfs_open_rw :: proc(
	vfs: ^File_VFS,
	path: string,
	allocator := context.allocator,
) -> Error {
	if vfs == nil || len(path) == 0 {
		return .Invalid_Argument
	}
	vfs^ = {}
	cloned, cerr := strings.clone(path, allocator)
	if cerr != nil {
		return .Out_Of_Memory
	}
	f, oerr := os.open(path, {.Read, .Write, .Create}, os.Permissions_Default_File)
	if oerr != nil {
		delete(cloned, allocator)
		return .IO_Error
	}
	sz, serr := os.file_size(f)
	if serr != nil || sz < 0 {
		_ = os.close(f)
		delete(cloned, allocator)
		return .IO_Error
	}
	vfs.file = f
	vfs.size = sz
	vfs.path = cloned
	vfs.allocator = allocator
	vfs.writable = true
	if rerr := file_vfs_recover_journal(vfs); rerr != .None {
		_ = os.close(f)
		delete(cloned, allocator)
		vfs^ = {}
		return rerr
	}
	return .None
}

// file_write_exact_at writes all bytes at offset on a core:os handle.
@(private, require_results)
file_write_exact_at :: proc(f: ^os.File, data: []u8, offset: i64) -> Error {
	if offset < 0 {
		return .Invalid_Argument
	}
	total := 0
	for total < len(data) {
		n, werr := os.write_at(f, data[total:], offset + i64(total))
		if n > 0 {
			total += n
		}
		if total == len(data) {
			break
		}
		if werr != nil || n <= 0 {
			return .IO_Error
		}
	}
	return .None
}

@(private, require_results)
file_read_exact_at :: proc(f: ^os.File, dst: []u8, offset: i64) -> Error {
	if offset < 0 {
		return .Invalid_Argument
	}
	total := 0
	for total < len(dst) {
		n, rerr := os.read_at(f, dst[total:], offset + i64(total))
		if n > 0 {
			total += n
		}
		if total == len(dst) {
			break
		}
		if rerr != nil || n <= 0 {
			return .IO_Error
		}
	}
	return .None
}

// vfs_write_exact writes bytes at offset, growing a memory buffer or file.
@(require_results)
vfs_write_exact :: proc(vfs: VFS, offset: i64, src: []u8) -> Error {
	if offset < 0 {
		return .Invalid_Argument
	}
	end := offset + i64(len(src))
	if end < offset {
		return .Invalid_Argument
	}
	switch v in vfs {
	case nil:
		return .Invalid_Argument
	case ^Memory_VFS:
		if v == nil || !v.writable {
			return .Read_Only
		}
		if end > i64(max(int)) {
			return .Out_Of_Memory
		}
		old_len := len(v.owned)
		if int(end) > old_len {
			if rerr := resize(&v.owned, int(end)); rerr != nil {
				return .Out_Of_Memory
			}
			if int(end) > old_len {
				for i := old_len; i < int(end); i += 1 {
					v.owned[i] = 0
				}
			}
		}
		if len(src) > 0 {
			copy(v.owned[int(offset):int(end)], src)
		}
		v.data = v.owned[:]
		return .None
	case ^File_VFS:
		if v == nil || v.file == nil || !v.writable {
			return .Read_Only
		}
		if werr := file_write_exact_at(v.file, src, offset); werr != .None {
			return werr
		}
		if end > v.size {
			v.size = end
		}
		return .None
	}
	return .Invalid_Argument
}

// vfs_truncate sets the backing store length to size bytes.
@(require_results)
vfs_truncate :: proc(vfs: VFS, size: i64) -> Error {
	if size < 0 {
		return .Invalid_Argument
	}
	switch v in vfs {
	case nil:
		return .Invalid_Argument
	case ^Memory_VFS:
		if v == nil || !v.writable {
			return .Read_Only
		}
		if size > i64(max(int)) {
			return .Out_Of_Memory
		}
		old_len := len(v.owned)
		if rerr := resize(&v.owned, int(size)); rerr != nil {
			return .Out_Of_Memory
		}
		if int(size) > old_len {
			for i := old_len; i < int(size); i += 1 {
				v.owned[i] = 0
			}
		}
		v.data = v.owned[:]
		return .None
	case ^File_VFS:
		if v == nil || v.file == nil || !v.writable {
			return .Read_Only
		}
		if terr := os.truncate(v.file, size); terr != nil {
			return .IO_Error
		}
		v.size = size
		return .None
	}
	return .Invalid_Argument
}

// vfs_sync flushes the backing store to stable storage.
@(require_results)
vfs_sync :: proc(vfs: VFS) -> Error {
	switch v in vfs {
	case nil:
		return .Invalid_Argument
	case ^Memory_VFS:
		if v == nil {
			return .Invalid_Argument
		}
		return .None
	case ^File_VFS:
		if v == nil || v.file == nil {
			return .Invalid_Argument
		}
		if serr := os.sync(v.file); serr != nil {
			return .IO_Error
		}
		return .None
	}
	return .Invalid_Argument
}

// Journal_Handle owns an open sibling rollback journal file.
Journal_Handle :: struct {
	file:        ^os.File,
	path:        string,
	allocator:   runtime.Allocator,
	offset:      i64,
	page_size:   u32,
	is_file:     bool,
}

@(private, require_results)
journal_path_for :: proc(vfs: ^File_VFS, allocator: runtime.Allocator) -> (string, Error) {
	joined, cerr := strings.concatenate([]string{vfs.path, "-journal"}, allocator)
	if cerr != nil {
		return "", .Out_Of_Memory
	}
	return joined, .None
}

// vfs_journal_open creates the rollback journal header; memory VFS has no file.
@(require_results)
vfs_journal_open :: proc(
	vfs: VFS,
	page_size: u32,
	original_pages: u32,
	allocator := context.allocator,
) -> (jh: Journal_Handle, is_file: bool, err: Error) {
	switch v in vfs {
	case nil:
		return jh, false, .Invalid_Argument
	case ^Memory_VFS:
		if v == nil || !v.writable {
			return jh, false, .Read_Only
		}
		return jh, false, .None
	case ^File_VFS:
		if v == nil || v.file == nil || !v.writable {
			return jh, false, .Read_Only
		}
		jpath, perr := journal_path_for(v, allocator)
		if perr != .None {
			return jh, false, perr
		}
		f, oerr := os.open(jpath, {.Read, .Write, .Create, .Trunc}, os.Permissions_Default_File)
		if oerr != nil {
			delete(jpath, allocator)
			return jh, false, .IO_Error
		}
		hdr: [JOURNAL_SECTOR_SIZE]u8
		magic := JOURNAL_MAGIC
		copy(hdr[:8], magic[:])
		// nRec is patched by vfs_journal_finalize_header before syncing.
		store_be32(hdr[:], 8, 0)
		store_be32(hdr[:], 12, 0)
		store_be32(hdr[:], 16, original_pages)
		store_be32(hdr[:], 20, JOURNAL_SECTOR_SIZE)
		store_be32(hdr[:], 24, page_size)
		if werr := file_write_exact_at(f, hdr[:], 0); werr != .None {
			_ = os.close(f)
			_ = os.remove(jpath)
			delete(jpath, allocator)
			return jh, false, werr
		}
		jh.file = f
		jh.path = jpath
		jh.allocator = allocator
		jh.offset = JOURNAL_SECTOR_SIZE
		jh.page_size = page_size
		jh.is_file = true
		return jh, true, .None
	}
	return jh, false, .Invalid_Argument
}

// vfs_journal_set_count records the journal page count in the header.
@(require_results)
vfs_journal_set_count :: proc(jh: ^Journal_Handle, count: u32) -> Error {
	if jh == nil || !jh.is_file || jh.file == nil {
		return .None
	}
	buf: [4]u8
	store_be32(buf[:], 0, count)
	return file_write_exact_at(jh.file, buf[:], 8)
}

// vfs_journal_append writes one original page record to the journal.
@(require_results)
vfs_journal_append :: proc(jh: ^Journal_Handle, pgno: u32, original: []u8) -> Error {
	if jh == nil || !jh.is_file || jh.file == nil {
		return .None
	}
	if int(jh.page_size) != len(original) {
		return .Invalid_Argument
	}
	pgn: [4]u8
	store_be32(pgn[:], 0, pgno)
	if werr := file_write_exact_at(jh.file, pgn[:], jh.offset); werr != .None {
		return werr
	}
	if werr := file_write_exact_at(jh.file, original, jh.offset + 4); werr != .None {
		return werr
	}
	jh.offset += 4 + i64(len(original))
	return .None
}

// vfs_journal_sync flushes journal bytes to stable storage.
@(require_results)
vfs_journal_sync :: proc(jh: ^Journal_Handle) -> Error {
	if jh == nil || !jh.is_file || jh.file == nil {
		return .None
	}
	if serr := os.sync(jh.file); serr != nil {
		return .IO_Error
	}
	return .None
}

// vfs_journal_close closes and removes the journal file.
@(require_results)
vfs_journal_close :: proc(jh: ^Journal_Handle, remove_file := true) -> Error {
	if jh == nil {
		return .None
	}
	if jh.is_file {
		cerr := os.close(jh.file)
		path := jh.path
		allocator := jh.allocator
		jh.file = nil
		jh.path = ""
		jh.is_file = false
		_ = cerr
		if remove_file && len(path) > 0 {
			rerr := os.remove(path)
			if rerr != nil && os.exists(path) {
				delete(path, allocator)
				return .IO_Error
			}
		}
		if len(path) > 0 {
			delete(path, allocator)
		}
	}
	return .None
}

// file_vfs_recover_journal rolls back a hot sibling journal if one exists.
@(require_results)
file_vfs_recover_journal :: proc(vfs: ^File_VFS) -> Error {
	if vfs == nil || vfs.file == nil || !vfs.writable {
		return .Invalid_Argument
	}
	jpath, perr := journal_path_for(vfs, vfs.allocator)
	if perr != .None {
		return perr
	}
	defer delete(jpath, vfs.allocator)
	if !os.exists(jpath) {
		return .None
	}
	jf, oerr := os.open(jpath, {.Read, .Write})
	if oerr != nil {
		return .IO_Error
	}
	hdr: [28]u8
	if rerr := file_read_exact_at(jf, hdr[:], 0); rerr != .None {
		_ = os.close(jf)
		_ = os.remove(jpath)
		return .None
	}
	magic_ok := true
	magic := JOURNAL_MAGIC
	for i in 0 ..< 8 {
		if hdr[i] != magic[i] {
			magic_ok = false
			break
		}
	}
	if !magic_ok {
		_ = os.close(jf)
		_ = os.remove(jpath)
		return .None
	}
	nrec := be32(hdr[8:12])
	db_pages := be32(hdr[16:20])
	sector := be32(hdr[20:24])
	page_size := be32(hdr[24:28])
	if sector == 0 {
		sector = JOURNAL_SECTOR_SIZE
	}
	if page_size < MIN_PAGE_SIZE || page_size > MAX_PAGE_SIZE || nrec == 0 {
		_ = os.close(jf)
		_ = os.remove(jpath)
		return .None
	}
	offset := i64(sector)
	buf, berr := make([]u8, int(page_size), vfs.allocator)
	if berr != nil {
		_ = os.close(jf)
		return .Out_Of_Memory
	}
	defer delete(buf, vfs.allocator)
	for _ in 0 ..< int(nrec) {
		pgn: [4]u8
		if rerr := file_read_exact_at(jf, pgn[:], offset); rerr != .None {
			break
		}
		pgno := be32(pgn[:])
		if rerr := file_read_exact_at(jf, buf, offset + 4); rerr != .None {
			break
		}
		offset += 4 + i64(page_size)
		if pgno == 0 {
			continue
		}
		target := i64(pgno - 1) * i64(page_size)
		if werr := file_write_exact_at(vfs.file, buf, target); werr != .None {
			_ = os.close(jf)
			return werr
		}
	}
	if db_pages > 0 {
		_ = os.truncate(vfs.file, i64(db_pages) * i64(page_size))
	}
	sz, serr := os.file_size(vfs.file)
	if serr == nil && sz >= 0 {
		vfs.size = sz
	}
	_ = os.sync(vfs.file)
	_ = os.close(jf)
	_ = os.remove(jpath)
	return .None
}
