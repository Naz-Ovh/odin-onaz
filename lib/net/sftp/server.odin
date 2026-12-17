package sftp

Server_Request :: struct {
	type: Packet_Type,
	request_id: u32,
	version: u32,
	path: string,
	path2: string,
	handle: []byte,
	handle2: []byte,
	data: []byte,
	offset: u64,
	offset2: u64,
	length: u64,
	flags: Open_Flags,
	attrs: Attrs,
	extension_name: string,
	extension_data: []byte,
}

Server :: struct {
	initialized: bool,
	client_version: u32,
	max_packet_size: int,
	extensions: Extensions,
}

server_init :: proc(s: ^Server, max_packet_size := MAX_PACKET_SIZE) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	if max_packet_size < 32 || max_packet_size > MAX_PACKET_SIZE {
		return .Invalid_Argument
	}
	s^ = Server{}
	s.max_packet_size = max_packet_size
	s.extensions = all_extensions()
	return .None
}

@(private)
parse_open_flags :: proc(raw: u32) -> (flags: Open_Flags, ok: bool) {
	ALLOWED :: u32(0x3F)
	if raw & ~ALLOWED != 0 {
		return {}, false
	}
	return transmute(Open_Flags)raw, true
}

@(private)
parse_known_extension :: proc(req: ^Server_Request, r: ^Wire_Reader, ext: Extension) -> bool {
	ok := true
	switch ext {
	case .Posix_Rename, .Hardlink:
		if req.path, ok = reader_read_string(r); !ok {
			return false
		}
		if req.path2, ok = reader_read_string(r); !ok {
			return false
		}
	case .Statvfs, .Expand_Path:
		if req.path, ok = reader_read_string(r); !ok {
			return false
		}
	case .Fstatvfs, .Fsync:
		if req.handle, ok = reader_read_bytes(r); !ok {
			return false
		}
	case .Lsetstat:
		if req.path, ok = reader_read_string(r); !ok {
			return false
		}
		if req.attrs, ok = reader_read_attrs(r); !ok {
			return false
		}
	case .Limits, .Home_Directory:
		// No request fields.
	case .Copy_Data:
		if req.handle, ok = reader_read_bytes(r); !ok {
			return false
		}
		if req.offset, ok = reader_read_u64(r); !ok {
			return false
		}
		if req.length, ok = reader_read_u64(r); !ok {
			return false
		}
		if req.handle2, ok = reader_read_bytes(r); !ok {
			return false
		}
		if req.offset2, ok = reader_read_u64(r); !ok {
			return false
		}
	case .Users_Groups_By_Id:
		uid_count, cok := reader_read_u32(r)
		if !cok || u64(uid_count) > u64(reader_remaining(r) / 4) {
			return false
		}
		i: u32 = 0
		for i < uid_count {
			_, vok := reader_read_u32(r)
			if !vok {
				return false
			}
			i += 1
		}
		gid_count, gcok := reader_read_u32(r)
		if !gcok || u64(gid_count) > u64(reader_remaining(r) / 4) {
			return false
		}
		j: u32 = 0
		for j < gid_count {
			_, vok := reader_read_u32(r)
			if !vok {
				return false
			}
			j += 1
		}
	}
	return reader_remaining(r) == 0
}

@(private)
parse_extended_fields :: proc(req: ^Server_Request, r: ^Wire_Reader) -> bool {
	body_end := len(r.data)
	extension_name, nok := reader_read_string(r)
	if !nok {
		return false
	}
	req.extension_name = extension_name
	fields_start := r.pos
	if ext, found := extension_from_name(extension_name); found {
		if !parse_known_extension(req, r, ext) {
			return false
		}
	}
	req.extension_data = r.data[fields_start:body_end]
	return true
}

