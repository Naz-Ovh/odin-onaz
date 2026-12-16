package sftp

import "base:runtime"
import "core:os"
import "core:strings"

FS_Server_Config :: struct {
	root_dir: string,
	max_open_handles: int,
	max_read_len: int,
	max_write_len: int,
}

FS_Handle_Kind :: enum u8 {
	None,
	File,
	Dir,
}

FS_Slot :: struct {
	used: bool,
	generation: u32,
	kind: FS_Handle_Kind,
	file: ^os.File,
	path: string,
	dir_done: bool,
}

FS_Server :: struct {
	config: FS_Server_Config,
	root_dir: string,
	root_active: bool,
	slots: [dynamic]FS_Slot,
	free_indices: []int,
	free_top: int,
	allocator: runtime.Allocator,
	limits: Limits,
	copy_buf: [32 * 1024]byte,
}

fs_server_init :: proc(fs: ^FS_Server, config := FS_Server_Config{}, allocator := context.allocator) -> Error {
	if fs == nil {
		return .Invalid_Argument
	}
	fs^ = FS_Server{}
	max_handles := config.max_open_handles
	if max_handles <= 0 {
		max_handles = 256
	}
	if max_handles > 65536 {
		return .Invalid_Argument
	}
	max_read := config.max_read_len
	if max_read <= 0 {
		max_read = 32 * 1024
	}
	if max_read > MAX_PACKET_SIZE - 64 {
		max_read = MAX_PACKET_SIZE - 64
	}
	max_write := config.max_write_len
	if max_write <= 0 {
		max_write = 32 * 1024
	}
	if max_write > MAX_PACKET_SIZE - 64 {
		max_write = MAX_PACKET_SIZE - 64
	}
	fs.config = config
	fs.config.max_open_handles = max_handles
	fs.config.max_read_len = max_read
	fs.config.max_write_len = max_write
	fs.allocator = allocator
	if config.root_dir != "" {
		abs, aerr := os.get_absolute_path(config.root_dir, allocator)
		if aerr != nil {
			fs^ = FS_Server{}
			return .IO_Error
		}
		cleaned, cerr := os.clean_path(abs, allocator)
		delete(abs, allocator)
		if cerr != nil {
			fs^ = FS_Server{}
			return .Out_Of_Memory
		}
		fi, serr := os.stat(cleaned, allocator)
		if serr != nil {
			delete(cleaned, allocator)
			fs^ = FS_Server{}
			return .IO_Error
		}
		is_dir := fi.type == .Directory
		os.file_info_delete(fi, allocator)
		if !is_dir {
			delete(cleaned, allocator)
			fs^ = FS_Server{}
			return .IO_Error
		}
		fs.root_dir = cleaned
		fs.root_active = true
	}
	fs.slots = make([dynamic]FS_Slot, max_handles, max_handles, allocator)
	fs.free_indices = make([]int, max_handles, allocator)
	if fs.slots == nil || fs.free_indices == nil {
		fs_server_destroy(fs)
		return .Out_Of_Memory
	}
	for i in 0 ..< max_handles {
		fs.free_indices[i] = i
	}
	fs.free_top = max_handles
	fs.limits = Limits{
		max_packet_len = u64(MAX_PACKET_SIZE),
		max_read_len = u64(max_read),
		max_write_len = u64(max_write),
		max_open_handles = u64(max_handles),
	}
	return .None
}

fs_server_destroy :: proc(fs: ^FS_Server) {
	if fs == nil {
		return
	}
	allocator := fs.allocator
	for i in 0 ..< len(fs.slots) {
		slot := &fs.slots[i]
		if slot.file != nil {
			_ = os.close(slot.file)
			slot.file = nil
		}
		if slot.path != "" {
			delete(slot.path, allocator)
			slot.path = ""
		}
	}
	delete(fs.slots)
	delete(fs.free_indices, allocator)
	if fs.root_dir != "" {
		delete(fs.root_dir, allocator)
	}
	fs^ = FS_Server{}
}

