// High-tier pipelined SFTP transfer helpers built only on the public low tier:
// upload, download, resume, and recursive directory transfer.
package sftp

import "base:runtime"
import "core:os"

// Transfer_Options tunes block size, pipeline depth and resume behavior.
Transfer_Options :: struct {
	block_size:   int,
	max_in_flight: int,
	resume:       bool,
}

// Transfer_Stats reports bytes moved, completed files and resume offset.
Transfer_Stats :: struct {
	bytes_transferred: u64,
	files_transferred: int,
	resumed_offset:    u64,
}

@(private, require_results)
transfer_limits :: proc(
	s: ^SSH_Session,
	opts: Transfer_Options,
	for_write: bool,
) -> (block: int, max_flight: int, err: Error) {
	if s == nil || s.client.state != .Ready {
		return 0, 0, .Invalid_State
	}
	depth := s.client.config.pipeline_depth
	if depth <= 0 {
		depth = DEFAULT_PIPELINE_DEPTH
	}
	max_flight = opts.max_in_flight
	if max_flight <= 0 {
		max_flight = min(depth, DEFAULT_PIPELINE_DEPTH)
	}
	if max_flight < 1 {
		max_flight = 1
	}
	if max_flight > depth {
		max_flight = depth
	}
	block = opts.block_size
	if block <= 0 {
		block = s.client.config.block_size
	}
	if block <= 0 {
		block = DEFAULT_BLOCK_SIZE
	}
	cap := s.client.config.max_packet_size - 64
	if cap < 1 {
		return 0, 0, .Invalid_Argument
	}
	if block > cap {
		block = cap
	}
	lim := s.limits.max_write_len if for_write else s.limits.max_read_len
	if lim > 0 && u64(block) > lim {
		if lim > u64(max(int)) {
			return 0, 0, .Invalid_Argument
		}
		block = int(lim)
	}
	if block <= 0 {
		return 0, 0, .Invalid_Argument
	}
	return block, max_flight, .None
}

@(private, require_results)
join_remote_path :: proc(
	base, name: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	need_slash := len(base) > 0 && base[len(base) - 1] != '/'
	total := len(base) + len(name)
	if need_slash {
		total += 1
	}
	if total == 0 {
		return "", .None
	}
	buf := make([]byte, total, allocator)
	if buf == nil {
		return "", .Out_Of_Memory
	}
	pos := 0
	copy(buf[pos:], transmute([]byte)base)
	pos += len(base)
	if need_slash {
		buf[pos] = '/'
		pos += 1
	}
	copy(buf[pos:], transmute([]byte)name)
	return transmute(string)buf, .None
}

@(private, require_results)
join_local_path :: proc(
	base, name: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	joined, jerr := os.join_path({base, name}, allocator)
	if jerr != nil {
		return "", .Out_Of_Memory
	}
	return joined, .None
}

@(private, require_results)
clone_bytes :: proc(src: []byte, allocator: runtime.Allocator) -> ([]byte, Error) {
	if len(src) == 0 {
		return nil, .None
	}
	buf := make([]byte, len(src), allocator)
	if buf == nil {
		return nil, .Out_Of_Memory
	}
	copy(buf, src)
	return buf, .None
}

@(private, require_results)
local_read_exact_at :: proc(f: ^os.File, buf: []byte, offset: u64) -> bool {
	if offset > u64(max(i64)) {
		return false
	}
	total := 0
	for total < len(buf) {
		got, rerr := os.read_at(f, buf[total:], i64(offset) + i64(total))
		if got > 0 {
			total += got
		}
		if rerr != nil {
			return total == len(buf)
		}
		if got <= 0 {
			return false
		}
	}
	return true
}

@(private, require_results)
local_write_exact_at :: proc(f: ^os.File, data: []byte, offset: u64) -> bool {
	if offset > u64(max(i64)) {
		return false
	}
	total := 0
	for total < len(data) {
		n, werr := os.write_at(f, data[total:], i64(offset) + i64(total))
		if n > 0 {
			total += n
		}
		if werr != nil {
			return total == len(data)
		}
		if n <= 0 {
			return false
		}
	}
	return true
}