@(private)
parse_server_request :: proc(r: ^Wire_Reader, typ: Packet_Type) -> (req: Server_Request, ok: bool) {
	req.type = typ
	req.request_id, ok = reader_read_u32(r)
	if !ok {
		return {}, false
	}
	switch typ {
	case .Open:
		flags_raw: u32
		if req.path, ok = reader_read_string(r); !ok {
			return {}, false
		}
		if flags_raw, ok = reader_read_u32(r); !ok {
			return {}, false
		}
		if req.flags, ok = parse_open_flags(flags_raw); !ok {
			return {}, false
		}
		if req.attrs, ok = reader_read_attrs(r); !ok {
			return {}, false
		}
		ok = reader_remaining(r) == 0
	case .Close:
		ok = true
		if req.handle, ok = reader_read_bytes(r); !ok {
			return {}, false
		}
		ok = reader_remaining(r) == 0
	case .Read:
		if req.handle, ok = reader_read_bytes(r); !ok {
			return {}, false
		}
		if req.offset, ok = reader_read_u64(r); !ok {
			return {}, false
		}
		len_raw: u32
		if len_raw, ok = reader_read_u32(r); !ok {
			return {}, false
		}
		req.length = u64(len_raw)
		ok = reader_remaining(r) == 0
	case .Write:
		if req.handle, ok = reader_read_bytes(r); !ok {
			return {}, false
		}
		if req.offset, ok = reader_read_u64(r); !ok {
			return {}, false
		}
		if req.data, ok = reader_read_bytes(r); !ok {
			return {}, false
		}
		ok = reader_remaining(r) == 0
	case .Lstat, .Stat, .Remove, .Rmdir, .Realpath, .Readlink, .Opendir:
		ok = true
		if req.path, ok = reader_read_string(r); !ok {
			return {}, false
		}
		ok = reader_remaining(r) == 0
	case .Fstat, .Fsetstat, .Readdir:
		ok = true
		if typ == .Fsetstat {
			if req.handle, ok = reader_read_bytes(r); !ok {
				return {}, false
			}
			if req.attrs, ok = reader_read_attrs(r); !ok {
				return {}, false
			}
		} else {
			if req.handle, ok = reader_read_bytes(r); !ok {
				return {}, false
			}
		}
		ok = reader_remaining(r) == 0
	case .Setstat, .Mkdir:
		if req.path, ok = reader_read_string(r); !ok {
			return {}, false
		}
		if req.attrs, ok = reader_read_attrs(r); !ok {
			return {}, false
		}
		ok = reader_remaining(r) == 0
	case .Rename, .Symlink:
		if req.path, ok = reader_read_string(r); !ok {
			return {}, false
		}
		if req.path2, ok = reader_read_string(r); !ok {
			return {}, false
		}
		ok = reader_remaining(r) == 0
	case .Extended:
		ok = parse_extended_fields(&req, r)
	case .Init, .Version, .Status, .Handle, .Data, .Name, .Attrs, .Extended_Reply:
		return {}, false
	}
	return req, ok
}

server_feed :: proc(s: ^Server, recv_buf, send_buf: []byte) -> (consumed: int, send_written: int, req: Server_Request, has_req: bool, err: Error) {
	if s == nil {
		return 0, 0, {}, false, .Invalid_Argument
	}
	if len(recv_buf) < 4 {
		return 0, 0, {}, false, .Need_More_Data
	}
	frame_len := u32(recv_buf[0]) << 24 | u32(recv_buf[1]) << 16 | u32(recv_buf[2]) << 8 | u32(recv_buf[3])
	if u64(frame_len) > u64(s.max_packet_size) {
		return 0, 0, {}, false, .Packet_Too_Large
	}
	if frame_len < 1 {
		return 0, 0, {}, false, .Protocol_Error
	}
	total := 4 + int(frame_len)
	if len(recv_buf) < total {
		return 0, 0, {}, false, .Need_More_Data
	}
	r := reader_init(recv_buf[:total])
	r.pos = 4
	typ_raw, tok := reader_read_u8(&r)
	if !tok {
		return total, 0, {}, false, .Protocol_Error
	}
	typ := Packet_Type(typ_raw)
	if typ == .Init {
		if s.initialized {
			return total, 0, {}, false, .Invalid_State
		}
		version, vok := reader_read_u32(&r)
		if !vok || reader_remaining(&r) != 0 {
			return total, 0, {}, false, .Protocol_Error
		}
		if version != PROTOCOL_VERSION {
			return total, 0, {}, false, .Unsupported_Version
		}
		written, werr := server_write_version(send_buf, s.extensions)
		if werr != .None {
			return 0, 0, {}, false, werr
		}
		s.initialized = true
		s.client_version = version
		req = Server_Request{type = .Init, version = version}
		return total, written, req, false, .None
	}
	if !s.initialized {
		return total, 0, {}, false, .Invalid_State
	}
	parsed, pok := parse_server_request(&r, typ)
	if !pok {
		return total, 0, {}, false, .Protocol_Error
	}
	return total, 0, parsed, true, .None
}