@(private)
fs_handle_open :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	fs_flags: os.File_Flags
	if .Read in req.flags || (!(.Write in req.flags) && !(.Append in req.flags)) {
		fs_flags += {.Read}
	}
	if .Write in req.flags || .Append in req.flags {
		fs_flags += {.Write}
	}
	if .Append in req.flags {
		fs_flags += {.Append}
	}
	if .Creat in req.flags {
		fs_flags += {.Create}
	}
	if .Trunc in req.flags {
		fs_flags += {.Trunc}
	}
	if .Excl in req.flags {
		fs_flags += {.Excl}
	}
	perm := os.Permissions_Default_File
	if .Permissions in req.attrs.flags {
		perm = os.perm_number(int(req.attrs.permissions & 0o777))
	}
	file, oerr := os.open(resolved, fs_flags, perm)
	if oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	cloned, cerr := strings.clone(resolved, fs.allocator)
	if cerr != nil {
		_ = os.close(file)
		return fs_reply_status(send_buf, req, .Failure)
	}
	idx, generation, ok := fs_alloc_slot(fs)
	if !ok {
		_ = os.close(file)
		delete(cloned, fs.allocator)
		return fs_reply_status(send_buf, req, .Failure)
	}
	slot := &fs.slots[idx]
	slot.kind = .File
	slot.file = file
	slot.path = cloned
	handle_buf: [8]byte
	return server_write_handle(send_buf, req.request_id, fs_encode_handle(idx, generation, &handle_buf))
}

@(private)
fs_handle_opendir :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	fi, serr := os.stat(resolved, fs.allocator)
	if serr != nil {
		return fs_reply_error(send_buf, req, serr)
	}
	is_dir := fi.type == .Directory
	os.file_info_delete(fi, fs.allocator)
	if !is_dir {
		return fs_reply_status(send_buf, req, .No_Such_File)
	}
	file, oerr := os.open(resolved, {.Read})
	if oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	cloned, cerr := strings.clone(resolved, fs.allocator)
	if cerr != nil {
		_ = os.close(file)
		return fs_reply_status(send_buf, req, .Failure)
	}
	idx, generation, ok := fs_alloc_slot(fs)
	if !ok {
		_ = os.close(file)
		delete(cloned, fs.allocator)
		return fs_reply_status(send_buf, req, .Failure)
	}
	slot := &fs.slots[idx]
	slot.kind = .Dir
	slot.file = file
	slot.path = cloned
	handle_buf: [8]byte
	return server_write_handle(send_buf, req.request_id, fs_encode_handle(idx, generation, &handle_buf))
}

@(private)
fs_handle_close :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	slot, idx, ok := fs_decode_handle(fs, req.handle)
	if !ok {
		return fs_reply_status(send_buf, req, .Failure)
	}
	close_err: os.Error = nil
	if slot.file != nil {
		close_err = os.close(slot.file)
		slot.file = nil
	}
	if slot.path != "" {
		delete(slot.path, fs.allocator)
		slot.path = ""
	}
	fs_free_slot(fs, idx)
	if close_err != nil {
		return fs_reply_error(send_buf, req, close_err)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_read :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	slot, _, ok := fs_decode_handle(fs, req.handle)
	if !ok || slot.kind != .File || slot.file == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	if req.offset > u64(max(i64)) {
		return fs_reply_status(send_buf, req, .Failure)
	}
	HEADER :: 13
	if len(send_buf) < HEADER {
		return 0, .Output_Too_Small
	}
	max_data := len(send_buf) - HEADER
	requested := req.length
	if requested > u64(max_data) {
		requested = u64(max_data)
	}
	if requested > fs.limits.max_read_len {
		requested = fs.limits.max_read_len
	}
	n := int(requested)
	if n > 0 {
		put_u32_be(send_buf, 0, u32(9 + n))
		send_buf[4] = u8(Packet_Type.Data)
		put_u32_be(send_buf, 5, req.request_id)
		put_u32_be(send_buf, 9, u32(n))
		nread, rerr := os.read_at(slot.file, send_buf[HEADER:HEADER + n], i64(req.offset))
		if nread > 0 {
			if rerr != nil && !fs_is_eof(rerr) {
				return fs_reply_error(send_buf, req, rerr)
			}
			put_u32_be(send_buf, 0, u32(9 + nread))
			put_u32_be(send_buf, 9, u32(nread))
			return HEADER + nread, .None
		}
		if rerr != nil {
			return fs_reply_error(send_buf, req, rerr)
		}
	}
	return server_write_data(send_buf, req.request_id, nil)
}

