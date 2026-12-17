// Core types and zero-allocation directory probing for ICO and CUR files.
package ico

import "base:runtime"

// Error reports every container decode and encode failure.
Error :: enum u8 {
	None,
	Empty_Input,
	Invalid_Header,
	Invalid_Directory,
	Out_Of_Bounds,
	Unsupported_Format,
	Invalid_Dimensions,
	Dimensions_Too_Large,
	Corrupt_Payload,
	Too_Many_Entries,
	Out_Of_Memory,
}

// Kind is the container type stored in the ICONDIR header.
Kind :: enum u16 {
	Icon   = 1,
	Cursor = 2,
}

// Payload_Kind identifies how one directory entry stores its pixels.
Payload_Kind :: enum u8 {
	Bmp,
	Png,
}

// Entry_Info describes one probed directory entry. Payload aliases the
// input data; the directory fields hold hotspots when Kind is .Cursor.
Entry_Info :: struct {
	width:              u32,
	height:             u32,
	color_count:        u8,
	planes_or_hotspot_x: u16,
	bpp_or_hotspot_y:   u16,
	payload_kind:       Payload_Kind,
	payload:            []u8,
}

// Image is a decoded, row-major top-down packed RGBA8 bitmap.
Image :: struct {
	pixels:    []u8,
	width:     u32,
	height:    u32,
	hotspot_x: u16,
	hotspot_y: u16,
	allocator: runtime.Allocator,
}

// Encode_Format selects the payload format for one encoded entry.
Encode_Format :: enum u8 {
	Auto,
	Bmp,
	Png,
}

// Encode_Entry holds one RGBA8 image to encode into an ICO or CUR file.
Encode_Entry :: struct {
	pixels:    []u8,
	width:     u32,
	height:    u32,
	hotspot_x: u16,
	hotspot_y: u16,
	format:    Encode_Format,
}

ICONDIR_SIZE        :: 6
ICONDIRENTRY_SIZE   :: 16
PNG_SIGNATURE_SIZE  :: 8
MAX_ENTRIES         :: 65535
MAX_ICON_DIM        :: 256

@(private, rodata)
PNG_SIGNATURE := [PNG_SIGNATURE_SIZE]u8{0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a}

// image_destroy frees img's pixel buffer and resets it to the zero value.
image_destroy :: proc(img: ^Image) {
	if img == nil {
		return
	}
	if img.pixels != nil {
		delete(img.pixels, img.allocator)
	}
	img^ = {}
}

// rd_u16_le reads a little-endian u16 when the slice covers it.
@(private)
rd_u16_le :: proc(data: []u8, off: int) -> (u16, bool) {
	if off < 0 || off > len(data) - 2 {
		return 0, false
	}
	return u16(data[off]) | (u16(data[off + 1]) << 8), true
}

// rd_u32_le reads a little-endian u32 when the slice covers it.
@(private)
rd_u32_le :: proc(data: []u8, off: int) -> (u32, bool) {
	if off < 0 || off > len(data) - 4 {
		return 0, false
	}
	value := u32(data[off]) |
		(u32(data[off + 1]) << 8) |
		(u32(data[off + 2]) << 16) |
		(u32(data[off + 3]) << 24)
	return value, true
}

// wr_u16_le writes a little-endian u16 into a caller-bounds-checked buffer.
@(private)
wr_u16_le :: proc(dst: []u8, off: int, value: u16) {
	dst[off] = u8(value)
	dst[off + 1] = u8(value >> 8)
}

// wr_u32_le writes a little-endian u32 into a caller-bounds-checked buffer.
@(private)
wr_u32_le :: proc(dst: []u8, off: int, value: u32) {
	dst[off] = u8(value)
	dst[off + 1] = u8(value >> 8)
	dst[off + 2] = u8(value >> 16)
	dst[off + 3] = u8(value >> 24)
}

// is_png_payload reports whether payload begins with the PNG signature.
@(private)
is_png_payload :: proc(payload: []u8) -> bool {
	if len(payload) < PNG_SIGNATURE_SIZE {
		return false
	}
	for i in 0 ..< PNG_SIGNATURE_SIZE {
		if payload[i] != PNG_SIGNATURE[i] {
			return false
		}
	}
	return true
}

// map_alloc_error converts an allocator error into the package error.
@(private)
map_alloc_error :: proc(err: runtime.Allocator_Error) -> Error {
	if err != nil {
		return .Out_Of_Memory
	}
	return .None
}

