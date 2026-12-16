package sftp

import "base:runtime"

Client_Config :: struct {
	pipeline_depth: int,
	block_size: int,
	max_packet_size: int,
}

// Reply_Event borrows slices from the caller recv_buf passed to client_feed.
Reply_Event :: struct {
	request_id: u32,
	slot_index: int,
	kind: Packet_Type,
	status: Status_Code,
	status_msg: string,
	handle: []byte,
	data: []byte,
	attrs: Attrs,
	names_raw: []byte,
	limits: Limits,
	user_tag: u64,
}

Client_State :: enum u8 {
	Uninitialized,
	Awaiting_Version,
	Ready,
}

Request_Slot :: struct {
	in_use: bool,
	generation: u16,
	request_type: Packet_Type,
	extension: Extension,
	has_extension: bool,
	user_tag: u64,
}

Client :: struct {
	config: Client_Config,
	slots: [dynamic]Request_Slot,
	free_indices: []int,
	free_top: int,
	state: Client_State,
	version: u32,
	extensions: Extensions,
	allocator: runtime.Allocator,
}

client_init :: proc(c: ^Client, config := Client_Config{}, allocator := context.allocator) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	c^ = Client{}
	cfg := config
	if cfg.pipeline_depth <= 0 {
		cfg.pipeline_depth = DEFAULT_PIPELINE_DEPTH
	}
	if cfg.block_size <= 0 {
		cfg.block_size = DEFAULT_BLOCK_SIZE
	}
	if cfg.max_packet_size <= 0 {
		cfg.max_packet_size = MAX_PACKET_SIZE
	}
	if cfg.pipeline_depth > 65536 || cfg.block_size <= 0 || cfg.max_packet_size < 32 || cfg.max_packet_size > MAX_PACKET_SIZE {
		return .Invalid_Argument
	}
	c.config = cfg
	c.allocator = allocator
	c.slots = make([dynamic]Request_Slot, cfg.pipeline_depth, cfg.pipeline_depth, allocator)
	c.free_indices = make([]int, cfg.pipeline_depth, allocator)
	if c.slots == nil || c.free_indices == nil {
		delete(c.slots)
		delete(c.free_indices, allocator)
		c^ = Client{}
		return .Out_Of_Memory
	}
	for i in 0 ..< cfg.pipeline_depth {
		c.free_indices[i] = i
	}
	c.free_top = cfg.pipeline_depth
	c.state = .Uninitialized
	return .None
}

client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}
	allocator := c.allocator
	delete(c.slots)
	delete(c.free_indices, allocator)
	c^ = Client{}
}

@(private)
client_reserve :: proc(c: ^Client, typ: Packet_Type, user_tag: u64) -> (id: u32, idx: int, ok: bool) {
	if c.free_top <= 0 {
		return 0, -1, false
	}
	c.free_top -= 1
	idx = c.free_indices[c.free_top]
	slot := &c.slots[idx]
	slot.generation += 1
	if slot.generation == 0 {
		slot.generation = 1
	}
	slot.in_use = true
	slot.request_type = typ
	slot.extension = .Posix_Rename
	slot.has_extension = false
	slot.user_tag = user_tag
	id = (u32(slot.generation) << 16) | u32(idx)
	return id, idx, true
}

@(private)
client_rollback :: proc(c: ^Client, idx: int) {
	if idx < 0 || idx >= len(c.slots) {
		return
	}
	if c.slots[idx].in_use {
		c.slots[idx].in_use = false
		c.free_indices[c.free_top] = idx
		c.free_top += 1
	}
}

@(private)
client_release :: proc(c: ^Client, idx: int) {
	client_rollback(c, idx)
}

@(private)
client_ensure_ready :: proc(c: ^Client) -> Error {
	if c.state != .Ready {
		return .Invalid_State
	}
	return .None
}

