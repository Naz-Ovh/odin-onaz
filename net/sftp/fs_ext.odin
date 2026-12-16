package sftp

import "core:os"

@(private)
fs_reply_statvfs :: proc(send_buf: []byte, request_id: u32) -> (int, Error) {
	payload: [88]byte
	put_u64_be(payload[:], 0, 4096)
	put_u64_be(payload[:], 8, 4096)
	put_u64_be(payload[:], 72, 255)
	return server_write_extended_reply(send_buf, request_id, payload[:])
}

@(private)
fs_handle_copy_data :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	read_slot, _, rok := fs_decode_handle(fs, req.handle)
	write_slot, _, wok := fs_decode_handle(fs, req.handle2)
	if !rok || !wok || read_slot.kind != .File || write_slot.kind != .File ||
		read_slot.file == nil || write_slot.file == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	remaining := req.length
	src_off := req.offset
	dst_off := req.offset2
	if src_off > u64(max(i64)) || dst_off > u64(max(i64)) {
		return fs_reply_status(send_buf, req, .Failure)
	}
	buf := fs.copy_buf[:]
	for remaining > 0 {
		chunk := u64(len(buf))
		if remaining < chunk {
			chunk = remaining
		}
		n, rerr := os.read_at(read_slot.file, buf[:int(chunk)], i64(src_off))
		if n <= 0 {
			if rerr == nil || fs_is_eof(rerr) {
				break
			}
			return fs_reply_error(send_buf, req, rerr)
		}
		wn, werr := os.write_at(write_slot.file, buf[:n], i64(dst_off))
		if werr != nil {
			return fs_reply_error(send_buf, req, werr)
		}
		if wn != n {
			return fs_reply_status(send_buf, req, .Failure)
		}
		src_off += u64(n)
		dst_off += u64(n)
		remaining -= u64(n)
		if rerr != nil {
			if fs_is_eof(rerr) {
				break
			}
			return fs_reply_error(send_buf, req, rerr)
		}
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_users_groups :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	r := reader_init(req.extension_data)
	uid_count, cok := reader_read_u32(&r)
	if !cok || u64(uid_count) > u64(reader_remaining(&r) / 4) {
		return fs_reply_status(send_buf, req, .Failure)
	}
	r.pos += int(uid_count) * 4
	gid_count, gcok := reader_read_u32(&r)
	if !gcok || u64(gid_count) > u64(reader_remaining(&r) / 4) {
		return fs_reply_status(send_buf, req, .Failure)
	}
	payload_len := 4 + int(uid_count) * 4 + 4 + int(gid_count) * 4
	payload := make([]byte, payload_len, fs.allocator)
	if payload == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	defer delete(payload, fs.allocator)
	w := writer_init(payload, MAX_PACKET_SIZE)
	writer_write_u32(&w, uid_count)
	for _ in 0 ..< uid_count {
		writer_write_u32(&w, 0)
	}
	writer_write_u32(&w, gid_count)
	for _ in 0 ..< gid_count {
		writer_write_u32(&w, 0)
	}
	return server_write_extended_reply(send_buf, req.request_id, payload[:w.pos])
}

@(private)
fs_handle_home_directory :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	if fs.root_active {
		return server_write_name_single(send_buf, req.request_id, "/", "/", Attrs{})
	}
	cwd, cerr := os.get_working_directory(fs.allocator)
	if cerr != nil {
		return fs_reply_error(send_buf, req, cerr)
	}
	defer delete(cwd, fs.allocator)
	return server_write_name_single(send_buf, req.request_id, cwd, cwd, Attrs{})
}

@(private)
fs_handle_hardlink :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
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
	if oerr := os.link(old_path, new_path); oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_fsync :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	slot, _, ok := fs_decode_handle(fs, req.handle)
	if !ok || slot.file == nil {
		return fs_reply_status(send_buf, req, .Failure)
	}
	if oerr := os.sync(slot.file); oerr != nil {
		return fs_reply_error(send_buf, req, oerr)
	}
	return fs_reply_status(send_buf, req, .OK)
}

@(private)
fs_handle_statvfs :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	path_buf: [4096]byte
	_, st := fs_resolve_path(fs, req.path, path_buf[:])
	if st != .OK {
		return fs_reply_status(send_buf, req, st)
	}
	return fs_reply_statvfs(send_buf, req.request_id)
}

@(private)
fs_handle_fstatvfs :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	_, _, ok := fs_decode_handle(fs, req.handle)
	if !ok {
		return fs_reply_status(send_buf, req, .Failure)
	}
	return fs_reply_statvfs(send_buf, req.request_id)
}

@(private)
fs_handle_extended :: proc(fs: ^FS_Server, req: Server_Request, send_buf: []byte) -> (int, Error) {
	ext, found := extension_from_name(req.extension_name)
	if !found {
		return fs_reply_status(send_buf, req, .Op_Unsupported)
	}
	switch ext {
	case .Posix_Rename:
		return fs_handle_rename(fs, req, send_buf)
	case .Hardlink:
		return fs_handle_hardlink(fs, req, send_buf)
	case .Fsync:
		return fs_handle_fsync(fs, req, send_buf)
	case .Lsetstat:
		return fs_handle_setstat(fs, req, send_buf)
	case .Limits:
		return server_write_limits(send_buf, req.request_id, fs.limits)
	case .Expand_Path:
		return fs_handle_realpath(fs, req, send_buf, false)
	case .Copy_Data:
		return fs_handle_copy_data(fs, req, send_buf)
	case .Home_Directory:
		return fs_handle_home_directory(fs, req, send_buf)
	case .Users_Groups_By_Id:
		return fs_handle_users_groups(fs, req, send_buf)
	case .Statvfs:
		return fs_handle_statvfs(fs, req, send_buf)
	case .Fstatvfs:
		return fs_handle_fstatvfs(fs, req, send_buf)
	}
	return fs_reply_status(send_buf, req, .Op_Unsupported)
}
