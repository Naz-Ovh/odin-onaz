// SQLite-compatible WAL header, frame, checksum and commit index.
package turso

import "base:runtime"
import "core:slice"

// WAL format constants.
WAL_HEADER_SIZE :: 32
WAL_FRAME_HEADER_SIZE :: 24
WAL_FORMAT_VERSION :: u32(3007000)
WAL_MAGIC_LE :: u32(0x377f0682)
WAL_MAGIC_BE :: u32(0x377f0683)

// Decoded 32-byte WAL header.
WAL_Header :: struct {
	magic:          u32,
	format_version: u32,
	page_size:      u32,
	checkpoint_seq: u32,
	salt1:          u32,
	salt2:          u32,
	checksum1:      u32,
	checksum2:      u32,
}

// Decoded 24-byte WAL frame header.
WAL_Frame_Header :: struct {
	page_number:         u32,
	db_size_after_commit: u32,
	salt1:               u32,
	salt2:               u32,
	checksum1:           u32,
	checksum2:           u32,
}

// One committed WAL frame position for a page.
WAL_Frame_Entry :: struct {
	page_number:  u32,
	frame_offset: i64,
}

// Commit-validated page-to-WAL-frame index.
WAL_Index :: struct {
	header:     WAL_Header,
	has_header: bool,
	entries:    []WAL_Frame_Entry,
	db_size:    u32,
	frame_count: int,
	allocator:  runtime.Allocator,
}

// Computes the cumulative SQLite WAL checksum using magic's byte order.
wal_checksum :: proc(data: []u8, s0: u32, s1: u32, magic: u32) -> (u32, u32) {
	a0 := s0
	a1 := s1
	little := magic == WAL_MAGIC_LE
	i := 0
	for i + 8 <= len(data) {
		w0: u32
		w1: u32
		if little {
			w0 = read_u32_le(data[i:i + 4])
			w1 = read_u32_le(data[i + 4:i + 8])
		} else {
			w0 = read_u32_be(data[i:i + 4])
			w1 = read_u32_be(data[i + 4:i + 8])
		}
		a0 += w0 + a1
		a1 += w1 + a0
		i += 8
	}
	return a0, a1
}

// Parses and validates one WAL header, including its checksum.
@(require_results)
wal_parse_header :: proc(data: []u8) -> (h: WAL_Header, err: Error) {
	if len(data) < WAL_HEADER_SIZE {
		return {}, .Invalid_WAL
	}
	magic := read_u32_be(data[0:4])
	if magic != WAL_MAGIC_LE && magic != WAL_MAGIC_BE {
		return {}, .Invalid_WAL
	}
	format_version := read_u32_be(data[4:8])
	if format_version != WAL_FORMAT_VERSION {
		return {}, .Invalid_WAL
	}
	page_size := read_u32_be(data[8:12])
	if page_size < MIN_PAGE_SIZE || page_size > MAX_PAGE_SIZE || (page_size & (page_size - 1)) != 0 {
		return {}, .Invalid_WAL
	}
	h = WAL_Header{
		magic          = magic,
		format_version = format_version,
		page_size      = page_size,
		checkpoint_seq = read_u32_be(data[12:16]),
		salt1          = read_u32_be(data[16:20]),
		salt2          = read_u32_be(data[20:24]),
		checksum1      = read_u32_be(data[24:28]),
		checksum2      = read_u32_be(data[28:32]),
	}
	c0, c1 := wal_checksum(data[0:24], 0, 0, magic)
	if c0 != h.checksum1 || c1 != h.checksum2 {
		return {}, .Invalid_WAL
	}
	return h, .None
}

// Parses one 24-byte WAL frame header.
@(require_results)
wal_parse_frame_header :: proc(data: []u8) -> (h: WAL_Frame_Header, err: Error) {
	if len(data) < WAL_FRAME_HEADER_SIZE {
		return {}, .Invalid_WAL
	}
	return WAL_Frame_Header{
		page_number          = read_u32_be(data[0:4]),
		db_size_after_commit = read_u32_be(data[4:8]),
		salt1                = read_u32_be(data[8:12]),
		salt2                = read_u32_be(data[12:16]),
		checksum1            = read_u32_be(data[16:20]),
		checksum2            = read_u32_be(data[20:24]),
	}, .None
}

