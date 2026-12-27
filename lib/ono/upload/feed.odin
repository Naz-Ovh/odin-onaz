package upload

import "core:sync"
import "onaz:net/http/multipart"

// stash_view returns the unread held input of one stash.
@(private)
stash_view :: proc(s: ^Stash) -> []u8 {
	if s == nil || s.pos >= len(s.buf) {
		return nil
	}
	return s.buf[s.pos:]
}

// stash_empty tells whether one stash holds no unread input.
@(private)
stash_empty :: proc(s: ^Stash) -> bool {
	return s == nil || s.pos >= len(s.buf)
}

// stash_release gives the memory of one stash back.
@(private)
stash_release :: proc(s: ^Stash) {
	if s == nil {
		return
	}
	alloc := s.buf.allocator
	if cap(s.buf) > 0 {
		delete(s.buf)
	}
	s.buf = {}
	s.buf.allocator = alloc
	s.pos = 0
}

// stash_set_pos marks held input before a position as read, freeing an empty stash.
@(private)
stash_set_pos :: proc(s: ^Stash, pos: int) {
	s.pos = pos
	if s.pos >= len(s.buf) {
		stash_release(s)
	}
}

// stash_advance marks the first count held bytes as read, freeing an empty stash.
@(private)
stash_advance :: proc(s: ^Stash, count: int) {
	stash_set_pos(s, s.pos + count)
}

// stash_append copies new held bytes behind the unread rest.
@(private)
stash_append :: proc(s: ^Stash, data: []u8) -> bool {
	if len(data) == 0 {
		return true
	}
	_, aerr := append(&s.buf, ..data)
	return aerr == nil
}

// feed runs freshly arrived input through the parser; held input drains first.
feed :: proc(s: ^Store, ctx: rawptr, data: []u8) -> (blocked: bool, fail: Failure) {
	if s == nil {
		return false, failure_of(500, "upload unavailable")
	}
	if f := store_error(s); f.status != 0 {
		return false, f
	}
	if !stash_empty(&s.data_stash) || !stash_empty(&s.stash) {
		held_blocked, held_fail := drain_held(s, ctx)
		if held_fail.status != 0 {
			return false, held_fail
		}
		if held_blocked {
			if len(data) > 0 && !stash_append(&s.stash, data) {
				return false, failure_of(500, "upload out of memory")
			}
			return true, {}
		}
	}
	return feed_input(s, ctx, data, false)
}

// drain_held copies held input into the write buffers until it blocks or ends.
drain_held :: proc(s: ^Store, ctx: rawptr) -> (blocked: bool, fail: Failure) {
	if s == nil {
		return false, failure_of(500, "upload unavailable")
	}
	if f := store_error(s); f.status != 0 {
		return false, f
	}
	if !stash_empty(&s.data_stash) {
		done, copy_fail := copy_file_bytes(s, stash_view(&s.data_stash))
		if copy_fail.status != 0 {
			return false, copy_fail
		}
		stash_advance(&s.data_stash, done)
		if !stash_empty(&s.data_stash) {
			return true, {}
		}
	}
	if !stash_empty(&s.stash) {
		return feed_input(s, ctx, stash_view(&s.stash), true)
	}
	return false, {}
}

// finish_input drains held input at the end of the body and asks for the parser end.
finish_input :: proc(s: ^Store, ctx: rawptr) -> (blocked: bool, fail: Failure) {
	held_blocked, held_fail := drain_held(s, ctx)
	if held_fail.status != 0 || held_blocked {
		return held_blocked, held_fail
	}
	if !s.parser_done {
		ev, perr := parser_step_eof(&s.parser)
		if perr != .None {
			return false, parse_failure(perr)
		}
		if ev.kind != .Done {
			return false, parse_failure(.Eof)
		}
		s.parser_done = true
	}
	return false, {}
}

// parser_step_eof asks the parser for its end of input answer.
@(private)
parser_step_eof :: proc(p: ^multipart.Parser) -> (multipart.Event, multipart.Error) {
	ev, _, err := multipart.parser_step(p, nil, true)
	return ev, err
}

// init_parser binds the multipart boundary of a store.
init_parser :: proc(s: ^Store, boundary: string) -> Failure {
	max_parts := s.cfg.max_files + 1024
	perr := multipart.parser_init(&s.parser, boundary, multipart.Limits{max_parts = max_parts, max_part_bytes = -1}, s.alloc)
	if perr != .None {
		return parse_failure(perr)
	}
	return {}
}

