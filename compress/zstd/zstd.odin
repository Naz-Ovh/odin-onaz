package zstd

import "base:runtime"
import "core:hash/xxhash"

ZSTD_MAGIC      :: 0xFD2FB528
SKIPPABLE_BASE  :: 0x184D2A50
SKIPPABLE_MASK  :: 0xFFFFFFF0

DEFAULT_MAX_WINDOW_SIZE :: 8 * 1024 * 1024

Error :: enum {
	None,
	Truncated,
	Bad_Magic,
	Unsupported_Version,
	Corrupt_Frame,
	Corrupt_Block,
	Corrupt_Literals,
	Corrupt_Huffman,
	Corrupt_FSE,
	Corrupt_Sequences,
	Window_Too_Large,
	Checksum_Mismatch,
	Output_Too_Small,
	Dictionary_Mismatch,
	Invalid_Dictionary,
	Invalid_Argument,
	Out_Of_Memory,
}

Decoder_Config :: struct {
	max_window_size: int,
}

Frame_Header :: struct {
	single_segment: bool,
	checksum:       bool,
	dict_id:        u32,
	has_fcs:        bool,
	fcs:            u64,
	window_size:    u64,
	header_len:     int,
}

// Decoder owns reusable tables and buffers; T{} is a valid zero value.
Decoder :: struct {
	allocator: runtime.Allocator,
	cfg:       Decoder_Config,

	dict_content:   []u8,
	dict_set:       bool,
	dict_formatted: bool,
	dict_id:        u32,
	dict_rep:       [3]u64,
	dict_huf:       HUF_Table,
	dict_ll:        FSE_Table,
	dict_of:        FSE_Table,
	dict_ml:        FSE_Table,

	huf:        HUF_Table,
	ll:         FSE_Table,
	of:         FSE_Table,
	ml:         FSE_Table,
	huf_valid:  bool,
	ll_valid:   bool,
	of_valid:   bool,
	ml_valid:   bool,
	rep:        [3]u64,
	literals:   []u8,

	stream_phase:       Stream_Phase,
	stream_frames_done: int,
	stream_done:        bool,
	stream_skip_remain: u64,
	stream_last_block:  bool,
	stream_block_type:  u8,
	stream_block_size:  u64,
	frame_window:       u64,
	frame_fcs:          u64,
	frame_has_fcs:      bool,
	frame_checksum:     bool,
	frame_output_pos:   u64,
	frame_block_max:    u64,
	frame_dict_id:      u32,
	xxh:                xxhash.XXH64_state,

	in_buf:      []u8,
	in_len:      int,
	stage:       []u8,
	stage_len:   int,
	stage_flush: int,
	window_data: []u8,
	ring:        Window_Ring,
}

@(require_results)
load_u16le :: proc(data: []u8, off: int) -> u16 {
	return u16(data[off]) | u16(data[off + 1]) << 8
}

@(require_results)
load_u32le :: proc(data: []u8, off: int) -> u32 {
	return u32(data[off]) | u32(data[off + 1]) << 8 | u32(data[off + 2]) << 16 | u32(data[off + 3]) << 24
}

@(require_results)
load_u64le :: proc(data: []u8, off: int) -> u64 {
	return u64(data[off]) |
		u64(data[off + 1]) << 8 |
		u64(data[off + 2]) << 16 |
		u64(data[off + 3]) << 24 |
		u64(data[off + 4]) << 32 |
		u64(data[off + 5]) << 40 |
		u64(data[off + 6]) << 48 |
		u64(data[off + 7]) << 56
}

@(require_results)
is_skippable_magic :: proc(magic: u32) -> bool {
	return (magic & SKIPPABLE_MASK) == SKIPPABLE_BASE
}

decoder_init :: proc(d: ^Decoder, cfg := Decoder_Config{}, allocator := context.allocator) {
	if d == nil {
		return
	}
	d^ = Decoder{}
	d.allocator = allocator
	d.cfg.max_window_size = cfg.max_window_size if cfg.max_window_size > 0 else DEFAULT_MAX_WINDOW_SIZE
	d.dict_rep = {1, 4, 8}
	d.rep = {1, 4, 8}
	d.stream_phase = .Need_Magic
}

