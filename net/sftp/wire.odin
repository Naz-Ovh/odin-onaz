package sftp

PROTOCOL_VERSION :: u32(3)
DEFAULT_PIPELINE_DEPTH :: 64
DEFAULT_BLOCK_SIZE :: 32 * 1024
MAX_PACKET_SIZE :: 256 * 1024

Error :: enum {
	None,
	Need_More_Data,
	Output_Too_Small,
	Invalid_State,
	Protocol_Error,
	Packet_Too_Large,
	Unsupported_Version,
	Pipeline_Full,
	Unknown_Request_Id,
	Server_Status,
	Unsupported_Extension,
	IO_Error,
	Invalid_Argument,
	Out_Of_Memory,
}

Status_Code :: enum u32 {
	OK = 0,
	EOF = 1,
	No_Such_File = 2,
	Permission_Denied = 3,
	Failure = 4,
	Bad_Message = 5,
	No_Connection = 6,
	Connection_Lost = 7,
	Op_Unsupported = 8,
}

Packet_Type :: enum u8 {
	Init = 1,
	Version = 2,
	Open = 3,
	Close = 4,
	Read = 5,
	Write = 6,
	Lstat = 7,
	Fstat = 8,
	Setstat = 9,
	Fsetstat = 10,
	Opendir = 11,
	Readdir = 12,
	Remove = 13,
	Mkdir = 14,
	Rmdir = 15,
	Realpath = 16,
	Stat = 17,
	Rename = 18,
	Readlink = 19,
	Symlink = 20,
	Status = 101,
	Handle = 102,
	Data = 103,
	Name = 104,
	Attrs = 105,
	Extended = 200,
	Extended_Reply = 201,
}

Attr_Flag :: enum u32 {
	Size = 0,
	Uid_Gid = 1,
	Permissions = 2,
	Acmodtime = 3,
	Extended = 31,
}

Attr_Flags :: bit_set[Attr_Flag; u32]

// Attrs mirrors SSH_FILEXFER_ATTRS from SFTP v3.
Attrs :: struct {
	flags: Attr_Flags,
	size: u64,
	uid: u32,
	gid: u32,
	permissions: u32,
	atime: u32,
	mtime: u32,
}

Open_Flag :: enum u32 {
	Read = 0,
	Write = 1,
	Append = 2,
	Creat = 3,
	Trunc = 4,
	Excl = 5,
}

Open_Flags :: bit_set[Open_Flag; u32]

// Limits is the payload of the limits@openssh.com extension reply.
Limits :: struct {
	max_packet_len: u64,
	max_read_len: u64,
	max_write_len: u64,
	max_open_handles: u64,
}

Extension :: enum u16 {
	Posix_Rename = 0,
	Statvfs = 1,
	Fstatvfs = 2,
	Hardlink = 3,
	Fsync = 4,
	Lsetstat = 5,
	Limits = 6,
	Expand_Path = 7,
	Copy_Data = 8,
	Home_Directory = 9,
	Users_Groups_By_Id = 10,
}

Extensions :: bit_set[Extension; u16]

EXTENSION_COUNT :: 11

extension_name :: proc(e: Extension) -> string {
	switch e {
	case .Posix_Rename:         return "posix-rename@openssh.com"
	case .Statvfs:              return "statvfs@openssh.com"
	case .Fstatvfs:             return "fstatvfs@openssh.com"
	case .Hardlink:             return "hardlink@openssh.com"
	case .Fsync:                return "fsync@openssh.com"
	case .Lsetstat:             return "lsetstat@openssh.com"
	case .Limits:               return "limits@openssh.com"
	case .Expand_Path:          return "expand-path@openssh.com"
	case .Copy_Data:            return "copy-data"
	case .Home_Directory:       return "home-directory"
	case .Users_Groups_By_Id:   return "users-groups-by-id@openssh.com"
	}
	return ""
}

extension_version :: proc(e: Extension) -> string {
	switch e {
	case .Statvfs, .Fstatvfs: return "2"
	case .Posix_Rename, .Hardlink, .Fsync, .Lsetstat, .Limits, .Expand_Path, .Copy_Data, .Home_Directory, .Users_Groups_By_Id: return "1"
	}
	return "1"
}