// feed_input runs the parser over input and copies file data into the write buffers.
@(private)
feed_input :: proc(s: ^Store, ctx: rawptr, input: []u8, from_stash: bool) -> (blocked: bool, fail: Failure) {
	rem := input
	entry_len := len(input)
	for len(rem) > 0 {
		if f := store_error(s); f.status != 0 {
			return false, f
		}
		ev, consumed, perr := multipart.parser_step(&s.parser, rem, false)
		if perr != .None {
			return false, parse_failure(perr)
		}
		if consumed < 0 || consumed > len(rem) {
			return false, failure_of(400, "invalid multipart body")
		}
		tail := rem[consumed:]
		switch ev.kind {
		case .Need_More:
			if consumed < len(rem) {
				rem = tail
				continue
			}
			if from_stash {
				stash_set_pos(&s.stash, s.stash.pos + entry_len)
			}
			return false, {}
		case .Done:
			s.parser_done = true
			if from_stash {
				stash_release(&s.stash)
			}
			return false, {}
		case .Part_Start:
			if f := part_start(s, ctx, ev.meta); f.status != 0 {
				return false, f
			}
			rem = tail
		case .Part_End:
			if f := part_end(s); f.status != 0 {
				return false, f
			}
			rem = tail
		case .Part_Data:
			tail_pos := s.stash.pos + (entry_len - len(tail))
			data_blocked, data_fail, next := part_data(s, ev.data, tail, from_stash, tail_pos)
			if data_fail.status != 0 {
				return false, data_fail
			}
			if data_blocked {
				return true, {}
			}
			rem = next
		}
	}
	if from_stash {
		stash_set_pos(&s.stash, s.stash.pos + (entry_len - len(rem)))
	}
	return false, {}
}

// part_data handles one data event and reports the input that follows it.
@(private)
part_data :: proc(s: ^Store, data: []u8, tail: []u8, from_stash: bool, tail_pos: int) -> (blocked: bool, fail: Failure, next: []u8) {
	switch s.cur_kind {
	case .None:
		return false, {}, tail
	case .Text:
		if s.text_total + u64(len(data)) > s.cfg.max_text {
			return false, failure_of(413, "form fields too large"), nil
		}
		if _, aerr := append(&s.cur_text, ..data); aerr != nil {
			return false, failure_of(500, "upload out of memory"), nil
		}
		s.text_total += u64(len(data))
		return false, {}, tail
	case .File:
		done, copy_fail := copy_file_bytes(s, data)
		if copy_fail.status != 0 {
			return false, copy_fail, nil
		}
		if done < len(data) {
			if !stash_append(&s.data_stash, data[done:]) {
				return false, failure_of(500, "upload out of memory"), nil
			}
			if from_stash {
				stash_set_pos(&s.stash, tail_pos)
			} else if !stash_append(&s.stash, tail) {
				return false, failure_of(500, "upload out of memory"), nil
			}
			return true, {}, nil
		}
		return false, {}, tail
	}
	return false, {}, tail
}

// copy_file_bytes copies file bytes into the write buffers and reports the count copied.
@(private)
copy_file_bytes :: proc(s: ^Store, data: []u8) -> (done: int, fail: Failure) {
	offset := 0
	for offset < len(data) {
		if f := store_error(s); f.status != 0 {
			return offset, f
		}
		if s.fill_buf < 0 {
			idx, acquire_fail := fill_acquire(s)
			if acquire_fail.status != 0 {
				return offset, acquire_fail
			}
			if idx < 0 {
				return offset, {}
			}
			s.fill_buf = idx
			s.fill_used = 0
		}
		space := BUF_BYTES - s.fill_used
		seg := min(space, len(data) - offset)
		if s.cur_bytes + u64(seg) > s.cfg.max_file {
			return offset, failure_of(413, "file too large")
		}
		if s.total_bytes + u64(seg) > s.cfg.max_total {
			return offset, failure_of(413, "upload too large")
		}
		copy(s.bufs[s.fill_buf].data[s.fill_used:s.fill_used + seg], data[offset:offset + seg])
		s.fill_used += seg
		offset += seg
		s.cur_bytes += u64(seg)
		s.total_bytes += u64(seg)
		if s.fill_used == BUF_BYTES {
			if flush_fail := flush_fill(s); flush_fail.status != 0 {
				return offset, flush_fail
			}
		}
	}
	return offset, {}
}