@(private)
client_start :: proc(c: ^Client, send_buf: []byte, typ: Packet_Type, user_tag: u64) -> (w: Wire_Writer, id: u32, idx: int, err: Error) {
	if rerr := client_ensure_ready(c); rerr != .None {
		return {}, 0, -1, rerr
	}
	res_id, res_idx, ok := client_reserve(c, typ, user_tag)
	if !ok {
		return {}, 0, -1, .Pipeline_Full
	}
	id = res_id
	idx = res_idx
	w = writer_init(send_buf, c.config.max_packet_size)
	if !writer_begin_packet(&w, typ) {
		client_rollback(c, idx)
		return {}, 0, -1, w.err
	}
	if !writer_write_u32(&w, id) {
		client_rollback(c, idx)
		return {}, 0, -1, w.err
	}
	return w, id, idx, .None
}

@(private)
client_start_ext :: proc(c: ^Client, send_buf: []byte, ext: Extension, user_tag: u64) -> (w: Wire_Writer, id: u32, idx: int, err: Error) {
	if rerr := client_ensure_ready(c); rerr != .None {
		return {}, 0, -1, rerr
	}
	res_id, res_idx, ok := client_reserve(c, .Extended, user_tag)
	if !ok {
		return {}, 0, -1, .Pipeline_Full
	}
	id = res_id
	idx = res_idx
	c.slots[idx].has_extension = true
	c.slots[idx].extension = ext
	w = writer_init(send_buf, c.config.max_packet_size)
	if !writer_begin_packet(&w, .Extended) {
		client_rollback(c, idx)
		return {}, 0, -1, w.err
	}
	if !writer_write_u32(&w, id) || !writer_write_string(&w, extension_name(ext)) {
		client_rollback(c, idx)
		return {}, 0, -1, w.err
	}
	return w, id, idx, .None
}

@(private)
client_finish :: proc(c: ^Client, w: ^Wire_Writer, id: u32, idx: int) -> (written: int, request_id: u32, err: Error) {
	writer_end_packet(w)
	if w.err != .None {
		client_rollback(c, idx)
		return 0, 0, w.err
	}
	return w.pos, id, .None
}

// client_write_init writes SSH_FXP_INIT and moves the client to Awaiting_Version.
client_write_init :: proc(c: ^Client, send_buf: []byte) -> (written: int, err: Error) {
	if c == nil || c.state != .Uninitialized {
		return 0, .Invalid_State
	}
	max_packet := c.config.max_packet_size
	if max_packet <= 0 {
		max_packet = MAX_PACKET_SIZE
	}
	w := writer_init(send_buf, max_packet)
	writer_begin_packet(&w, .Init)
	writer_write_u32(&w, PROTOCOL_VERSION)
	writer_end_packet(&w)
	if w.err != .None {
		return 0, w.err
	}
	c.state = .Awaiting_Version
	c.version = 0
	c.extensions = {}
	return w.pos, .None
}

@(private)
client_feed_version :: proc(c: ^Client, r: ^Wire_Reader) -> (ev: Reply_Event, err: Error) {
	ev = Reply_Event{slot_index = -1}
	version, vok := reader_read_u32(r)
	if !vok {
		return ev, .Protocol_Error
	}
	if version != PROTOCOL_VERSION {
		return ev, .Unsupported_Version
	}
	c.extensions = {}
	for reader_remaining(r) > 0 {
		name, nok := reader_read_string(r)
		if !nok {
			return ev, .Protocol_Error
		}
		_, dok := reader_read_string(r)
		if !dok {
			return ev, .Protocol_Error
		}
		if ext, found := extension_from_name(name); found {
			c.extensions |= {ext}
		}
	}
	c.version = version
	c.state = .Ready
	ev.kind = .Version
	ev.status = .OK
	return ev, .None
}