extension_from_name :: proc(name: string) -> (ext: Extension, ok: bool) {
	switch name {
	case "posix-rename@openssh.com":     return .Posix_Rename, true
	case "statvfs@openssh.com":          return .Statvfs, true
	case "fstatvfs@openssh.com":         return .Fstatvfs, true
	case "hardlink@openssh.com":         return .Hardlink, true
	case "fsync@openssh.com":            return .Fsync, true
	case "lsetstat@openssh.com":         return .Lsetstat, true
	case "limits@openssh.com":           return .Limits, true
	case "expand-path@openssh.com":      return .Expand_Path, true
	case "copy-data":                    return .Copy_Data, true
	case "home-directory":               return .Home_Directory, true
	case "users-groups-by-id@openssh.com": return .Users_Groups_By_Id, true
	}
	return .Posix_Rename, false
}

all_extensions :: proc() -> Extensions {
	result: Extensions
	for r in Extension {
		result |= {r}
	}
	return result
}

// Wire_Reader is a strict, zero-allocation big-endian SFTP payload reader.
Wire_Reader :: struct {
	data: []byte,
	pos: int,
}

reader_init :: proc(data: []byte) -> Wire_Reader {
	return Wire_Reader{data = data, pos = 0}
}

reader_remaining :: proc(r: ^Wire_Reader) -> int {
	if r.pos < 0 || r.pos > len(r.data) {
		return 0
	}
	return len(r.data) - r.pos
}

reader_read_u8 :: proc(r: ^Wire_Reader) -> (v: u8, ok: bool) {
	if reader_remaining(r) < 1 {
		return 0, false
	}
	v = r.data[r.pos]
	r.pos += 1
	return v, true
}

reader_read_u32 :: proc(r: ^Wire_Reader) -> (v: u32, ok: bool) {
	if reader_remaining(r) < 4 {
		return 0, false
	}
	b := r.data[r.pos:r.pos + 4]
	v = u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
	r.pos += 4
	return v, true
}

reader_read_u64 :: proc(r: ^Wire_Reader) -> (v: u64, ok: bool) {
	if reader_remaining(r) < 8 {
		return 0, false
	}
	b := r.data[r.pos:r.pos + 8]
	v = u64(b[0]) << 56 | u64(b[1]) << 48 | u64(b[2]) << 40 | u64(b[3]) << 32 |
		u64(b[4]) << 24 | u64(b[5]) << 16 | u64(b[6]) << 8 | u64(b[7])
	r.pos += 8
	return v, true
}

reader_read_bytes :: proc(r: ^Wire_Reader) -> (v: []byte, ok: bool) {
	n, nok := reader_read_u32(r)
	if !nok {
		return nil, false
	}
	remaining := reader_remaining(r)
	if u64(n) > u64(remaining) {
		return nil, false
	}
	end := r.pos + int(n)
	v = r.data[r.pos:end]
	r.pos = end
	return v, true
}

reader_read_string :: proc(r: ^Wire_Reader) -> (v: string, ok: bool) {
	b, bok := reader_read_bytes(r)
	if !bok {
		return "", false
	}
	return transmute(string)b, true
}

reader_read_attrs :: proc(r: ^Wire_Reader) -> (attrs: Attrs, ok: bool) {
	raw_flags, fok := reader_read_u32(r)
	if !fok {
		return {}, false
	}
	ALLOWED :: u32(0x8000000F)
	if raw_flags & ~ALLOWED != 0 {
		return {}, false
	}
	attrs.flags = transmute(Attr_Flags)raw_flags
	if .Size in attrs.flags {
		attrs.size, ok = reader_read_u64(r)
		if !ok {
			return {}, false
		}
	}
	if .Uid_Gid in attrs.flags {
		attrs.uid, ok = reader_read_u32(r)
		if !ok {
			return {}, false
		}
		attrs.gid, ok = reader_read_u32(r)
		if !ok {
			return {}, false
		}
	}
	if .Permissions in attrs.flags {
		attrs.permissions, ok = reader_read_u32(r)
		if !ok {
			return {}, false
		}
	}
	if .Acmodtime in attrs.flags {
		attrs.atime, ok = reader_read_u32(r)
		if !ok {
			return {}, false
		}
		attrs.mtime, ok = reader_read_u32(r)
		if !ok {
			return {}, false
		}
	}
	if .Extended in attrs.flags {
		count, cok := reader_read_u32(r)
		if !cok {
			return {}, false
		}
		if u64(count) > u64(reader_remaining(r) / 8) {
			return {}, false
		}
		i: u32 = 0
		for i < count {
			_, tok := reader_read_string(r)
			if !tok {
				return {}, false
			}
			_, vok := reader_read_string(r)
			if !vok {
				return {}, false
			}
			i += 1
		}
	}
	return attrs, true
}