// part_start classifies one part and prepares its file record or text buffer.
@(private)
part_start :: proc(s: ^Store, ctx: rawptr, meta: multipart.Part_Meta) -> Failure {
	if len(meta.name) > 256 {
		return failure_of(413, "field name too long")
	}
	if len(meta.filename) == 0 {
		s.cur_kind = .Text
		clear(&s.cur_text)
		delete_texts(s.alloc, s.cur_text_name)
		s.cur_text_name = ""
		name, ok := clone_str(s.alloc, meta.name)
		if !ok {
			return failure_of(500, "upload out of memory")
		}
		s.cur_text_name = name
		return {}
	}
	s.cur_kind = .File
	if len(s.files) >= s.cfg.max_files {
		return failure_of(413, "too many files")
	}
	content_type := media_of(meta.content_type)
	if len(content_type) == 0 {
		content_type = "application/octet-stream"
	}
	if !type_allowed(s.cfg.types, content_type) {
		return failure_of(415, "unsupported file type")
	}
	final_name, given_clone, random_name, name_fail := final_name(s, ctx, meta.filename)
	if name_fail.status != 0 {
		return name_fail
	}
	sync.mutex_lock(&s.mu)
	name_taken := false
	for existing in s.files {
		if existing.final_name == final_name {
			name_taken = true
			break
		}
	}
	sync.mutex_unlock(&s.mu)
	if name_taken {
		delete_texts(s.alloc, final_name, given_clone)
		return failure_of(409, "file already exists")
	}
	temp_path, temp_ok := make_temp_path(s)
	if !temp_ok {
		delete_texts(s.alloc, final_name, given_clone)
		return failure_of(500, "upload out of memory")
	}
	final_path, join_ok := join_path(s.cfg.folder, final_name, s.alloc)
	if !join_ok {
		delete_texts(s.alloc, final_name, given_clone, temp_path)
		return failure_of(500, "upload out of memory")
	}
	field, fok1 := clone_str(s.alloc, meta.name)
	ctype, fok2 := clone_str(s.alloc, content_type)
	if !fok1 || !fok2 {
		delete_texts(s.alloc, final_name, given_clone, temp_path, final_path, field, ctype)
		return failure_of(500, "upload out of memory")
	}
	record := Rec{
		field = field,
		given = given_clone,
		content_type = ctype,
		final_name = final_name,
		final_path = final_path,
		temp_path = temp_path,
		random_name = random_name,
	}
	sync.mutex_lock(&s.mu)
	_, aerr := append(&s.files, record)
	file_index := len(s.files) - 1
	sync.mutex_unlock(&s.mu)
	if aerr != nil {
		delete_texts(s.alloc, final_name, given_clone, temp_path, final_path, field, ctype)
		return failure_of(500, "upload out of memory")
	}
	s.cur_file = file_index
	s.cur_bytes = 0
	return {}
}

// final_name picks and validates the final file name of one file part.
@(private)
final_name :: proc(s: ^Store, ctx: rawptr, given: string) -> (name: string, given_clone: string, random_name: bool, fail: Failure) {
	cloned, gok := clone_str(s.alloc, given)
	if !gok {
		return "", "", false, failure_of(500, "upload out of memory")
	}
	if s.cfg.name_proc == nil {
		random, ok := random_hex(s.alloc)
		if !ok {
			delete_texts(s.alloc, cloned)
			return "", "", false, failure_of(500, "upload out of memory")
		}
		return random, cloned, true, {}
	}
	buf: [256]u8
	got := s.cfg.name_proc(s.cfg.name_user, ctx, given, buf[:])
	if !plain_name_ok(got) {
		delete_texts(s.alloc, cloned)
		return "", "", false, failure_of(500, "invalid file name")
	}
	cloned_name, ok := clone_str(s.alloc, got)
	if !ok {
		delete_texts(s.alloc, cloned)
		return "", "", false, failure_of(500, "upload out of memory")
	}
	return cloned_name, cloned, false, {}
}