@(private)
fs_handle_write :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	slot, _, ok := fs_decode_handle(fs, req.handle)
	if !ok || slot.kind != .File || slot.file == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	if req.offset > u64(max(i64)) {
		return fs_reply_status(send_buf, req, .Failure)
	}
	n, werr := os.write_at(slot.file, req.data, i64(req.offset))
	if werr != nil {
		return fs_reply_error(send_buf, req, werr)
	}
	if n != len(req.data) {
		return fs_reply_status(send_buf, req, .Failure)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_stat :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	fi: os.File_Info
	serr: os.Error
	if req.type == .Lstat {
		fi, serr = os.stat_do_not_follow_links(resolved, fs.allocator)
	} else {
		fi, serr = os.stat(resolved, fs.allocator)
	}
	if serr != nil {
		return fs_reply_error(send_buf, req, serr)
	}
	attrs := attrs_from_file_info(fi)
	os.file_info_delete(fi, fs.allocator)
	return server_write_attrs(send_buf, req.request_id, attrs)
}

@(private)
fs_handle_fstat :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	slot, _, ok := fs_decode_handle(fs, req.handle)
	if !ok || slot.file == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	fi, serr := os.fstat(slot.file, fs.allocator)
	if serr != nil {
		return fs_reply_error(send_buf, req, serr)
	}
	attrs := attrs_from_file_info(fi)
	os.file_info_delete(fi, fs.allocator)
	return server_write_attrs(send_buf, req.request_id, attrs)
}

@(private)
fs_apply_attrs_to_path :: proc(fs: ^FS_Server, resolved: string, attrs: Attrs) -> Status_Code {
	if .Size in attrs.flags {
		if attrs.size > u64(max(i64)) {
			return .Failure
		}
		f, oerr := os.open(resolved, {.Write})
		if oerr != nil {
			return fs_status_from_os(oerr)
		}
		terr := os.truncate(f, i64(attrs.size))
		cerr := os.close(f)
		if terr != nil {
			return fs_status_from_os(terr)
		}
		if cerr != nil {
			return fs_status_from_os(cerr)
		}
	}
	if .Permissions in attrs.flags {
		if cerr := os.chmod(resolved, os.perm_number(int(attrs.permissions & 0o777))); cerr != nil {
			return fs_status_from_os(cerr)
		}
	}
	_ = fs
	return .OK
}

@(private)
fs_apply_attrs_to_file :: proc(file: ^os.File, attrs: Attrs) -> Status_Code {
	if .Size in attrs.flags {
		if attrs.size > u64(max(i64)) {
			return .Failure
		}
		if terr := os.truncate(file, i64(attrs.size)); terr != nil {
			return fs_status_from_os(terr)
		}
	}
	if .Permissions in attrs.flags {
		if cerr := os.fchmod(file, os.perm_number(int(attrs.permissions & 0o777))); cerr != nil {
			return fs_status_from_os(cerr)
		}
	}
	return .OK
}

@(private)
fs_handle_setstat :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	st = fs_apply_attrs_to_path(fs, resolved, req.attrs)
	return fs_reply_status(send_buf, req, st)
}

@(private)
fs_handle_fsetstat :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	slot, _, ok := fs_decode_handle(fs, req.handle)
	if !ok || slot.file == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	st := fs_apply_attrs_to_file(slot.file, req.attrs)
	return fs_reply_status(send_buf, req, st)
}

@(private)
fs_handle_readdir :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	slot, _, ok := fs_decode_handle(fs, req.handle)
	if !ok || slot.kind != .Dir || slot.file == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	if slot.dir_done {
		return fs_reply_status(send_buf, req, .EOF)
	}
	infos, derr := os.read_directory(slot.file, -1, fs.allocator)
	if derr != nil {
		return fs_reply_error(send_buf, req, derr)
	}
	defer os.file_info_slice_delete(infos, fs.allocator)
	slot.dir_done = true
	nw, berr := server_write_names_begin(send_buf, req.request_id)
	if berr != .None {
		return 0, berr
	}
	for fi in infos {
		name := fi.name
		attrs := attrs_from_file_info(fi)
		if !server_write_names_entry(&nw, name, name, attrs) {
			return 0, nw.writer.err
		}
	}
	return server_write_names_end(&nw)
}

