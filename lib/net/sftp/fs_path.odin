package sftp

import "base:runtime"
import "core:io"
import "core:os"
import "core:time"

@(private)
fs_status_from_os :: proc(err: os.Error) -> Status_Code {
	if err == nil {
		return .OK
	}
	switch e in err {
	case os.General_Error:
		switch e {
		case .None:
			return .OK
		case .Not_Exist:
			return .No_Such_File
		case .Exist:
			return .Failure
		case .Invalid_Path:
			return .No_Such_File
		case .No_HOME_Variable, .Env_Var_Not_Found:
			return .No_Such_File
		case .Timeout, .Broken_Pipe, .Invalid_File, .Invalid_Dir, .Is_Dir, .Invalid_Callback,
			.Invalid_Command, .Pattern_Has_Separator, .Pattern_Syntax_Error:
			return .Failure
		}
	case io.Error:
		switch e {
		case .None:
			return .OK
		case .EOF:
			return .EOF
		case .Permission_Denied:
			return .Permission_Denied
		case .Unsupported:
			return .Op_Unsupported
		case .Unexpected_EOF, .Short_Write, .Invalid_Write, .Short_Buffer, .No_Progress,
			.Invalid_Whence, .Invalid_Offset, .Invalid_Unread, .Negative_Read, .Negative_Write,
			.Negative_Count, .Buffer_Full, .Closed, .No_Size, .Unknown:
			return .Failure
		}
	case runtime.Allocator_Error:
		return .Failure
	case os.Platform_Error:
		return .Failure
	}
	return .Failure
}

@(private)
fs_is_eof :: proc(err: os.Error) -> bool {
	if err == nil {
		return false
	}
	switch e in err {
	case io.Error:
		return e == .EOF
	case os.General_Error, runtime.Allocator_Error, os.Platform_Error:
		return false
	}
	return false
}

@(private)
clamp_timestamp :: proc(ts: i64) -> u32 {
	if ts < 0 {
		return 0
	}
	if ts > i64(max(u32)) {
		return max(u32)
	}
	return u32(ts)
}

@(private)
attrs_from_file_info :: proc(fi: os.File_Info) -> Attrs {
	attrs := Attrs{
		flags = {.Size, .Uid_Gid, .Permissions, .Acmodtime},
		atime = clamp_timestamp(time.time_to_unix(fi.access_time)),
		mtime = clamp_timestamp(time.time_to_unix(fi.modification_time)),
	}
	if fi.size > 0 {
		attrs.size = u64(fi.size)
	}
	type_mode: u32 = 0
	switch fi.type {
	case .Regular:          type_mode = 0o100000
	case .Directory:        type_mode = 0o040000
	case .Symlink:          type_mode = 0o120000
	case .Named_Pipe:       type_mode = 0o010000
	case .Socket:           type_mode = 0o140000
	case .Block_Device:     type_mode = 0o060000
	case .Character_Device: type_mode = 0o020000
	case .Undetermined:     type_mode = 0
	}
	attrs.permissions = type_mode | (transmute(u32)fi.mode & 0o777)
	return attrs
}

@(private)
normalize_sandbox :: proc(raw: string, out: []byte) -> (string, Status_Code) {
	for i in 0 ..< len(raw) {
		if raw[i] == 0 {
			return "", .No_Such_File
		}
	}
	out_len := 0
	starts: [256]int
	depth := 0
	i := 0
	for i < len(raw) {
		for i < len(raw) && os.is_path_separator(raw[i]) {
			i += 1
		}
		if i >= len(raw) {
			break
		}
		start := i
		for i < len(raw) && !os.is_path_separator(raw[i]) {
			i += 1
		}
		comp := raw[start:i]
		if comp == "." {
			continue
		}
		if comp == ".." {
			if depth == 0 {
				return "", .Permission_Denied
			}
			depth -= 1
			out_len = starts[depth]
			continue
		}
		if depth >= len(starts) {
			return "", .Failure
		}
		starts[depth] = out_len
		if out_len > 0 {
			if out_len >= len(out) {
				return "", .Failure
			}
			out[out_len] = '/'
			out_len += 1
		}
		if len(comp) > len(out) - out_len {
			return "", .Failure
		}
		copy(out[out_len:], comp)
		out_len += len(comp)
		depth += 1
	}
	return transmute(string)out[:out_len], .OK
}

@(private)
normalize_host :: proc(raw: string, out: []byte) -> (string, Status_Code) {
	for i in 0 ..< len(raw) {
		if raw[i] == 0 {
			return "", .No_Such_File
		}
	}
	rooted := len(raw) > 0 && os.is_path_separator(raw[0])
	out_len := 0
	if rooted {
		if len(out) < 1 {
			return "", .Failure
		}
		out[0] = '/'
		out_len = 1
	}
	starts: [256]int
	depth := 0
	i := 0
	for i < len(raw) {
		for i < len(raw) && os.is_path_separator(raw[i]) {
			i += 1
		}
		if i >= len(raw) {
			break
		}
		start := i
		for i < len(raw) && !os.is_path_separator(raw[i]) {
			i += 1
		}
		comp := raw[start:i]
		if comp == "." {
			continue
		}
		if comp == ".." {
			if depth > 0 {
				depth -= 1
				out_len = starts[depth]
				continue
			}
			if rooted {
				continue
			}
		}
		if depth >= len(starts) {
			return "", .Failure
		}
		starts[depth] = out_len
		if out_len > 0 && !os.is_path_separator(out[out_len - 1]) {
			if out_len >= len(out) {
				return "", .Failure
			}
			out[out_len] = '/'
			out_len += 1
		}
		if len(comp) > len(out) - out_len {
			return "", .Failure
		}
		copy(out[out_len:], comp)
		out_len += len(comp)
		depth += 1
	}
	if out_len == 0 {
		if rooted {
			return "/", .OK
		}
		if len(out) < 1 {
			return "", .Failure
		}
		out[0] = '.'
		return ".", .OK
	}
	return transmute(string)out[:out_len], .OK
}