@(private)
client_parse_reply :: proc(recv_buf: []byte, total: int, r: ^Wire_Reader, slot: Request_Slot, typ: Packet_Type, ev: ^Reply_Event) -> bool {
	ok := false
	switch typ {
	case .Status:
		code_raw, cok := reader_read_u32(r)
		if !cok || code_raw > 8 {
			return false
		}
		ev.status = Status_Code(code_raw)
		if reader_remaining(r) > 0 {
			msg, mok := reader_read_string(r)
			if !mok {
				return false
			}
			ev.status_msg = msg
		}
		if reader_remaining(r) > 0 {
			_, lok := reader_read_string(r)
			if !lok {
				return false
			}
		}
		ok = reader_remaining(r) == 0
	case .Handle:
		h, hok := reader_read_bytes(r)
		if !hok {
			return false
		}
		ev.handle = h
		ok = reader_remaining(r) == 0
	case .Data:
		d, dok := reader_read_bytes(r)
		if !dok {
			return false
		}
		ev.data = d
		ok = reader_remaining(r) == 0
	case .Name:
		raw_start := r.pos
		if !validate_name_entries(r) {
			return false
		}
		ev.names_raw = recv_buf[raw_start:total]
		ok = reader_remaining(r) == 0
	case .Attrs:
		attrs, aok := reader_read_attrs(r)
		if !aok {
			return false
		}
		ev.attrs = attrs
		ok = reader_remaining(r) == 0
	case .Extended_Reply:
		if slot.has_extension && slot.extension == .Limits {
			l: Limits
			lim_ok := true
			if l.max_packet_len, lim_ok = reader_read_u64(r); !lim_ok {
				return false
			}
			if l.max_read_len, lim_ok = reader_read_u64(r); !lim_ok {
				return false
			}
			if l.max_write_len, lim_ok = reader_read_u64(r); !lim_ok {
				return false
			}
			if l.max_open_handles, lim_ok = reader_read_u64(r); !lim_ok {
				return false
			}
			ev.limits = l
			ok = reader_remaining(r) == 0
		} else {
			ev.data = recv_buf[r.pos:total]
			r.pos = total
			ok = true
		}
	case .Init, .Version, .Open, .Close, .Read, .Write, .Lstat, .Fstat, .Setstat, .Fsetstat,
		.Opendir, .Readdir, .Remove, .Mkdir, .Rmdir, .Realpath, .Stat, .Rename, .Readlink,
		.Symlink, .Extended:
		return false
	}
	return ok
}

client_feed :: proc(c: ^Client, recv_buf: []byte) -> (consumed: int, ev: Reply_Event, err: Error) {
	ev = Reply_Event{slot_index = -1}
	if c == nil {
		return 0, ev, .Invalid_Argument
	}
	if len(recv_buf) < 4 {
		return 0, ev, .Need_More_Data
	}
	frame_len := u32(recv_buf[0]) << 24 | u32(recv_buf[1]) << 16 | u32(recv_buf[2]) << 8 | u32(recv_buf[3])
	if u64(frame_len) > u64(c.config.max_packet_size) {
		return 0, ev, .Packet_Too_Large
	}
	if frame_len < 1 {
		return 0, ev, .Protocol_Error
	}
	total := 4 + int(frame_len)
	if len(recv_buf) < total {
		return 0, ev, .Need_More_Data
	}
	if c.state == .Uninitialized {
		return 0, ev, .Invalid_State
	}
	r := reader_init(recv_buf[:total])
	r.pos = 4
	typ_raw, tok := reader_read_u8(&r)
	if !tok {
		return total, ev, .Protocol_Error
	}
	typ := Packet_Type(typ_raw)
	if c.state == .Awaiting_Version {
		if typ != .Version {
			return total, ev, .Protocol_Error
		}
		vev, verr := client_feed_version(c, &r)
		return total, vev, verr
	}
	switch typ {
	case .Status, .Handle, .Data, .Name, .Attrs, .Extended_Reply:
	case .Init, .Version, .Open, .Close, .Read, .Write, .Lstat, .Fstat, .Setstat, .Fsetstat,
		.Opendir, .Readdir, .Remove, .Mkdir, .Rmdir, .Realpath, .Stat, .Rename, .Readlink,
		.Symlink, .Extended:
		return total, ev, .Protocol_Error
	}
	id, idok := reader_read_u32(&r)
	if !idok {
		return total, ev, .Protocol_Error
	}
	slot_idx := int(id & 0xFFFF)
	gen := u16(id >> 16)
	if slot_idx >= len(c.slots) || !c.slots[slot_idx].in_use || c.slots[slot_idx].generation != gen {
		return total, ev, .Unknown_Request_Id
	}
	slot := c.slots[slot_idx]
	ev.request_id = id
	ev.slot_index = slot_idx
	ev.user_tag = slot.user_tag
	ev.kind = typ
	if !client_parse_reply(recv_buf, total, &r, slot, typ, &ev) {
		return total, ev, .Protocol_Error
	}
	client_release(c, slot_idx)
	return total, ev, .None
}