@(private, require_results)
remote_ensure_dir :: proc(s: ^SSH_Session, path: string) -> Error {
	status, merr := session_mkdir(s, path)
	if merr != .None {
		return merr
	}
	if status == .OK {
		return .None
	}
	attrs, lstatus, lerr := session_lstat(s, path)
	if lerr != .None {
		return lerr
	}
	if lstatus != .OK || !(.Permissions in attrs.flags) {
		return .Server_Status
	}
	if attrs.permissions & 0o170000 != 0o040000 {
		return .Server_Status
	}
	return .None
}

@(private, require_results)
open_remote_handle :: proc(
	s: ^SSH_Session,
	path: string,
	flags: Open_Flags,
	allocator: runtime.Allocator,
) -> ([]byte, Error) {
	h, status, oerr := session_open_file(s, path, flags, Attrs{})
	if oerr != .None {
		return nil, oerr
	}
	if status != .OK {
		return nil, .Server_Status
	}
	cloned, cerr := clone_bytes(h, allocator)
	if cerr != .None {
		return nil, cerr
	}
	if len(cloned) == 0 {
		return nil, .Protocol_Error
	}
	return cloned, .None
}

@(private, require_results)
open_remote_dir_handle :: proc(
	s: ^SSH_Session,
	path: string,
	allocator: runtime.Allocator,
) -> ([]byte, Error) {
	h, status, oerr := session_opendir(s, path)
	if oerr != .None {
		return nil, oerr
	}
	if status != .OK {
		return nil, .Server_Status
	}
	cloned, cerr := clone_bytes(h, allocator)
	if cerr != .None {
		return nil, cerr
	}
	if len(cloned) == 0 {
		return nil, .Protocol_Error
	}
	return cloned, .None
}

@(private, require_results)
remote_close_handle :: proc(s: ^SSH_Session, handle: []byte) -> Error {
	status, cerr := session_close_handle(s, handle)
	if cerr != .None {
		return cerr
	}
	if status != .OK {
		return .Server_Status
	}
	return .None
}

@(private, require_results)
transfer_upload_pipeline :: proc(
	s: ^SSH_Session,
	local: ^os.File,
	handle: []byte,
	size: u64,
	block, max_flight: int,
	allocator: runtime.Allocator,
) -> (transferred: u64, err: Error) {
	if size == 0 {
		return 0, .None
	}
	chunk_buf := make([]byte, block, allocator)
	if chunk_buf == nil {
		return 0, .Out_Of_Memory
	}
	defer delete(chunk_buf, allocator)
	sched: Transfer_Scheduler
	transfer_scheduler_init(&sched, max_flight)
	offset: u64 = 0
	for offset < size || sched.in_flight > 0 {
		for offset < size && transfer_scheduler_can_send(&sched) {
			chunk := u64(block)
			if size - offset < chunk {
				chunk = size - offset
			}
			if !local_read_exact_at(local, chunk_buf[:int(chunk)], offset) {
				return transferred, .IO_Error
			}
			written, _, werr := write_write(
				&s.client,
				s.send_buf,
				handle,
				offset,
				chunk_buf[:int(chunk)],
				user_tag = chunk,
			)
			if werr != .None {
				return transferred, werr
			}
			if serr := session_flush_send(s, written); serr != .None {
				return transferred, serr
			}
			offset += chunk
			transfer_scheduler_on_send(&sched)
		}
		if sched.in_flight > 0 {
			ev, perr := session_pump_once(s)
			if perr != .None {
				return transferred, perr
			}
			transfer_scheduler_on_reply(&sched)
			if ev.kind != .Status {
				return transferred, .Protocol_Error
			}
			if ev.status != .OK {
				return transferred, .Server_Status
			}
			transferred += ev.user_tag
		}
	}
	return transferred, .None
}