decoder_destroy :: proc(d: ^Decoder) {
	if d == nil {
		return
	}
	if d.allocator.procedure != nil {
		if len(d.dict_content) > 0 {
			delete(d.dict_content, d.allocator)
		}
		if len(d.literals) > 0 {
			delete(d.literals, d.allocator)
		}
		if len(d.in_buf) > 0 {
			delete(d.in_buf, d.allocator)
		}
		if len(d.stage) > 0 {
			delete(d.stage, d.allocator)
		}
		if len(d.window_data) > 0 {
			delete(d.window_data, d.allocator)
		}
	}
	d^ = Decoder{}
}

decoder_reset :: proc(d: ^Decoder) {
	if d == nil {
		return
	}
	d.huf_valid = false
	d.ll_valid = false
	d.of_valid = false
	d.ml_valid = false
	d.rep = {1, 4, 8}
	d.stream_phase = .Need_Magic
	d.stream_frames_done = 0
	d.stream_done = false
	d.stream_skip_remain = 0
	d.stream_last_block = false
	d.stream_block_type = 0
	d.stream_block_size = 0
	d.frame_window = 0
	d.frame_fcs = 0
	d.frame_has_fcs = false
	d.frame_checksum = false
	d.frame_output_pos = 0
	d.frame_block_max = 0
	d.frame_dict_id = 0
	d.in_len = 0
	d.stage_len = 0
	d.stage_flush = 0
	d.ring = Window_Ring{data = d.window_data, start = 0, len = 0, end_pos = 0}
}

@(require_results)
decoder_allocator :: proc(d: ^Decoder) -> runtime.Allocator {
	if d.allocator.procedure == nil {
		d.allocator = context.allocator
	}
	return d.allocator
}

@(require_results)
decoder_max_window :: proc(d: ^Decoder) -> int {
	if d == nil {
		return DEFAULT_MAX_WINDOW_SIZE
	}
	if d.cfg.max_window_size > 0 {
		return d.cfg.max_window_size
	}
	return DEFAULT_MAX_WINDOW_SIZE
}

@(require_results)
frame_header_extra_size :: proc(desc: u8) -> int {
	size := 1
	single := (desc & 0x20) != 0
	if !single {
		size += 1
	}
	switch desc & 3 {
	case 0:
	case 1:
		size += 1
	case 2:
		size += 2
	case 3:
		size += 4
	}
	fcs_flag := desc >> 6
	if fcs_flag == 0 {
		if single {
			size += 1
		}
	} else if fcs_flag == 1 {
		size += 2
	} else if fcs_flag == 2 {
		size += 4
	} else {
		size += 8
	}
	return size
}

@(require_results)
parse_frame_header :: proc(src: []u8) -> (hdr: Frame_Header, err: Error) {
	if len(src) < 1 {
		return hdr, .Truncated
	}
	desc := src[0]
	fcs_flag := desc >> 6
	single := (desc & 0x20) != 0
	reserved := (desc & 0x08) != 0
	checksum := (desc & 0x04) != 0
	dict_flag := desc & 3
	if reserved {
		return hdr, .Corrupt_Frame
	}
	pos := 1
	if !single {
		if pos >= len(src) {
			return hdr, .Truncated
		}
		wd := src[pos]
		pos += 1
		exponent := int(wd >> 3)
		mantissa := u64(wd & 7)
		base := u64(1) << uint(10 + exponent)
		hdr.window_size = base + (base / 8) * mantissa
	}

	dict_id: u32
	switch dict_flag {
	case 0:
	case 1:
		if len(src) - pos < 1 {
			return hdr, .Truncated
		}
		dict_id = u32(src[pos])
		pos += 1
	case 2:
		if len(src) - pos < 2 {
			return hdr, .Truncated
		}
		dict_id = u32(load_u16le(src, pos))
		pos += 2
	case 3:
		if len(src) - pos < 4 {
			return hdr, .Truncated
		}
		dict_id = load_u32le(src, pos)
		pos += 4
	}
	hdr.dict_id = dict_id

	fcs_size := 0
	switch fcs_flag {
	case 0:
		fcs_size = 1 if single else 0
	case 1:
		fcs_size = 2
	case 2:
		fcs_size = 4
	case 3:
		fcs_size = 8
	}
	if fcs_size > 0 {
		if len(src) - pos < fcs_size {
			return hdr, .Truncated
		}
		hdr.has_fcs = true
		switch fcs_size {
		case 1:
			hdr.fcs = u64(src[pos])
		case 2:
			hdr.fcs = u64(load_u16le(src, pos)) + 256
		case 4:
			hdr.fcs = u64(load_u32le(src, pos))
		case 8:
			hdr.fcs = load_u64le(src, pos)
		}
		pos += fcs_size
	}
	if single {
		hdr.window_size = hdr.fcs
	}
	hdr.single_segment = single
	hdr.checksum = checksum
	hdr.header_len = pos
	return hdr, .None
}