// part_end flushes one part and closes its record.
@(private)
part_end :: proc(s: ^Store) -> Failure {
	switch s.cur_kind {
	case .None:
	case .Text:
		if len(s.pairs) >= 1024 {
			return failure_of(413, "too many form fields")
		}
		value, vok := clone_str(s.alloc, string(s.cur_text[:]))
		if !vok {
			return failure_of(500, "upload out of memory")
		}
		name := s.cur_text_name
		s.cur_text_name = ""
		if _, aerr := append(&s.pairs, Text_Pair{name = name, value = value}); aerr != nil {
			delete_texts(s.alloc, name, value)
			return failure_of(500, "upload out of memory")
		}
		clear(&s.cur_text)
	case .File:
		if flush_fail := flush_fill(s); flush_fail.status != 0 {
			return flush_fail
		}
		if enqueue_fail := enqueue(s, Desc{kind = .Finish, buf = -1, file = s.cur_file}); enqueue_fail.status != 0 {
			return enqueue_fail
		}
	}
	s.cur_kind = .None
	s.cur_file = -1
	s.cur_bytes = 0
	return {}
}

// fill_acquire reserves one free write buffer for the loop.
@(private)
fill_acquire :: proc(s: ^Store) -> (idx: int, fail: Failure) {
	found := -1
	sync.mutex_lock(&s.mu)
	for i in 0 ..< NUM_BUFS {
		if !s.bufs[i].busy {
			s.bufs[i].busy = true
			s.bufs[i].file = s.cur_file
			s.bufs[i].len = 0
			found = i
			break
		}
	}
	sync.mutex_unlock(&s.mu)
	if found < 0 {
		return -1, {}
	}
	if s.bufs[found].data == nil {
		data, err := make([]u8, BUF_BYTES, s.alloc)
		if err != nil {
			sync.mutex_lock(&s.mu)
			s.bufs[found].busy = false
			sync.mutex_unlock(&s.mu)
			return -1, failure_of(500, "upload out of memory")
		}
		s.bufs[found].data = data
	}
	return found, {}
}

// flush_fill queues the buffer being filled on the keeper.
@(private)
flush_fill :: proc(s: ^Store) -> Failure {
	if s.fill_buf < 0 {
		return {}
	}
	idx := s.fill_buf
	used := s.fill_used
	s.fill_buf = -1
	s.fill_used = 0
	if used == 0 {
		sync.mutex_lock(&s.mu)
		s.bufs[idx].busy = false
		s.bufs[idx].len = 0
		sync.mutex_unlock(&s.mu)
		return {}
	}
	sync.mutex_lock(&s.mu)
	s.bufs[idx].len = used
	s.bufs[idx].file = s.cur_file
	if s.cur_file >= 0 && s.cur_file < len(s.files) {
		s.files[s.cur_file].bytes = s.cur_bytes
	}
	sync.mutex_unlock(&s.mu)
	return enqueue(s, Desc{kind = .Write, buf = idx, file = s.cur_file, len = used})
}

// enqueue appends one step to the keeper queue and starts a job when none runs.
@(private)
enqueue :: proc(s: ^Store, desc: Desc) -> Failure {
	sync.mutex_lock(&s.mu)
	_, aerr := append(&s.queue, desc)
	submitted := true
	if aerr == nil {
		submitted = ensure_job_locked(s)
	}
	sync.mutex_unlock(&s.mu)
	if aerr != nil {
		return failure_of(500, "upload out of memory")
	}
	if !submitted {
		return failure_of(503, "upload busy")
	}
	return {}
}

// parse_failure maps a parser result to the answer for it.
@(private)
parse_failure :: proc(perr: multipart.Error) -> Failure {
	switch perr {
	case .None:
		return failure_of(400, "invalid multipart body")
	case .Out_Of_Memory:
		return failure_of(500, "upload out of memory")
	case .Limit_Exceeded:
		return failure_of(413, "too many form parts")
	case .Invalid_Boundary, .Invalid_Header, .Malformed, .Buffer_Too_Small, .Eof:
		return failure_of(400, "invalid multipart body")
	}
	return failure_of(400, "invalid multipart body")
}

// make_temp_path makes a fresh temporary path inside the target folder.
@(private)
make_temp_path :: proc(s: ^Store) -> (string, bool) {
	hex_name, ok := random_hex(s.alloc)
	if !ok {
		return "", false
	}
	defer delete_texts(s.alloc, hex_name)
	temp_name, err := make([]u8, 9 + len(hex_name) + 4, s.alloc)
	if err != nil {
		return "", false
	}
	copy(temp_name, transmute([]u8)string(".ono-tmp-"))
	copy(temp_name[9:], transmute([]u8)hex_name)
	copy(temp_name[9 + len(hex_name):], transmute([]u8)string(".tmp"))
	path, jok := join_path(s.cfg.folder, string(temp_name), s.alloc)
	delete(temp_name, s.alloc)
	return path, jok
}