@(private, require_results)
transfer_download_pipeline :: proc(
	s: ^SSH_Session,
	local: ^os.File,
	handle: []byte,
	start, remote_size: u64,
	has_size: bool,
	block, max_flight: int,
) -> (transferred: u64, err: Error) {
	if has_size && start >= remote_size {
		return 0, .None
	}
	sched: Transfer_Scheduler
	transfer_scheduler_init(&sched, max_flight)
	offset := start
	eof := false
	for {
		for !eof && transfer_scheduler_can_send(&sched) && (!has_size || offset < remote_size) {
			req := u64(block)
			if has_size && remote_size - offset < req {
				req = remote_size - offset
			}
			if req <= 0 || req > u64(max(u32)) {
				break
			}
			written, _, werr := write_read(
				&s.client,
				s.send_buf,
				handle,
				offset,
				u32(req),
				user_tag = offset,
			)
			if werr != .None {
				return transferred, werr
			}
			if serr := session_flush_send(s, written); serr != .None {
				return transferred, serr
			}
			offset += req
			transfer_scheduler_on_send(&sched)
		}
		if sched.in_flight == 0 {
			break
		}
		ev, perr := session_pump_once(s)
		if perr != .None {
			return transferred, perr
		}
		transfer_scheduler_on_reply(&sched)
		#partial switch ev.kind {
		case .Data:
			data := ev.data
			if len(data) == 0 {
				eof = true
				continue
			}
			if ev.user_tag > u64(max(i64)) || u64(len(data)) > u64(max(i64)) - ev.user_tag {
				return transferred, .Protocol_Error
			}
			if has_size && ev.user_tag + u64(len(data)) > remote_size {
				return transferred, .Protocol_Error
			}
			if !local_write_exact_at(local, data, ev.user_tag) {
				return transferred, .IO_Error
			}
			transferred += u64(len(data))
			if !has_size && u64(len(data)) < u64(block) {
				eof = true
			}
		case .Status:
			if ev.status == .EOF {
				eof = true
				continue
			}
			return transferred, .Server_Status
		case:
			return transferred, .Protocol_Error
		}
	}
	if has_size && transferred != remote_size - start {
		return transferred, .IO_Error
	}
	return transferred, .None
}

// upload_file uploads local_path to remote_path with pipelined writes.
@(require_results)
upload_file :: proc(
	s: ^SSH_Session,
	local_path, remote_path: string,
	opts := Transfer_Options{},
	allocator := context.allocator,
) -> (stats: Transfer_Stats, err: Error) {
	if s == nil {
		return stats, .Invalid_Argument
	}
	block, max_flight, lerr := transfer_limits(s, opts, true)
	if lerr != .None {
		return stats, lerr
	}
	local, oerr := os.open(local_path, {.Read})
	if oerr != nil {
		return stats, .IO_Error
	}
	defer _ = os.close(local)
	fi, serr := os.fstat(local, allocator)
	if serr != nil {
		return stats, .IO_Error
	}
	size := u64(fi.size) if fi.size > 0 else 0
	is_regular := fi.type == .Regular
	os.file_info_delete(fi, allocator)
	if !is_regular {
		return stats, .Invalid_Argument
	}
	handle, herr := open_remote_handle(s, remote_path, {.Write, .Creat, .Trunc}, allocator)
	if herr != .None {
		return stats, herr
	}
	defer delete(handle, allocator)
	handle_open := true
	defer {
		if handle_open {
			_, _ = session_close_handle(s, handle)
		}
	}
	transferred, terr := transfer_upload_pipeline(
		s,
		local,
		handle,
		size,
		block,
		max_flight,
		allocator,
	)
	if terr != .None {
		return stats, terr
	}
	if cerr := remote_close_handle(s, handle); cerr != .None {
		return stats, cerr
	}
	handle_open = false
	stats.bytes_transferred = transferred
	stats.files_transferred = 1
	return stats, .None
}