@(require_results)
frame_content_size :: proc(src: []u8) -> (size: u64, known: bool, err: Error) {
	if len(src) < 4 {
		return 0, false, .Truncated
	}
	magic := load_u32le(src, 0)
	if magic == ZSTD_MAGIC {
		hdr, herr := parse_frame_header(src[4:])
		if herr != .None {
			return 0, false, herr
		}
		return hdr.fcs, hdr.has_fcs, .None
	}
	if is_skippable_magic(magic) {
		return 0, false, .None
	}
	return 0, false, .Bad_Magic
}

@(require_results)
decode_frame_direct :: proc(d: ^Decoder, src: []u8, dst: []u8) -> (consumed: int, produced: int, err: Error) {
	if len(src) < 4 {
		return 0, 0, .Truncated
	}
	magic := load_u32le(src, 0)
	if magic != ZSTD_MAGIC {
		return 0, 0, .Bad_Magic
	}
	hdr, herr := parse_frame_header(src[4:])
	if herr != .None {
		return 0, 0, herr
	}
	if hdr.window_size > u64(decoder_max_window(d)) {
		return 0, 0, .Window_Too_Large
	}
	if derr := apply_dictionary_frame(d, hdr.dict_id); derr != .None {
		return 0, 0, derr
	}
	block_max := min(hdr.window_size, u64(MAX_BLOCK_SIZE))
	out := Output_Target{
		mode            = .Direct,
		data            = dst,
		base_pos        = 0,
		frame_pos       = 0,
		block_start_pos = 0,
		block_max       = block_max,
		window_size     = hdr.window_size,
		has_fcs         = hdr.has_fcs,
		fcs             = hdr.fcs,
		dict_content    = d.dict_content,
		window          = nil,
	}
	hash_state: xxhash.XXH64_state
	if hdr.checksum {
		if xxhash.XXH64_reset_state(&hash_state) != .None {
			return 0, 0, .Invalid_Argument
		}
	}

	pos := 4 + hdr.header_len
	last := false
	for !last {
		if len(src) - pos < 3 {
			return 0, 0, .Truncated
		}
		bh := u32(src[pos]) | u32(src[pos + 1]) << 8 | u32(src[pos + 2]) << 16
		pos += 3
		last = (bh & 1) != 0
		btype := (bh >> 1) & 3
		bsize := u64(bh >> 3)
		if bsize > block_max {
			return 0, 0, .Corrupt_Block
		}
		out.block_start_pos = out.frame_pos
		switch btype {
		case 0:
			if bsize > u64(len(src) - pos) {
				return 0, 0, .Truncated
			}
			n := int(bsize)
			if werr := out_write_bytes(&out, src[pos:pos + n]); werr != .None {
				return 0, 0, werr
			}
			pos += n
		case 1:
			if len(src) - pos < 1 {
				return 0, 0, .Truncated
			}
			value := src[pos]
			pos += 1
			if werr := out_write_repeated(&out, value, bsize); werr != .None {
				return 0, 0, werr
			}
		case 2:
			if bsize > u64(len(src) - pos) {
				return 0, 0, .Truncated
			}
			n := int(bsize)
			if werr := decode_compressed_block(d, src[pos:pos + n], &out, &d.rep); werr != .None {
				return 0, 0, werr
			}
			pos += n
		case 3:
			return 0, 0, .Corrupt_Block
		}
		if hdr.checksum {
			start := int(out.block_start_pos)
			end := int(out.frame_pos)
			if xxhash.XXH64_update(&hash_state, dst[start:end]) != .None {
				return 0, 0, .Invalid_Argument
			}
		}
	}

	if hdr.checksum {
		if len(src) - pos < 4 {
			return 0, 0, .Truncated
		}
		expected := load_u32le(src, pos)
		pos += 4
		digest := xxhash.XXH64_digest(&hash_state)
		if u32(digest & 0xffffffff) != expected {
			return 0, 0, .Checksum_Mismatch
		}
	}
	if hdr.has_fcs && out.frame_pos != hdr.fcs {
		return 0, 0, .Corrupt_Frame
	}
	return pos, int(out.frame_pos), .None
}

