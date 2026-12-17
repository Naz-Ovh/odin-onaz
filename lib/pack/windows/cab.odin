// Microsoft cabinet writer (MS-CAB v1.3): one folder, MSZIP compression
// ("CK" + raw DEFLATE per 32 KiB block), embedded inside `.msi` packages.
package pack_windows

import "core:encoding/endian"
import pack "onaz:pack/core"

CAB_BLOCK :: 32 * 1024
CAB_MSZIP :: u16(1)
CAB_ATTR_ARCHIVE :: u16(0x20)

Cab_Entry :: struct {
	name: string,
	data: []u8,
}

// cab_dos_time packs a civil date/time into MS-DOS (date, time) words.
@(require_results)
cab_dos_time :: proc(year, month, day, hour, minute: u16) -> (u16, u16) {
	y := year - 1980 if year >= 1980 else 0
	return (y << 9) | (month << 5) | day, (hour << 11) | (minute << 5)
}

// cab_write serializes entries into a single-folder MSZIP cabinet.
@(require_results)
cab_write :: proc(entries: []Cab_Entry, dos_date, dos_time: u16, allocator := context.allocator) -> (res: []u8, err: pack.Error) {
	total := 0
	files_size := 0
	for e in entries {
		if len(e.name) == 0 {
			return nil, .Bad_Input
		}
		total += len(e.data)
		files_size += 16 + len(e.name) + 1
	}

	stream, serr := make([dynamic]u8, 0, total, context.temp_allocator)
	if serr != nil {
		return nil, .Alloc_Failed
	}
	defer delete(stream)
	for e in entries {
		append(&stream, ..e.data)
	}

	raw_blocks := make([dynamic][]u8, 0, (len(stream) + CAB_BLOCK - 1) / CAB_BLOCK, context.temp_allocator)
	packed_blocks := make([dynamic][]u8, 0, cap(raw_blocks), context.temp_allocator)
	defer {
		for pb in packed_blocks {
			delete(pb, context.temp_allocator)
		}
		delete(packed_blocks)
		delete(raw_blocks)
	}

	for pos := 0; pos < len(stream); pos += CAB_BLOCK {
		end := min(pos + CAB_BLOCK, len(stream))
		chunk := stream[pos:end]
		def := pack.raw_deflate_compress(chunk, context.temp_allocator) or_return
		defer delete(def, context.temp_allocator)

		blk, berr := make([]u8, 2 + len(def), context.temp_allocator)
		if berr != nil || blk == nil {
			return nil, .Alloc_Failed
		}
		blk[0] = 'C'
		blk[1] = 'K'
		copy(blk[2:], def)
		append(&raw_blocks, chunk)
		append(&packed_blocks, blk)
	}
	if len(packed_blocks) > 0xFFFF || len(entries) > 0xFFFF {
		return nil, .Format_Overflow
	}

	header_sz := 36
	folder_sz := 8
	data_start := header_sz + folder_sz + files_size
	data_sz := 0
	for pb in packed_blocks {
		data_sz += 8 + len(pb)
	}
	cab_sz := data_start + data_sz
	if u64(cab_sz) > 0xFFFF_FFFF {
		return nil, .Format_Overflow
	}

	out, oerr := make([dynamic]u8, 0, cab_sz, allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	ok := false
	defer if !ok {
		delete(out)
	}

	cab_write_header(&out, u32(cab_sz), u32(header_sz + folder_sz), u16(len(entries)), u32(data_start), u16(len(packed_blocks)))
	cab_write_files(&out, entries, dos_date, dos_time)
	cab_write_blocks(&out, raw_blocks[:], packed_blocks[:])

	ok = true
	return out[:], .None
}

@(private = "file")
cab_write_header :: proc(out: ^[dynamic]u8, cab_sz, coff_files: u32, n_files: u16, data_start: u32, n_blocks: u16) {
	hdr: [44]u8
	copy(hdr[0:4], "MSCF")
	endian.put_u32(hdr[8:12], .Little, cab_sz)
	endian.put_u32(hdr[16:20], .Little, coff_files)
	hdr[24] = 3
	hdr[25] = 1
	endian.put_u16(hdr[26:28], .Little, 1)
	endian.put_u16(hdr[28:30], .Little, n_files)
	endian.put_u16(hdr[32:34], .Little, 0x4644)
	endian.put_u32(hdr[36:40], .Little, data_start)
	endian.put_u16(hdr[40:42], .Little, n_blocks)
	endian.put_u16(hdr[42:44], .Little, CAB_MSZIP)
	append(out, ..hdr[:])
}

@(private = "file")
cab_write_files :: proc(out: ^[dynamic]u8, entries: []Cab_Entry, dos_date, dos_time: u16) {
	offset := u32(0)
	for e in entries {
		rec: [16]u8
		endian.put_u32(rec[0:4], .Little, u32(len(e.data)))
		endian.put_u32(rec[4:8], .Little, offset)
		endian.put_u16(rec[10:12], .Little, dos_date)
		endian.put_u16(rec[12:14], .Little, dos_time)
		endian.put_u16(rec[14:16], .Little, CAB_ATTR_ARCHIVE)
		append(out, ..rec[:])
		append(out, ..transmute([]u8)e.name)
		append(out, 0)
		offset += u32(len(e.data))
	}
}

@(private = "file")
cab_write_blocks :: proc(out: ^[dynamic]u8, raw_blocks, packed_blocks: [][]u8) {
	for i in 0 ..< len(packed_blocks) {
		hdr: [8]u8
		endian.put_u16(hdr[4:6], .Little, u16(len(packed_blocks[i])))
		endian.put_u16(hdr[6:8], .Little, u16(len(raw_blocks[i])))
		append(out, ..hdr[:])
		append(out, ..packed_blocks[i])
	}
}