// download_file downloads remote_path to local_path with pipelined reads.
// With opts.resume it appends from the existing local file length after
// verifying the remote size covers it.
@(require_results)
download_file :: proc(
	s: ^SSH_Session,
	remote_path, local_path: string,
	opts := Transfer_Options{},
	allocator := context.allocator,
) -> (stats: Transfer_Stats, err: Error) {
	if s == nil {
		return stats, .Invalid_Argument
	}
	block, max_flight, lerr := transfer_limits(s, opts, false)
	if lerr != .None {
		return stats, lerr
	}
	attrs, status, sterr := session_stat(s, remote_path)
	if sterr != .None {
		return stats, sterr
	}
	if status != .OK {
		return stats, .Server_Status
	}
	has_size := .Size in attrs.flags
	remote_size := attrs.size
	handle, herr := open_remote_handle(s, remote_path, {.Read}, allocator)
	if herr != .None {
		return stats, herr
	}
	defer delete(handle, allocator)
	handle_open := true
	defer {
		if handle_open {
			_, _ = session_close_handle(s, handle)
		}
	}
	start: u64 = 0
	if opts.resume {
		if !has_size {
			return stats, .Protocol_Error
		}
		if os.exists(local_path) {
			fi, ferr := os.stat(local_path, allocator)
			if ferr != nil {
				return stats, .IO_Error
			}
			is_dir := fi.type == .Directory
			local_size := u64(fi.size) if fi.size > 0 else 0
			os.file_info_delete(fi, allocator)
			if is_dir {
				return stats, .Invalid_Argument
			}
			start = local_size
		}
		if remote_size < start {
			return stats, .Invalid_State
		}
	}
	flags := os.File_Flags{.Read, .Write, .Create}
	if !opts.resume {
		flags += {.Trunc}
	}
	local, oerr := os.open(local_path, flags, os.Permissions_Default_File)
	if oerr != nil {
		return stats, .IO_Error
	}
	defer _ = os.close(local)
	transferred, terr := transfer_download_pipeline(
		s,
		local,
		handle,
		start,
		remote_size,
		has_size,
		block,
		max_flight,
	)
	if terr != .None {
		return stats, terr
	}
	if cerr := remote_close_handle(s, handle); cerr != .None {
		return stats, cerr
	}
	handle_open = false
	stats.resumed_offset = start
	stats.bytes_transferred = transferred
	stats.files_transferred = 1
	return stats, .None
}

@(private, require_results)
upload_dir_entry :: proc(
	s: ^SSH_Session,
	ftype: os.File_Type,
	local_path, remote_path: string,
	opts: Transfer_Options,
	allocator: runtime.Allocator,
) -> (Transfer_Stats, Error) {
	#partial switch ftype {
	case .Directory:
		if derr := remote_ensure_dir(s, remote_path); derr != .None {
			return {}, derr
		}
		return upload_dir_tree(s, local_path, remote_path, opts, allocator)
	case .Regular:
		return upload_file(s, local_path, remote_path, opts, allocator)
	}
	return {}, .None
}

@(private, require_results)
upload_dir_tree :: proc(
	s: ^SSH_Session,
	local_dir, remote_dir: string,
	opts: Transfer_Options,
	allocator: runtime.Allocator,
) -> (stats: Transfer_Stats, err: Error) {
	entries, derr := os.read_all_directory_by_path(local_dir, allocator)
	if derr != nil {
		return stats, .IO_Error
	}
	defer os.file_info_slice_delete(entries, allocator)
	for fi in entries {
		if fi.name == "." || fi.name == ".." {
			continue
		}
		local_child, ljerr := join_local_path(local_dir, fi.name, allocator)
		if ljerr != .None {
			return stats, ljerr
		}
		remote_child, rjerr := join_remote_path(remote_dir, fi.name, allocator)
		if rjerr != .None {
			delete(local_child, allocator)
			return stats, rjerr
		}
		estats, eerr := upload_dir_entry(s, fi.type, local_child, remote_child, opts, allocator)
		delete(local_child, allocator)
		delete(remote_child, allocator)
		if eerr != .None {
			return stats, eerr
		}
		stats.bytes_transferred += estats.bytes_transferred
		stats.files_transferred += estats.files_transferred
		stats.resumed_offset += estats.resumed_offset
	}
	return stats, .None
}

// upload_dir_recursive uploads every file under local_dir into remote_dir.
@(require_results)
upload_dir_recursive :: proc(
	s: ^SSH_Session,
	local_dir, remote_dir: string,
	opts := Transfer_Options{},
	allocator := context.allocator,
) -> (stats: Transfer_Stats, err: Error) {
	if s == nil {
		return stats, .Invalid_Argument
	}
	if derr := remote_ensure_dir(s, remote_dir); derr != .None {
		return stats, derr
	}
	return upload_dir_tree(s, local_dir, remote_dir, opts, allocator)
}

