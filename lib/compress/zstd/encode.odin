package zstd

import "base:runtime"
import "core:hash/xxhash"

DEFAULT_LEVEL :: 3
MIN_LEVEL :: 1
MAX_LEVEL :: 4

DEFAULT_WINDOW_LOG :: 20
MIN_WINDOW_LOG :: 17
MAX_WINDOW_LOG :: 23

ENCODER_HASH4_LOG :: 15
ENCODER_HASH8_LOG :: 16
MAX_SEQUENCES :: MAX_BLOCK_SIZE / 4 + 8
ENCODER_OUT_CAP :: MAX_BLOCK_SIZE + 32

Encoder_Config :: struct {
	level:      int,
	checksum:   bool,
	window_log: u8,
}

Sequence :: struct {
	lit_len:      u32,
	match_len:    u32,
	offset_value: u32,
}

// Encoder owns reusable match-finder tables and scratch buffers; T{} is valid.
Encoder :: struct {
	allocator: runtime.Allocator,
	cfg:       Encoder_Config,
	level:     int,
	checksum:  bool,
	window_log: u8,
	window_size: int,
	dfast:     bool,

	hash4: []u64,
	hash8: []u64,
	// Index bits dropped from each hash for a table smaller than full size.
	hash4_drop: uint,
	hash8_drop: uint,
	// Tables are still zero from allocation, so the next frame need not clear them.
	tables_fresh: bool,
	hist:  []u8,
	literals: []u8,
	literals_len: int,
	seqs: []Sequence,
	seqs_len: int,
	out_buf: []u8,
	rep: [3]u32,

	fse_ll: FSE_Table,
	fse_of: FSE_Table,
	fse_ml: FSE_Table,
	enc_ll: [36 * 64]u16,
	enc_of: [29 * 32]u16,
	enc_ml: [53 * 64]u16,
	ll_code_tab: [64]u8,
	ml_code_tab: [128]u8,
	huf_prev: Huf_Tree_State,

	stream_active:      bool,
	stream_end_called:  bool,
	stream_content_size: u64,
	stream_has_content_size: bool,
	stream_xxh:         xxhash.XXH64_state,
	hist_base:          u64,
	hist_len:           int,
	frame_pos:          u64,
	encoded_pos:        u64,
	pending_pos:        int,
	pending_len:        int,
}

@(require_results)
normalize_level :: proc(level: int) -> int {
	if level == 0 {
		return DEFAULT_LEVEL
	}
	if level < MIN_LEVEL {
		return MIN_LEVEL
	}
	if level > MAX_LEVEL {
		return MAX_LEVEL
	}
	return level
}

@(require_results)
normalize_window_log :: proc(window_log: u8) -> u8 {
	if window_log == 0 {
		return DEFAULT_WINDOW_LOG
	}
	if window_log < MIN_WINDOW_LOG {
		return MIN_WINDOW_LOG
	}
	if window_log > MAX_WINDOW_LOG {
		return MAX_WINDOW_LOG
	}
	return window_log
}

// compress_bound returns a worst-case output size, or 0 on overflow.
@(require_results)
compress_bound :: proc(src_len: int) -> int {
	if src_len < 0 {
		return 0
	}
	len_u := u64(src_len)
	blocks := len_u / u64(MAX_BLOCK_SIZE) + 1
	overhead := u64(32) + blocks * 3
	if len_u > u64(max(int)) - overhead {
		return 0
	}
	return int(len_u + overhead)
}

encoder_alloc :: proc(e: ^Encoder) -> runtime.Allocator {
	if e.allocator.procedure == nil {
		e.allocator = context.allocator
	}
	return e.allocator
}

// encoder_ensure initializes a zero-valued Encoder with default settings.
@(require_results)
encoder_ensure :: proc(e: ^Encoder) -> Error {
	if e.window_size == 0 {
		return encoder_init(e, Encoder_Config{}, context.allocator)
	}
	return .None
}

@(require_results)
encoder_init :: proc(e: ^Encoder, cfg := Encoder_Config{}, allocator := context.allocator) -> Error {
	if e == nil {
		return .Invalid_Argument
	}
	if e.allocator.procedure != nil {
		encoder_destroy(e)
	}
	e^ = Encoder{}
	return encoder_setup(e, cfg, allocator, ENCODER_INPUT_ANY)
}