// Wire_Writer writes big-endian packets directly into a caller-owned buffer.
Wire_Writer :: struct {
	buf: []byte,
	pos: int,
	frame_start: int,
	max_packet_size: int,
	in_frame: bool,
	err: Error,
}

writer_init :: proc(buf: []byte, max_packet_size := MAX_PACKET_SIZE) -> Wire_Writer {
	return Wire_Writer{
		buf = buf,
		max_packet_size = max_packet_size,
	}
}

@(private)
writer_ensure :: proc(w: ^Wire_Writer, n: int) -> bool {
	if w.err != .None {
		return false
	}
	if n < 0 || w.pos < 0 || w.pos > len(w.buf) || n > len(w.buf) - w.pos {
		w.err = .Output_Too_Small
		return false
	}
	if w.in_frame {
		limit := 4 + w.max_packet_size
		used := w.pos - w.frame_start
		if used < 0 || used > limit || n > limit - used {
			w.err = .Packet_Too_Large
			return false
		}
	}
	return true
}

writer_write_u8 :: proc(w: ^Wire_Writer, v: u8) -> bool {
	if !writer_ensure(w, 1) {
		return false
	}
	w.buf[w.pos] = v
	w.pos += 1
	return true
}

writer_write_u32 :: proc(w: ^Wire_Writer, v: u32) -> bool {
	if !writer_ensure(w, 4) {
		return false
	}
	b := w.buf[w.pos:w.pos + 4]
	b[0] = u8(v >> 24)
	b[1] = u8(v >> 16)
	b[2] = u8(v >> 8)
	b[3] = u8(v)
	w.pos += 4
	return true
}

writer_write_u64 :: proc(w: ^Wire_Writer, v: u64) -> bool {
	if !writer_ensure(w, 8) {
		return false
	}
	b := w.buf[w.pos:w.pos + 8]
	b[0] = u8(v >> 56)
	b[1] = u8(v >> 48)
	b[2] = u8(v >> 40)
	b[3] = u8(v >> 32)
	b[4] = u8(v >> 24)
	b[5] = u8(v >> 16)
	b[6] = u8(v >> 8)
	b[7] = u8(v)
	w.pos += 8
	return true
}

writer_write_bytes :: proc(w: ^Wire_Writer, data: []byte) -> bool {
	if u64(len(data)) > u64(max(u32)) {
		w.err = .Packet_Too_Large
		return false
	}
	if !writer_write_u32(w, u32(len(data))) {
		return false
	}
	if !writer_ensure(w, len(data)) {
		return false
	}
	if len(data) > 0 {
		copy(w.buf[w.pos:], data)
		w.pos += len(data)
	}
	return true
}

writer_write_raw :: proc(w: ^Wire_Writer, data: []byte) -> bool {
	if !writer_ensure(w, len(data)) {
		return false
	}
	if len(data) > 0 {
		copy(w.buf[w.pos:], data)
		w.pos += len(data)
	}
	return true
}

writer_write_string :: proc(w: ^Wire_Writer, s: string) -> bool {
	return writer_write_bytes(w, transmute([]byte)s)
}