@(private, require_results)
download_dir_entry :: proc(
	s: ^SSH_Session,
	is_dir: bool,
	remote_path, local_path: string,
	opts: Transfer_Options,
	allocator: runtime.Allocator,
) -> (Transfer_Stats, Error) {
	if is_dir {
		if !os.is_directory(local_path) {
			if merr := os.make_directory_all(local_path); merr != nil {
				return {}, .IO_Error
			}
		}
		return download_dir_tree(s, remote_path, local_path, opts, allocator)
	}
	return download_file(s, remote_path, local_path, opts, allocator)
}

@(private, require_results)
download_name_batch :: proc(
	s: ^SSH_Session,
	remote_dir, local_dir: string,
	batch: []byte,
	opts: Transfer_Options,
	allocator: runtime.Allocator,
	stats: ^Transfer_Stats,
) -> Error {
	it := name_iter_init(batch)
	for {
		entry, ok := name_iter_next(&it)
		if !ok {
			return .None if it.ok else .Protocol_Error
		}
		if entry.filename == "." || entry.filename == ".." {
			continue
		}
		is_dir := false
		if .Permissions in entry.attrs.flags {
			is_dir = (entry.attrs.permissions & 0o170000) == 0o040000
		}
		local_child, ljerr := join_local_path(local_dir, entry.filename, allocator)
		if ljerr != .None {
			return ljerr
		}
		remote_child, rjerr := join_remote_path(remote_dir, entry.filename, allocator)
		if rjerr != .None {
			delete(local_child, allocator)
			return rjerr
		}
		estats, eerr := download_dir_entry(
			s,
			is_dir,
			remote_child,
			local_child,
			opts,
			allocator,
		)
		delete(local_child, allocator)
		delete(remote_child, allocator)
		if eerr != .None {
			return eerr
		}
		stats.bytes_transferred += estats.bytes_transferred
		stats.files_transferred += estats.files_transferred
		stats.resumed_offset += estats.resumed_offset
	}
}

@(private, require_results)
download_dir_tree :: proc(
	s: ^SSH_Session,
	remote_dir, local_dir: string,
	opts: Transfer_Options,
	allocator: runtime.Allocator,
) -> (stats: Transfer_Stats, err: Error) {
	dir_handle, dh_err := open_remote_dir_handle(s, remote_dir, allocator)
	if dh_err != .None {
		return stats, dh_err
	}
	defer delete(dir_handle, allocator)
	dir_open := true
	defer {
		if dir_open {
			_, _ = session_close_handle(s, dir_handle)
		}
	}
	for {
		written, request_id, werr := write_readdir(&s.client, s.send_buf, dir_handle)
		if werr != .None {
			return stats, werr
		}
		if serr := session_flush_send(s, written); serr != .None {
			return stats, serr
		}
		ev, perr := session_pump_once(s)
		if perr != .None {
			return stats, perr
		}
		if ev.request_id != request_id {
			return stats, .Protocol_Error
		}
		if ev.kind == .Status {
			if ev.status == .EOF {
				break
			}
			return stats, (ev.status == .OK ? .Protocol_Error : .Server_Status)
		}
		if ev.kind != .Name {
			return stats, .Protocol_Error
		}
		batch := make([]byte, len(ev.names_raw), allocator)
		if len(ev.names_raw) > 0 && batch == nil {
			return stats, .Out_Of_Memory
		}
		copy(batch, ev.names_raw)
		berr := download_name_batch(s, remote_dir, local_dir, batch, opts, allocator, &stats)
		delete(batch, allocator)
		if berr != .None {
			return stats, berr
		}
	}
	if cerr := remote_close_handle(s, dir_handle); cerr != .None {
		return stats, cerr
	}
	dir_open = false
	return stats, .None
}

// download_dir_recursive downloads every file under remote_dir into local_dir.
@(require_results)
download_dir_recursive :: proc(
	s: ^SSH_Session,
	remote_dir, local_dir: string,
	opts := Transfer_Options{},
	allocator := context.allocator,
) -> (stats: Transfer_Stats, err: Error) {
	if s == nil {
		return stats, .Invalid_Argument
	}
	if !os.is_directory(local_dir) {
		if merr := os.make_directory_all(local_dir); merr != nil {
			return stats, .IO_Error
		}
	}
	return download_dir_tree(s, remote_dir, local_dir, opts, allocator)
}