// encoder_setup configures a zero Encoder and allocates for input_len bytes, or ENCODER_INPUT_ANY.
@(private, require_results)
encoder_setup :: proc(e: ^Encoder, cfg: Encoder_Config, allocator: runtime.Allocator, input_len: int) -> Error {
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	e.allocator = alloc
	e.cfg = cfg
	e.level = normalize_level(cfg.level)
	e.cfg.level = e.level
	e.checksum = cfg.checksum
	e.window_log = normalize_window_log(cfg.window_log)
	e.cfg.window_log = e.window_log
	e.window_size = 1 << uint(e.window_log)
	e.dfast = e.level >= 3
	e.rep = {1, 4, 8}

	sizes := encoder_sizes(e.window_size, input_len)
	e.hash4_drop = ENCODER_HASH4_LOG - sizes.hash4_log
	// Full tables are cleared per frame as before: their first page touch then stays a write.
	e.tables_fresh = input_len != ENCODER_INPUT_ANY && sizes.hash8_log < ENCODER_HASH8_LOG
	buf4, aerr4 := make([]u64, 1 << sizes.hash4_log, alloc)
	if aerr4 != nil {
		return .Out_Of_Memory
	}
	e.hash4 = buf4
	if e.dfast {
		e.hash8_drop = ENCODER_HASH8_LOG - sizes.hash8_log
		buf8, aerr8 := make([]u64, 1 << sizes.hash8_log, alloc)
		if aerr8 != nil {
			encoder_destroy(e)
			return .Out_Of_Memory
		}
		e.hash8 = buf8
	}
	hist, herr := make([]u8, sizes.hist, alloc)
	if herr != nil {
		encoder_destroy(e)
		return .Out_Of_Memory
	}
	e.hist = hist
	lit, lerr := make([]u8, sizes.literals, alloc)
	if lerr != nil {
		encoder_destroy(e)
		return .Out_Of_Memory
	}
	e.literals = lit
	seqs, serr := make([]Sequence, sizes.seqs, alloc)
	if serr != nil {
		encoder_destroy(e)
		return .Out_Of_Memory
	}
	e.seqs = seqs
	out, oerr := make([]u8, sizes.out, alloc)
	if oerr != nil {
		encoder_destroy(e)
		return .Out_Of_Memory
	}
	e.out_buf = out

	if fse_build_predefined(&e.fse_ll, .Literals_Length) != .None ||
		fse_build_predefined(&e.fse_of, .Offset) != .None ||
		fse_build_predefined(&e.fse_ml, .Match_Length) != .None {
		encoder_destroy(e)
		return .Corrupt_FSE
	}
	if !build_encoder_tables(e) {
		encoder_destroy(e)
		return .Corrupt_FSE
	}
	return .None
}

encoder_destroy :: proc(e: ^Encoder) {
	if e == nil {
		return
	}
	if e.allocator.procedure != nil {
		alloc := e.allocator
		if len(e.hash4) > 0 {
			delete(e.hash4, alloc)
		}
		if len(e.hash8) > 0 {
			delete(e.hash8, alloc)
		}
		if len(e.hist) > 0 {
			delete(e.hist, alloc)
		}
		if len(e.literals) > 0 {
			delete(e.literals, alloc)
		}
		if len(e.seqs) > 0 {
			delete(e.seqs, alloc)
		}
		if len(e.out_buf) > 0 {
			delete(e.out_buf, alloc)
		}
	}
	e^ = Encoder{}
}

encoder_reset :: proc(e: ^Encoder) {
	if e == nil {
		return
	}
	e.stream_active = false
	e.stream_end_called = false
	e.stream_content_size = 0
	e.stream_has_content_size = false
	e.hist_base = 0
	e.hist_len = 0
	e.frame_pos = 0
	e.encoded_pos = 0
	e.pending_pos = 0
	e.pending_len = 0
	e.literals_len = 0
	e.seqs_len = 0
	e.rep = {1, 4, 8}
	e.huf_prev = {}
}

encoder_clear_tables :: proc(e: ^Encoder) {
	for i in 0..<len(e.hash4) {
		e.hash4[i] = 0
	}
	for i in 0..<len(e.hash8) {
		e.hash8[i] = 0
	}
}

@(require_results)
write_frame_header :: proc(
	dst: []u8,
	content_size: u64,
	has_content_size: bool,
	checksum: bool,
	window_log: u8,
) -> (written: int, err: Error) {
	single := has_content_size && content_size <= (u64(1) << uint(window_log))
	fcs_flag: u8
	fcs_size := 0
	if has_content_size {
		if single && content_size <= 255 {
			fcs_flag = 0
			fcs_size = 1
		} else if content_size >= 256 && content_size <= 65791 {
			fcs_flag = 1
			fcs_size = 2
		} else if content_size <= u64(max(u32)) {
			fcs_flag = 2
			fcs_size = 4
		} else {
			fcs_flag = 3
			fcs_size = 8
		}
	}
	desc := (fcs_flag << 6) | (0x20 if single else 0) | (0x04 if checksum else 0)
	total := 4 + 1 + (0 if single else 1) + fcs_size
	if len(dst) < total {
		return 0, .Output_Too_Small
	}
	store_u32le(dst, 0, ZSTD_MAGIC)
	pos := 4
	dst[pos] = desc
	pos += 1
	if !single {
		dst[pos] = (window_log - 10) << 3
		pos += 1
	}
	if has_content_size {
		switch fcs_size {
		case 1:
			dst[pos] = u8(content_size)
		case 2:
			v := u16(content_size - 256)
			dst[pos] = u8(v)
			dst[pos + 1] = u8(v >> 8)
		case 4:
			store_u32le(dst, pos, u32(content_size))
		case 8:
			store_u64le(dst, pos, content_size)
		}
		pos += fcs_size
	}
	return total, .None
}