@(private)
fs_handle_remove :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	if oerr := os.remove(resolved); oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_mkdir :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	perm := os.Permissions_Default_Directory
	if .Permissions in req.attrs.flags {
		perm = os.perm_number(int(req.attrs.permissions & 0o777))
	}
	if oerr := os.make_directory(resolved, perm); oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_rmdir :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	if oerr := os.remove(resolved); oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_rename :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	old_buf: [4096]byte
	new_buf: [4096]byte
	old_path, st := fs_resolve_path(fs, req.path, old_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	new_path, st2 := fs_resolve_path(fs, req.path2, new_buf[:])
	if st2 != .OK {
		return fs_reply_status(send_buf, req, st2)
	}
	if oerr := os.rename(old_path, new_path); oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_realpath :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte, check_exists: bool) -> (int, Error) {
	path_buf: [4096]byte
	resolved_buf: [4096]byte
	canonical, st := fs_virtual_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	if check_exists {
		resolved, rst := fs_resolve_path(fs, req.path, resolved_buf[:])
		if rst != .OK {
			return fs_reply_status(send_buf, req, rst)
		}
		fi, serr := os.stat(resolved, fs.allocator)
		if serr != nil {
			return fs_reply_error(send_buf, req, serr)
		}
		os.file_info_delete(fi, fs.allocator)
	}
	return server_write_name_single(send_buf, req.request_id, canonical, canonical, Attrs{})
}

@(private)
fs_handle_readlink :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	resolved, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	target, rerr := os.read_link(resolved, fs.allocator)
	if rerr != nil {
		return fs_reply_error(send_buf, req, rerr)
	}
	defer delete(target, fs.allocator)
	shown := target
	if fs.root_active && strings.has_prefix(target, fs.root_dir) {
		rest := target[len(fs.root_dir):]
		if rest == "" {
			shown = "/"
		} else {
			shown = rest
		}
	}
	return server_write_name_single(send_buf, req.request_id, shown, shown, Attrs{})
}

@(private)
fs_target_has_parent :: proc(target: string) -> bool {
	i := 0
	for i < len(target) {
		for i < len(target) && os.is_path_separator(target[i]) {
			i += 1
		}
		if i >= len(target) {
			break
		}
		start := i
		for i < len(target) && !os.is_path_separator(target[i]) {
			i += 1
		}
		if target[start:i] == ".." {
			return true
		}
	}
	return false
}

@(private)
fs_handle_symlink :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	link_buf: [4096]byte
	resolved_link, st := fs_resolve_path(fs, req.path2, link_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	target := req.path
	rewritten_buf: [4096]byte
	if fs.root_active {
		if len(target) > 0 && os.is_path_separator(target[0]) {
			resolved_target, tst := fs_resolve_path(fs, target, rewritten_buf[:])
			if tst != .OK {
				return fs_reply_status(send_buf, req, tst)
			}
			target = resolved_target
		} else if fs_target_has_parent(target) {
			return fs_reply_status(send_buf, req, .Permission_Denied)
		}
	}
	if oerr := os.symlink(target, resolved_link); oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	return fs_reply_status(send_buf, req, .OK)
}

fs_server_handle :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (written: int, err: Error) {
	if fs == nil {
		return 0, .Invalid_Argument
	}
	switch req.type {
	case .Open:
		return fs_handle_open(fs, req, send_buf)
	case .Close:
		return fs_handle_close(fs, req, send_buf)
	case .Read:
		return fs_handle_read(fs, req, send_buf)
	case .Write:
		return fs_handle_write(fs, req, send_buf)
	case .Lstat, .Stat:
		return fs_handle_stat(fs, req, send_buf)
	case .Fstat:
		return fs_handle_fstat(fs, req, send_buf)
	case .Setstat:
		return fs_handle_setstat(fs, req, send_buf)
	case .Fsetstat:
		return fs_handle_fsetstat(fs, req, send_buf)
	case .Opendir:
		return fs_handle_opendir(fs, req, send_buf)
	case .Readdir:
		return fs_handle_readdir(fs, req, send_buf)
	case .Remove:
		return fs_handle_remove(fs, req, send_buf)
	case .Mkdir:
		return fs_handle_mkdir(fs, req, send_buf)
	case .Rmdir:
		return fs_handle_rmdir(fs, req, send_buf)
	case .Realpath:
		return fs_handle_realpath(fs, req, send_buf, true)
	case .Rename:
		return fs_handle_rename(fs, req, send_buf)
	case .Readlink:
		return fs_handle_readlink(fs, req, send_buf)
	case .Symlink:
		return fs_handle_symlink(fs, req, send_buf)
	case .Extended:
		return fs_handle_extended(fs, req, send_buf)
	case .Init, .Version, .Status, .Handle, .Data, .Name, .Attrs, .Extended_Reply:
		return fs_reply_status(send_buf, req, .Op_Unsupported)
	}
	return fs_reply_status(send_buf, req, .Op_Unsupported)
}