// Releases index entries; nil-safe and resets idx.
wal_index_destroy :: proc(idx: ^WAL_Index) {
	if idx == nil {
		return
	}
	if idx.entries != nil {
		delete(idx.entries, idx.allocator)
	}
	idx^ = {}
}

// Looks up the latest committed frame for page_number in a sorted index.
wal_index_lookup :: proc(idx: ^WAL_Index, page_number: u32) -> (entry: WAL_Frame_Entry, found: bool) {
	if idx == nil || len(idx.entries) == 0 {
		return {}, false
	}
	lo := 0
	hi := len(idx.entries)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		p := idx.entries[mid].page_number
		if p == page_number {
			return idx.entries[mid], true
		}
		if p < page_number {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return {}, false
}

@(private = "package")
_wal_entry_less :: proc(a, b: WAL_Frame_Entry) -> bool {
	if a.page_number != b.page_number {
		return a.page_number < b.page_number
	}
	return a.frame_offset < b.frame_offset
}

// Scans WAL bytes, validating salts/checksums and keeping only committed frames.
@(require_results)
wal_scan :: proc(data: []u8, allocator := context.allocator) -> (idx: WAL_Index, err: Error) {
	idx.allocator = allocator
	if len(data) == 0 {
		return idx, .None
	}
	hdr, herr := wal_parse_header(data)
	if herr != .None {
		return WAL_Index{allocator = allocator}, herr
	}
	idx.header = hdr
	idx.has_header = true
	frame_size := WAL_FRAME_HEADER_SIZE + int(hdr.page_size)
	frames: [dynamic]WAL_Frame_Entry
	frames.allocator = allocator
	prev0 := hdr.checksum1
	prev1 := hdr.checksum2
	commit_count := 0
	db_size := u32(0)
	off := WAL_HEADER_SIZE
	for frame_size <= len(data) - off {
		fh, ferr := wal_parse_frame_header(data[off:off + WAL_FRAME_HEADER_SIZE])
		if ferr != .None {
			break
		}
		if fh.salt1 != hdr.salt1 || fh.salt2 != hdr.salt2 || fh.page_number == 0 {
			break
		}
		c0, c1 := wal_checksum(data[off:off + 8], prev0, prev1, hdr.magic)
		c0, c1 = wal_checksum(data[off + WAL_FRAME_HEADER_SIZE:off + frame_size], c0, c1, hdr.magic)
		if c0 != fh.checksum1 || c1 != fh.checksum2 {
			break
		}
		entry := WAL_Frame_Entry{
			page_number  = fh.page_number,
			frame_offset = i64(off),
		}
		if _, aerr := append(&frames, entry); aerr != nil {
			delete(frames[:], allocator)
			return WAL_Index{allocator = allocator}, .Out_Of_Memory
		}
		prev0 = c0
		prev1 = c1
		if fh.db_size_after_commit > 0 {
			commit_count = len(frames)
			db_size = fh.db_size_after_commit
		}
		off += frame_size
	}
	if commit_count == 0 {
		delete(frames[:], allocator)
		idx.frame_count = 0
		idx.db_size = 0
		return idx, .None
	}
	committed := frames[:commit_count]
	slice.sort_by(committed, _wal_entry_less)
	write := 0
	for i in 0 ..< commit_count {
		if i + 1 < commit_count && committed[i + 1].page_number == committed[i].page_number {
			continue
		}
		committed[write] = committed[i]
		write += 1
	}
	if rerr := resize(&frames, write); rerr != nil {
		delete(frames[:], allocator)
		return WAL_Index{allocator = allocator}, .Out_Of_Memory
	}
	idx.entries = frames[:]
	idx.db_size = db_size
	idx.frame_count = commit_count
	return idx, .None
}