store_u32le :: #force_inline proc(dst: []u8, off: int, v: u32) {
	dst[off] = u8(v)
	dst[off + 1] = u8(v >> 8)
	dst[off + 2] = u8(v >> 16)
	dst[off + 3] = u8(v >> 24)
}

store_u64le :: #force_inline proc(dst: []u8, off: int, v: u64) {
	store_u32le(dst, off, u32(v))
	store_u32le(dst, off + 4, u32(v >> 32))
}

@(require_results)
compress_into :: proc(e: ^Encoder, dst, src: []u8) -> (written: int, err: Error) {
	if e == nil {
		return 0, .Invalid_Argument
	}
	if e.window_size == 0 {
		if ierr := encoder_ensure(e); ierr != .None {
			return 0, ierr
		}
	}
	encoder_reset(e)
	if !e.tables_fresh {
		encoder_clear_tables(e)
	}
	e.tables_fresh = false

	header_len, herr := write_frame_header(
		dst,
		u64(len(src)),
		true,
		e.checksum,
		e.window_log,
	)
	if herr != .None {
		return 0, herr
	}
	written = header_len
	hash_state: xxhash.XXH64_state
	if e.checksum {
		if xxhash.XXH64_reset_state(&hash_state) != .None {
			return 0, .Invalid_Argument
		}
	}

	pos := 0
	for {
		block_len := min(MAX_BLOCK_SIZE, len(src) - pos)
		last := pos + block_len == len(src)
		size, berr := encode_block(
			e,
			src,
			0,
			u64(pos),
			u64(pos + block_len),
			last,
		)
		if berr != .None {
			return written, berr
		}
		if written + size > len(dst) {
			return written, .Output_Too_Small
		}
		copy(dst[written:written + size], e.out_buf[:size])
		written += size
		if e.checksum {
			if xxhash.XXH64_update(&hash_state, src[pos:pos + block_len]) != .None {
				return written, .Invalid_Argument
			}
		}
		pos += block_len
		if last {
			break
		}
	}
	if e.checksum {
		if written + 4 > len(dst) {
			return written, .Output_Too_Small
		}
		digest := xxhash.XXH64_digest(&hash_state)
		store_u32le(dst, written, u32(digest & 0xffffffff))
		written += 4
	}
	return written, .None
}

@(require_results)
drain_pending :: proc(e: ^Encoder, dst: []u8) -> (written: int, done: bool) {
	if e.pending_pos < e.pending_len {
		n := min(e.pending_len - e.pending_pos, len(dst))
		if n > 0 {
			copy(dst[:n], e.out_buf[e.pending_pos:e.pending_pos + n])
			e.pending_pos += n
			written = n
		}
	}
	if e.pending_pos >= e.pending_len {
		e.pending_pos = 0
		e.pending_len = 0
		return written, true
	}
	return written, false
}

@(require_results)
compress_stream_begin :: proc(
	e: ^Encoder,
	dst: []u8,
	content_size: u64 = 0,
	has_content_size := false,
) -> (written: int, err: Error) {
	if e == nil {
		return 0, .Invalid_Argument
	}
	if e.window_size == 0 {
		if ierr := encoder_ensure(e); ierr != .None {
			return 0, ierr
		}
	}
	if e.stream_active {
		return 0, .Invalid_Argument
	}
	encoder_reset(e)
	encoder_clear_tables(e)
	hsize, herr := write_frame_header(
		dst,
		content_size,
		has_content_size,
		e.checksum,
		e.window_log,
	)
	if herr != .None {
		return 0, herr
	}
	e.stream_active = true
	e.stream_end_called = false
	e.stream_content_size = content_size
	e.stream_has_content_size = has_content_size
	if e.checksum {
		if xxhash.XXH64_reset_state(&e.stream_xxh) != .None {
			e.stream_active = false
			return 0, .Invalid_Argument
		}
	}
	return hsize, .None
}