// probe_entry parses one ICONDIRENTRY and validates its payload range.
// #no_bounds_check proof: probe verified 6 + count*16 <= len(data) and
// index < count, so off+16 is in range; payload slicing is guarded by the
// u64 range check below before conversion to int.
@(private)
probe_entry :: proc(data: []u8, index: int, kind: Kind) -> (Entry_Info, Error) #no_bounds_check {
	off := ICONDIR_SIZE + index * ICONDIRENTRY_SIZE
	w8 := data[off]
	h8 := data[off + 1]
	planes := u16(data[off + 4]) | (u16(data[off + 5]) << 8)
	bpp := u16(data[off + 6]) | (u16(data[off + 7]) << 8)
	size32 := u32(data[off + 8]) | (u32(data[off + 9]) << 8) |
		(u32(data[off + 10]) << 16) | (u32(data[off + 11]) << 24)
	offset32 := u32(data[off + 12]) | (u32(data[off + 13]) << 8) |
		(u32(data[off + 14]) << 16) | (u32(data[off + 15]) << 24)

	payload_offset := u64(offset32)
	payload_size := u64(size32)
	file_size := u64(len(data))
	if payload_offset > file_size || payload_offset + payload_size > file_size {
		return {}, .Out_Of_Bounds
	}
	if payload_size == 0 {
		return {}, .Corrupt_Payload
	}

	width := u32(w8)
	if width == 0 {
		width = 256
	}
	height := u32(h8)
	if height == 0 {
		height = 256
	}
	start := int(payload_offset)
	payload := data[start:start + int(payload_size)]
	payload_kind := Payload_Kind.Bmp
	if is_png_payload(payload) {
		payload_kind = .Png
	}
	_ = kind
	return Entry_Info{
		width               = width,
		height              = height,
		color_count         = data[off + 2],
		planes_or_hotspot_x = planes,
		bpp_or_hotspot_y    = bpp,
		payload_kind        = payload_kind,
		payload             = payload,
	}, .None
}

// probe validates an ICO/CUR directory with zero heap allocations,
// filling up to len(out_entries) descriptors and returning the count.
probe :: proc(data: []u8, out_entries: []Entry_Info) -> (kind: Kind, total_entries: int, err: Error) {
	if len(data) == 0 {
		return .Icon, 0, .Empty_Input
	}
	if len(data) < ICONDIR_SIZE {
		return .Icon, 0, .Invalid_Header
	}
	reserved, _ := rd_u16_le(data, 0)
	if reserved != 0 {
		return .Icon, 0, .Invalid_Header
	}
	raw_type, _ := rd_u16_le(data, 2)
	switch raw_type {
	case 1:
		kind = .Icon
	case 2:
		kind = .Cursor
	case:
		return .Icon, 0, .Unsupported_Format
	}
	count16, _ := rd_u16_le(data, 4)
	count := int(count16)
	if count == 0 {
		return kind, 0, .Invalid_Directory
	}
	dir_size := u64(ICONDIR_SIZE) + u64(count) * u64(ICONDIRENTRY_SIZE)
	if dir_size > u64(len(data)) {
		return kind, 0, .Invalid_Directory
	}
	fill := count
	if len(out_entries) < fill {
		fill = len(out_entries)
	}
	for i in 0 ..< count {
		info, entry_err := probe_entry(data, i, kind)
		if entry_err != .None {
			return kind, 0, entry_err
		}
		if i < fill {
			out_entries[i] = info
		}
	}
	return kind, count, .None
}

// list_entries probes data and allocates one flat slice of entry descriptors.
list_entries :: proc(data: []u8, allocator := context.allocator) -> (kind: Kind, entries: []Entry_Info, err: Error) {
	probed_kind, count, probe_err := probe(data, nil)
	if probe_err != .None {
		return probed_kind, nil, probe_err
	}
	allocated, alloc_err := make([]Entry_Info, count, allocator)
	if aerr := map_alloc_error(alloc_err); aerr != .None {
		return probed_kind, nil, aerr
	}
	_, _, fill_err := probe(data, allocated)
	if fill_err != .None {
		delete(allocated, allocator)
		return probed_kind, nil, fill_err
	}
	return probed_kind, allocated, .None
}

// select_best_index picks the smallest entry at least target_size wide/tall,
// preferring higher bpp on ties, or the largest entry when all are smaller.
select_best_index :: proc(entries: []Entry_Info, target_size: u32) -> int {
	if len(entries) == 0 {
		return -1
	}
	best_ge := -1
	best_ge_size: u32 = 0
	best_ge_bpp: u16 = 0
	best_any := -1
	best_any_size: u32 = 0
	best_any_bpp: u16 = 0
	for entry, i in entries {
		res := entry.width > entry.height ? entry.width : entry.height
		bpp := entry.bpp_or_hotspot_y
		if best_any < 0 || res > best_any_size || (res == best_any_size && bpp > best_any_bpp) {
			best_any = i
			best_any_size = res
			best_any_bpp = bpp
		}
		if res >= target_size {
			if best_ge < 0 || res < best_ge_size || (res == best_ge_size && bpp > best_ge_bpp) {
				best_ge = i
				best_ge_size = res
				best_ge_bpp = bpp
			}
		}
	}
	if best_ge >= 0 {
		return best_ge
	}
	return best_any
}