write_open :: proc(c: ^Client, send_buf: []byte, path: string, flags: Open_Flags, attrs: Attrs, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Open, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, path)
	writer_write_u32(&w, transmute(u32)flags)
	writer_write_attrs(&w, attrs)
	return client_finish(c, &w, id, idx)
}

write_close :: proc(c: ^Client, send_buf: []byte, handle: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Close, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, handle)
	return client_finish(c, &w, id, idx)
}

write_read :: proc(c: ^Client, send_buf: []byte, handle: []byte, offset: u64, length: u32, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Read, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, handle)
	writer_write_u64(&w, offset)
	writer_write_u32(&w, length)
	return client_finish(c, &w, id, idx)
}

write_write :: proc(c: ^Client, send_buf: []byte, handle: []byte, offset: u64, data: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Write, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, handle)
	writer_write_u64(&w, offset)
	writer_write_bytes(&w, data)
	return client_finish(c, &w, id, idx)
}

@(private)
client_write_path_only :: proc(c: ^Client, send_buf: []byte, typ: Packet_Type, path: string, user_tag: u64) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, typ, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, path)
	return client_finish(c, &w, id, idx)
}

@(private)
client_write_handle_only :: proc(c: ^Client, send_buf: []byte, typ: Packet_Type, handle: []byte, user_tag: u64) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, typ, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, handle)
	return client_finish(c, &w, id, idx)
}

write_stat :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_path_only(c, send_buf, .Stat, path, user_tag)
}

write_lstat :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_path_only(c, send_buf, .Lstat, path, user_tag)
}

write_fstat :: proc(c: ^Client, send_buf: []byte, handle: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_handle_only(c, send_buf, .Fstat, handle, user_tag)
}

write_setstat :: proc(c: ^Client, send_buf: []byte, path: string, attrs: Attrs, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Setstat, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, path)
	writer_write_attrs(&w, attrs)
	return client_finish(c, &w, id, idx)
}

write_fsetstat :: proc(c: ^Client, send_buf: []byte, handle: []byte, attrs: Attrs, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Fsetstat, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, handle)
	writer_write_attrs(&w, attrs)
	return client_finish(c, &w, id, idx)
}

write_opendir :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_path_only(c, send_buf, .Opendir, path, user_tag)
}

write_readdir :: proc(c: ^Client, send_buf: []byte, handle: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_handle_only(c, send_buf, .Readdir, handle, user_tag)
}

write_remove :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_path_only(c, send_buf, .Remove, path, user_tag)
}

write_mkdir :: proc(c: ^Client, send_buf: []byte, path: string, attrs: Attrs, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Mkdir, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, path)
	writer_write_attrs(&w, attrs)
	return client_finish(c, &w, id, idx)
}

write_rmdir :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_path_only(c, send_buf, .Rmdir, path, user_tag)
}

write_realpath :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_path_only(c, send_buf, .Realpath, path, user_tag)
}

write_rename :: proc(c: ^Client, send_buf: []byte, old_path, new_path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Rename, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, old_path)
	writer_write_string(&w, new_path)
	return client_finish(c, &w, id, idx)
}

write_readlink :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	return client_write_path_only(c, send_buf, .Readlink, path, user_tag)
}