writer_write_attrs :: proc(w: ^Wire_Writer, attrs: Attrs) -> bool {
	if .Extended in attrs.flags {
		w.err = .Invalid_Argument
		return false
	}
	if !writer_write_u32(w, transmute(u32)attrs.flags) {
		return false
	}
	if .Size in attrs.flags {
		if !writer_write_u64(w, attrs.size) {
			return false
		}
	}
	if .Uid_Gid in attrs.flags {
		if !writer_write_u32(w, attrs.uid) || !writer_write_u32(w, attrs.gid) {
			return false
		}
	}
	if .Permissions in attrs.flags {
		if !writer_write_u32(w, attrs.permissions) {
			return false
		}
	}
	if .Acmodtime in attrs.flags {
		if !writer_write_u32(w, attrs.atime) || !writer_write_u32(w, attrs.mtime) {
			return false
		}
	}
	return true
}

writer_begin_packet :: proc(w: ^Wire_Writer, typ: Packet_Type) -> bool {
	if w.in_frame {
		w.err = .Invalid_State
		return false
	}
	if !writer_ensure(w, 5) {
		return false
	}
	w.frame_start = w.pos
	w.in_frame = true
	if !writer_write_u32(w, 0) {
		w.in_frame = false
		return false
	}
	if !writer_write_u8(w, u8(typ)) {
		w.in_frame = false
		return false
	}
	return true
}

writer_patch_u32 :: proc(w: ^Wire_Writer, offset: int, v: u32) -> bool {
	if w.err != .None {
		return false
	}
	if offset < 0 || offset > len(w.buf) - 4 {
		w.err = .Invalid_State
		return false
	}
	b := w.buf[offset:offset + 4]
	b[0] = u8(v >> 24)
	b[1] = u8(v >> 16)
	b[2] = u8(v >> 8)
	b[3] = u8(v)
	return true
}

writer_end_packet :: proc(w: ^Wire_Writer) -> bool {
	if w.err != .None || !w.in_frame {
		w.in_frame = false
		return false
	}
	payload_len := w.pos - w.frame_start - 4
	if !writer_patch_u32(w, w.frame_start, u32(payload_len)) {
		w.in_frame = false
		return false
	}
	w.in_frame = false
	return true
}

@(private)
writer_packet_result :: proc(w: ^Wire_Writer) -> (written: int, err: Error) {
	if w.err != .None {
		return 0, w.err
	}
	return w.pos, .None
}

// Name_Entry is one entry yielded by Name_Iter.
Name_Entry :: struct {
	filename: string,
	longname: string,
	attrs: Attrs,
}

// Name_Iter iterates over borrowed SSH_FXP_NAME entries without allocating.
Name_Iter :: struct {
	data: []byte,
	pos: int,
	count: u32,
	index: u32,
	ok: bool,
}

name_iter_init :: proc(raw: []byte) -> Name_Iter {
	r := reader_init(raw)
	count, ok := reader_read_u32(&r)
	return Name_Iter{
		data = raw,
		pos = r.pos,
		count = count,
		ok = ok,
	}
}

name_iter_next :: proc(it: ^Name_Iter) -> (entry: Name_Entry, ok: bool) {
	if !it.ok || it.index >= it.count {
		return {}, false
	}
	r := Wire_Reader{data = it.data, pos = it.pos}
	filename, fok := reader_read_string(&r)
	if !fok {
		it.ok = false
		return {}, false
	}
	longname, lok := reader_read_string(&r)
	if !lok {
		it.ok = false
		return {}, false
	}
	attrs, aok := reader_read_attrs(&r)
	if !aok {
		it.ok = false
		return {}, false
	}
	it.pos = r.pos
	it.index += 1
	return Name_Entry{filename = filename, longname = longname, attrs = attrs}, true
}

@(private)
validate_name_entries :: proc(r: ^Wire_Reader) -> bool {
	count, cok := reader_read_u32(r)
	if !cok {
		return false
	}
	i: u32 = 0
	for i < count {
		_, fok := reader_read_string(r)
		if !fok {
			return false
		}
		_, lok := reader_read_string(r)
		if !lok {
			return false
		}
		_, aok := reader_read_attrs(r)
		if !aok {
			return false
		}
		i += 1
	}
	return true
}