server_write_version :: proc(send_buf: []byte, extensions: Extensions) -> (written: int, err: Error) {
	w := writer_init(send_buf, MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Version)
	writer_write_u32(&w, PROTOCOL_VERSION)
	for i in 0 ..< EXTENSION_COUNT {
		ext := Extension(i)
		if ext in extensions {
			writer_write_string(&w, extension_name(ext))
			writer_write_string(&w, extension_version(ext))
		}
	}
	writer_end_packet(&w)
	return writer_packet_result(&w)
}

server_write_status :: proc(send_buf: []byte, request_id: u32, status: Status_Code, msg := "", lang := "") -> (written: int, err: Error) {
	w := writer_init(send_buf, MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Status)
	writer_write_u32(&w, request_id)
	writer_write_u32(&w, u32(status))
	writer_write_string(&w, msg)
	writer_write_string(&w, lang)
	writer_end_packet(&w)
	return writer_packet_result(&w)
}

server_write_handle :: proc(send_buf: []byte, request_id: u32, handle: []byte) -> (written: int, err: Error) {
	w := writer_init(send_buf, MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Handle)
	writer_write_u32(&w, request_id)
	writer_write_bytes(&w, handle)
	writer_end_packet(&w)
	return writer_packet_result(&w)
}

server_write_data :: proc(send_buf: []byte, request_id: u32, data: []byte) -> (written: int, err: Error) {
	w := writer_init(send_buf, MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Data)
	writer_write_u32(&w, request_id)
	writer_write_bytes(&w, data)
	writer_end_packet(&w)
	return writer_packet_result(&w)
}

server_write_attrs :: proc(send_buf: []byte, request_id: u32, attrs: Attrs) -> (written: int, err: Error) {
	w := writer_init(send_buf, MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Attrs)
	writer_write_u32(&w, request_id)
	writer_write_attrs(&w, attrs)
	writer_end_packet(&w)
	return writer_packet_result(&w)
}

Names_Writer :: struct {
	writer: Wire_Writer,
	count_pos: int,
	count: u32,
}

server_write_names_begin :: proc(send_buf: []byte, request_id: u32) -> (nw: Names_Writer, err: Error) {
	nw.writer = writer_init(send_buf, MAX_PACKET_SIZE)
	if !writer_begin_packet(&nw.writer, .Name) || !writer_write_u32(&nw.writer, request_id) {
		return nw, nw.writer.err
	}
	nw.count_pos = nw.writer.pos
	if !writer_write_u32(&nw.writer, 0) {
		return nw, nw.writer.err
	}
	return nw, .None
}

server_write_names_entry :: proc(nw: ^Names_Writer, filename, longname: string, attrs: Attrs) -> bool {
	if nw == nil || !nw.writer.in_frame {
		return false
	}
	if nw.writer.err != .None {
		return false
	}
	writer_write_string(&nw.writer, filename)
	writer_write_string(&nw.writer, longname)
	writer_write_attrs(&nw.writer, attrs)
	if nw.writer.err != .None {
		return false
	}
	nw.count += 1
	return true
}

server_write_names_end :: proc(nw: ^Names_Writer) -> (written: int, err: Error) {
	if nw == nil {
		return 0, .Invalid_Argument
	}
	if nw.writer.err == .None && nw.writer.in_frame {
		writer_patch_u32(&nw.writer, nw.count_pos, nw.count)
		writer_end_packet(&nw.writer)
	}
	return writer_packet_result(&nw.writer)
}

server_write_name_single :: proc(send_buf: []byte, request_id: u32, filename, longname: string, attrs: Attrs) -> (written: int, err: Error) {
	nw, berr := server_write_names_begin(send_buf, request_id)
	if berr != .None {
		return 0, berr
	}
	if !server_write_names_entry(&nw, filename, longname, attrs) {
		return 0, nw.writer.err
	}
	return server_write_names_end(&nw)
}

server_write_extended_reply :: proc(send_buf: []byte, request_id: u32, payload: []byte) -> (written: int, err: Error) {
	w := writer_init(send_buf, MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Extended_Reply)
	writer_write_u32(&w, request_id)
	writer_write_raw(&w, payload)
	writer_end_packet(&w)
	return writer_packet_result(&w)
}

server_write_limits :: proc(send_buf: []byte, request_id: u32, limits: Limits) -> (written: int, err: Error) {
	w := writer_init(send_buf, MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Extended_Reply)
	writer_write_u32(&w, request_id)
	writer_write_u64(&w, limits.max_packet_len)
	writer_write_u64(&w, limits.max_read_len)
	writer_write_u64(&w, limits.max_write_len)
	writer_write_u64(&w, limits.max_open_handles)
	writer_end_packet(&w)
	return writer_packet_result(&w)
}