write_symlink :: proc(c: ^Client, send_buf: []byte, link_path, target_path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start(c, send_buf, .Symlink, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, link_path)
	writer_write_string(&w, target_path)
	return client_finish(c, &w, id, idx)
}

write_posix_rename :: proc(c: ^Client, send_buf: []byte, old_path, new_path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Posix_Rename, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, old_path)
	writer_write_string(&w, new_path)
	return client_finish(c, &w, id, idx)
}

write_hardlink :: proc(c: ^Client, send_buf: []byte, old_path, new_path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Hardlink, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, old_path)
	writer_write_string(&w, new_path)
	return client_finish(c, &w, id, idx)
}

write_fsync :: proc(c: ^Client, send_buf: []byte, handle: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Fsync, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, handle)
	return client_finish(c, &w, id, idx)
}

write_lsetstat :: proc(c: ^Client, send_buf: []byte, path: string, attrs: Attrs, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Lsetstat, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, path)
	writer_write_attrs(&w, attrs)
	return client_finish(c, &w, id, idx)
}

write_limits :: proc(c: ^Client, send_buf: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Limits, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	return client_finish(c, &w, id, idx)
}

write_expand_path :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Expand_Path, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, path)
	return client_finish(c, &w, id, idx)
}

write_copy_data :: proc(c: ^Client, send_buf: []byte, read_handle: []byte, read_offset: u64, read_length: u64, write_handle: []byte, write_offset: u64, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Copy_Data, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, read_handle)
	writer_write_u64(&w, read_offset)
	writer_write_u64(&w, read_length)
	writer_write_bytes(&w, write_handle)
	writer_write_u64(&w, write_offset)
	return client_finish(c, &w, id, idx)
}

write_home_directory :: proc(c: ^Client, send_buf: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Home_Directory, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	return client_finish(c, &w, id, idx)
}

write_statvfs :: proc(c: ^Client, send_buf: []byte, path: string, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Statvfs, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_string(&w, path)
	return client_finish(c, &w, id, idx)
}

write_fstatvfs :: proc(c: ^Client, send_buf: []byte, handle: []byte, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Fstatvfs, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_bytes(&w, handle)
	return client_finish(c, &w, id, idx)
}

write_users_groups_by_id :: proc(c: ^Client, send_buf: []byte, uids: []u32, gids: []u32, user_tag: u64 = 0) -> (written: int, request_id: u32, err: Error) {
	w, id, idx, serr := client_start_ext(c, send_buf, .Users_Groups_By_Id, user_tag)
	if serr != .None {
		return 0, 0, serr
	}
	writer_write_u32(&w, u32(len(uids)))
	for uid in uids {
		writer_write_u32(&w, uid)
	}
	writer_write_u32(&w, u32(len(gids)))
	for gid in gids {
		writer_write_u32(&w, gid)
	}
	return client_finish(c, &w, id, idx)
}

// Transfer_Scheduler implements OpenSSH's slow-start pipeline ramp.
Transfer_Scheduler :: struct {
	pipeline_depth: int,
	window: int,
	in_flight: int,
}

transfer_scheduler_init :: proc(ts: ^Transfer_Scheduler, pipeline_depth: int) {
	depth := pipeline_depth
	if depth <= 0 {
		depth = DEFAULT_PIPELINE_DEPTH
	}
	ts.pipeline_depth = depth
	ts.window = 1
	ts.in_flight = 0
}

transfer_scheduler_can_send :: proc(ts: ^Transfer_Scheduler) -> bool {
	return ts.in_flight < ts.window && ts.in_flight < ts.pipeline_depth
}

transfer_scheduler_on_send :: proc(ts: ^Transfer_Scheduler) {
	ts.in_flight += 1
}

transfer_scheduler_on_reply :: proc(ts: ^Transfer_Scheduler) {
	if ts.in_flight > 0 {
		ts.in_flight -= 1
	}
	if ts.window < ts.pipeline_depth {
		ts.window += 1
	}
}