@(require_results)
decompress_into :: proc(d: ^Decoder, dst, src: []u8) -> (written: int, err: Error) {
	if d == nil {
		return 0, .Invalid_Argument
	}
	if len(src) == 0 {
		return 0, .Truncated
	}
	pos := 0
	for pos < len(src) {
		if len(src) - pos < 4 {
			return written, .Truncated
		}
		magic := load_u32le(src, pos)
		if magic == ZSTD_MAGIC {
			consumed, produced, ferr := decode_frame_direct(d, src[pos:], dst[written:])
			if ferr != .None {
				return written, ferr
			}
			written += produced
			pos += consumed
		} else if is_skippable_magic(magic) {
			if len(src) - pos < 8 {
				return written, .Truncated
			}
			fsize := u64(load_u32le(src, pos + 4))
			if fsize > u64(len(src) - pos - 8) {
				return written, .Truncated
			}
			pos += 8 + int(fsize)
		} else {
			return written, .Bad_Magic
		}
	}
	return written, .None
}

// decompress_high runs the public low-tier API with a growing output buffer.
@(require_results)
decompress_high :: proc(d: ^Decoder, src: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(src) == 0 {
		return nil, .Truncated
	}
	size_known, known, ferr := frame_content_size(src)
	if ferr != .None {
		return nil, ferr
	}
	cap := 64 * 1024
	if known {
		limit := u64(1024 * 1024)
		if u64(len(src)) <= u64(max(int)) / 32 {
			ratio_limit := u64(len(src)) * 32
			if ratio_limit > limit {
				limit = ratio_limit
			}
		}
		if limit > u64(max(int)) {
			limit = u64(max(int))
		}
		if size_known <= limit {
			cap = int(size_known)
		} else {
			cap = int(limit)
		}
	}
	for {
		buf, aerr := make([]u8, cap, allocator)
		if aerr != nil {
			return nil, .Out_Of_Memory
		}
		written, derr := decompress_into(d, buf, src)
		if derr == .None {
			return buf[:written], .None
		}
		delete(buf, allocator)
		if derr != .Output_Too_Small {
			return nil, derr
		}
		next_cap := cap * 2
		if next_cap < 1024 {
			next_cap = 1024
		}
		if next_cap <= cap || next_cap < 0 {
			return nil, .Out_Of_Memory
		}
		cap = next_cap
		decoder_reset(d)
	}
}

@(require_results)
decompress :: proc(
	src: []u8,
	allocator := context.allocator,
	max_window_size := DEFAULT_MAX_WINDOW_SIZE,
) -> ([]u8, Error) {
	d: Decoder
	decoder_init(&d, Decoder_Config{max_window_size = max_window_size}, allocator)
	defer decoder_destroy(&d)
	return decompress_high(&d, src, allocator)
}

@(require_results)
decompress_with_dict :: proc(
	src, dict: []u8,
	allocator := context.allocator,
	max_window_size := DEFAULT_MAX_WINDOW_SIZE,
) -> ([]u8, Error) {
	d: Decoder
	decoder_init(&d, Decoder_Config{max_window_size = max_window_size}, allocator)
	defer decoder_destroy(&d)
	if derr := decoder_set_dict(&d, dict); derr != .None {
		return nil, derr
	}
	return decompress_high(&d, src, allocator)
}