@(require_results)
compress_stream_write :: proc(
	e: ^Encoder,
	dst, src: []u8,
) -> (read, written: int, err: Error) {
	if e == nil || !e.stream_active || e.stream_end_called {
		return 0, 0, .Invalid_Argument
	}
	for {
		if e.pending_pos < e.pending_len {
			n, done := drain_pending(e, dst[written:])
			written += n
			if !done {
				return read, written, .Output_Too_Small
			}
		}
		if read >= len(src) {
			return read, written, .None
		}
		raw_pending := int(e.frame_pos - e.encoded_pos)
		room := MAX_BLOCK_SIZE - raw_pending
		if room <= 0 {
			return read, written, .Invalid_Argument
		}
		n := min(room, len(src) - read)
		if e.stream_has_content_size {
			if e.frame_pos > e.stream_content_size ||
				u64(n) > e.stream_content_size - e.frame_pos {
				return read, written, .Invalid_Argument
			}
		}
		if e.hist_len + n > len(e.hist) {
			new_base: u64
			if e.encoded_pos > u64(e.window_size) {
				new_base = e.encoded_pos - u64(e.window_size)
			}
			if new_base > e.hist_base {
				drop := int(new_base - e.hist_base)
				if drop > e.hist_len {
					drop = e.hist_len
				}
				if drop > 0 && drop < e.hist_len {
					copy(e.hist[:e.hist_len - drop], e.hist[drop:e.hist_len])
				}
				e.hist_len -= drop
				e.hist_base += u64(drop)
			}
			if e.hist_len + n > len(e.hist) {
				return read, written, .Invalid_Argument
			}
		}
		copy(e.hist[e.hist_len:e.hist_len + n], src[read:read + n])
		if e.checksum {
			if xxhash.XXH64_update(&e.stream_xxh, src[read:read + n]) != .None {
				return read, written, .Invalid_Argument
			}
		}
		e.hist_len += n
		e.frame_pos += u64(n)
		read += n

		if e.frame_pos - e.encoded_pos >= u64(MAX_BLOCK_SIZE) {
			block_start := e.encoded_pos
			block_end := e.frame_pos
			size, berr := encode_block(
				e,
				e.hist[:e.hist_len],
				e.hist_base,
				block_start,
				block_end,
				false,
			)
			if berr != .None {
				return read, written, berr
			}
			e.encoded_pos = block_end
			e.pending_pos = 0
			e.pending_len = size
		}
	}
}

@(require_results)
compress_stream_end :: proc(e: ^Encoder, dst: []u8) -> (written: int, err: Error) {
	if e == nil || !e.stream_active {
		return 0, .Invalid_Argument
	}
	written = 0
	if e.pending_pos < e.pending_len {
		n, done := drain_pending(e, dst[written:])
		written += n
		if !done {
			return written, .Output_Too_Small
		}
	}
	if !e.stream_end_called {
		if e.stream_has_content_size && e.frame_pos != e.stream_content_size {
			return written, .Invalid_Argument
		}
		block_start := e.encoded_pos
		block_end := e.frame_pos
		size, berr := encode_block(
			e,
			e.hist[:e.hist_len],
			e.hist_base,
			block_start,
			block_end,
			true,
		)
		if berr != .None {
			return written, berr
		}
		e.encoded_pos = block_end
		total := size
		if e.checksum {
			digest := xxhash.XXH64_digest(&e.stream_xxh)
			if total + 4 > len(e.out_buf) {
				return written, .Out_Of_Memory
			}
			store_u32le(e.out_buf, total, u32(digest & 0xffffffff))
			total += 4
		}
		e.pending_pos = 0
		e.pending_len = total
		e.stream_end_called = true
	}
	n, done := drain_pending(e, dst[written:])
	written += n
	if !done {
		return written, .Output_Too_Small
	}
	e.stream_active = false
	return written, .None
}

// compress allocates the output and a temporary encoder sized to src.
@(require_results)
compress :: proc(
	src: []u8,
	level := DEFAULT_LEVEL,
	checksum := false,
	allocator := context.allocator,
) -> ([]u8, Error) {
	cfg := Encoder_Config{level = level, checksum = checksum}
	e: Encoder
	if ierr := encoder_setup(&e, cfg, allocator, len(src)); ierr != .None {
		return nil, ierr
	}
	defer encoder_destroy(&e)
	bound := compress_bound(len(src))
	if bound <= 0 {
		return nil, .Out_Of_Memory
	}
	out, aerr := make([]u8, bound, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	written, cerr := compress_into(&e, out, src)
	if cerr != .None {
		delete(out, allocator)
		return nil, cerr
	}
	return out[:written], .None
}