@(private)
fs_resolve_path :: proc(fs: ^FS_Server, raw: string, out: []byte) -> (string, Status_Code) {
	if !fs.root_active {
		return normalize_host(raw, out)
	}
	comps_buf: [4096]byte
	comps, st := normalize_sandbox(raw, comps_buf[:])
	if st != .OK {
		return "", st
	}
	if len(fs.root_dir) > len(out) {
		return "", .Failure
	}
	copy(out, fs.root_dir)
	out_len := len(fs.root_dir)
	if len(comps) == 0 {
		return transmute(string)out[:out_len], .OK
	}
	if out_len == 0 || !os.is_path_separator(out[out_len - 1]) {
		if out_len >= len(out) {
			return "", .Failure
		}
		out[out_len] = '/'
		out_len += 1
	}
	if len(comps) > len(out) - out_len {
		return "", .Failure
	}
	copy(out[out_len:], comps)
	out_len += len(comps)
	return transmute(string)out[:out_len], .OK
}

@(private)
fs_virtual_path :: proc(fs: ^FS_Server, raw: string, out: []byte) -> (string, Status_Code) {
	if !fs.root_active {
		return normalize_host(raw, out)
	}
	comps_buf: [4096]byte
	comps, st := normalize_sandbox(raw, comps_buf[:])
	if st != .OK {
		return "", st
	}
	if len(out) < 1 {
		return "", .Failure
	}
	out[0] = '/'
	out_len := 1
	if len(comps) > len(out) - out_len {
		return "", .Failure
	}
	copy(out[out_len:], comps)
	out_len += len(comps)
	return transmute(string)out[:out_len], .OK
}

@(private)
fs_encode_handle :: proc(idx: int, generation: u32, out: ^[8]byte) -> []byte {
	g := generation
	i := u32(idx)
	out[0] = u8(i >> 24)
	out[1] = u8(i >> 16)
	out[2] = u8(i >> 8)
	out[3] = u8(i)
	out[4] = u8(g >> 24)
	out[5] = u8(g >> 16)
	out[6] = u8(g >> 8)
	out[7] = u8(g)
	return out[:]
}

@(private)
fs_decode_handle :: proc(fs: ^FS_Server, raw: []byte) -> (slot: ^FS_Slot, idx: int, ok: bool) {
	if fs == nil || len(raw) != 8 {
		return nil, -1, false
	}
	idx_u32 := u32(raw[0]) << 24 | u32(raw[1]) << 16 | u32(raw[2]) << 8 | u32(raw[3])
	generation := u32(raw[4]) << 24 | u32(raw[5]) << 16 | u32(raw[6]) << 8 | u32(raw[7])
	if idx_u32 >= u32(len(fs.slots)) {
		return nil, -1, false
	}
	index := int(idx_u32)
	slot = &fs.slots[index]
	if !slot.used || slot.generation != generation {
		return nil, -1, false
	}
	return slot, index, true
}

@(private)
fs_alloc_slot :: proc(fs: ^FS_Server) -> (idx: int, generation: u32, ok: bool) {
	if fs.free_top <= 0 {
		return -1, 0, false
	}
	fs.free_top -= 1
	idx = fs.free_indices[fs.free_top]
	slot := &fs.slots[idx]
	slot.generation += 1
	if slot.generation == 0 {
		slot.generation = 1
	}
	slot.used = true
	slot.kind = .None
	slot.file = nil
	slot.path = ""
	slot.dir_done = false
	return idx, slot.generation, true
}

@(private)
fs_free_slot :: proc(fs: ^FS_Server, idx: int) {
	if idx < 0 || idx >= len(fs.slots) {
		return
	}
	slot := &fs.slots[idx]
	if !slot.used {
		return
	}
	slot.used = false
	slot.kind = .None
	fs.free_indices[fs.free_top] = idx
	fs.free_top += 1
}

@(private)
fs_reply_status :: proc(send_buf: []byte, req: Server_Request, status: Status_Code, msg := "") -> (int, Error) {
	return server_write_status(send_buf, req.request_id, status, msg)
}

@(private)
fs_reply_error :: proc(send_buf: []byte, req: Server_Request, err: os.Error) -> (int, Error) {
	return server_write_status(send_buf, req.request_id, fs_status_from_os(err))
}

@(private)
put_u32_be :: proc(buf: []byte, offset: int, v: u32) {
	buf[offset] = u8(v >> 24)
	buf[offset + 1] = u8(v >> 16)
	buf[offset + 2] = u8(v >> 8)
	buf[offset + 3] = u8(v)
}

@(private)
put_u64_be :: proc(buf: []byte, offset: int, v: u64) {
	buf[offset] = u8(v >> 56)
	buf[offset + 1] = u8(v >> 48)
	buf[offset + 2] = u8(v >> 40)
	buf[offset + 3] = u8(v >> 32)
	buf[offset + 4] = u8(v >> 24)
	buf[offset + 5] = u8(v >> 16)
	buf[offset + 6] = u8(v >> 8)
	buf[offset + 7] = u8(v)
}
