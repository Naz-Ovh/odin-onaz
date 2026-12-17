// Zero-copy RIFF/WebP container demuxer and public entry points.
package webp

import "base:runtime"

@(private)
fourcc :: #force_inline proc "contextless" (a, b, c, d: u8) -> u32 {
	return u32(a) | (u32(b) << 8) | (u32(c) << 16) | (u32(d) << 24)
}

CC_RIFF :: u32(0x46464952) // "RIFF"
CC_WEBP :: u32(0x50424557) // "WEBP"
CC_VP8X :: u32(0x58385056) // "VP8X"
CC_VP8  :: u32(0x20385056) // "VP8 "
CC_VP8L :: u32(0x4C385056) // "VP8L"
CC_ALPH :: u32(0x48504C41) // "ALPH"
CC_ICCP :: u32(0x50434349) // "ICCP"
CC_EXIF :: u32(0x46495845) // "EXIF"
CC_XMP  :: u32(0x20504D58) // "XMP "
CC_ANIM :: u32(0x4D494E41) // "ANIM"
CC_ANMF :: u32(0x464D4E41) // "ANMF"

// Container is a non-owning view of the chunks required for still decode.
@(private)
Container :: struct {
	info:             Info,
	vp8x_flags:       u8,
	has_vp8x:         bool,
	has_alph:         bool,
	vp8:              []u8,
	vp8l:             []u8,
	alph:             []u8,
	vp8l_alpha_hint:  bool,
	has_anim_chunk:   bool,
	has_frame_chunk:  bool,
}

@(private, require_results)
read_le16 :: #force_inline proc "contextless" (b: []u8, off: int) -> u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8)
}

@(private, require_results)
read_le24 :: #force_inline proc "contextless" (b: []u8, off: int) -> u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8) | (u32(b[off + 2]) << 16)
}

@(private, require_results)
read_le32 :: #force_inline proc "contextless" (b: []u8, off: int) -> u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8) |
		(u32(b[off + 2]) << 16) | (u32(b[off + 3]) << 24)
}

// parse_vp8l_header reads the 1-byte signature and 32-bit size fields.
@(private, require_results)
parse_vp8l_header :: proc(p: []u8) -> (w, h: u32, alpha: bool, err: Error) {
	if len(p) < 5 {
		return 0, 0, false, .Corrupt_Bitstream
	}
	if p[0] != 0x2f {
		return 0, 0, false, .Corrupt_Bitstream
	}
	v := read_le32(p, 1)
	if ((v >> 29) & 7) != 0 {
		return 0, 0, false, .Corrupt_Bitstream
	}
	w = (v & 0x3fff) + 1
	h = ((v >> 14) & 0x3fff) + 1
	alpha = ((v >> 28) & 1) != 0
	return w, h, alpha, .None
}

// parse_vp8_header validates the key-frame header and extracts dimensions.
@(private, require_results)
parse_vp8_header :: proc(p: []u8) -> (w, h: u32, err: Error) {
	if len(p) < 10 {
		return 0, 0, .Corrupt_Bitstream
	}
	tag := u32(p[0]) | (u32(p[1]) << 8) | (u32(p[2]) << 16)
	if (tag & 1) != 0 {
		return 0, 0, .Unsupported_Feature
	}
	if ((tag >> 3) & 1) != 0 {
		return 0, 0, .Unsupported_Feature
	}
	if p[3] != 0x9d || p[4] != 0x01 || p[5] != 0x2a {
		return 0, 0, .Corrupt_Bitstream
	}
	w = read_le16(p, 6) & 0x3fff
	h = read_le16(p, 8) & 0x3fff
	if w == 0 || h == 0 {
		return 0, 0, .Invalid_Dimensions
	}
	return w, h, .None
}

// Parse_State accumulates container fields while scanning chunks.
@(private)
Parse_State :: struct {
	c:         Container,
	vp8w:      u32,
	vp8h:      u32,
	var_w:     u32,
	var_h:     u32,
	have_vp8x: bool,
}

// parse_one_chunk handles a single chunk payload with checked lengths done by
// the scanner; no allocation or copying occurs.
@(private, require_results)
parse_one_chunk :: proc(st: ^Parse_State, cc: u32, payload: []u8) -> Error {
	c := &st.c
	switch cc {
	case CC_VP8X:
		if len(payload) < 10 { return .Corrupt_Bitstream }
		c.has_vp8x = true
		c.vp8x_flags = payload[0]
		st.vp8w = read_le24(payload, 4) + 1
		st.vp8h = read_le24(payload, 7) + 1
		st.have_vp8x = true
		if u64(st.vp8w) * u64(st.vp8h) > 0xFFFFFFFF { return .Invalid_Dimensions }
	case CC_VP8L:
		if len(c.vp8l) != 0 { return .None }
		w, h, alpha, verr := parse_vp8l_header(payload)
		if verr != .None { return verr }
		c.vp8l = payload
		c.vp8l_alpha_hint = alpha
		st.var_w, st.var_h = w, h
	case CC_VP8:
		if len(c.vp8) != 0 { return .None }
		w, h, verr := parse_vp8_header(payload)
		if verr != .None { return verr }
		c.vp8 = payload
		st.var_w, st.var_h = w, h
	case CC_ALPH:
		if len(payload) < 1 { return .Corrupt_Bitstream }
		if !c.has_alph {
			c.alph = payload
			c.has_alph = true
		}
	case CC_ICCP:
		if c.info.iccp == nil { c.info.iccp = payload }
	case CC_EXIF:
		if c.info.exif == nil { c.info.exif = payload }
	case CC_XMP:
		if c.info.xmp == nil { c.info.xmp = payload }
	case CC_ANIM:
		c.has_anim_chunk = true
	case CC_ANMF:
		c.has_frame_chunk = true
	case:
		// Unknown chunks are ignored per the container specification.
	}
	return .None
}

// scan_riff_chunks walks the chunk table with checked slice arithmetic.
@(private, require_results)
scan_riff_chunks :: proc(data: []u8, end: int, st: ^Parse_State) -> Error {
	off := 12
	for off + 8 <= end {
		cc := read_le32(data, off)
		sz := u64(read_le32(data, off + 4))
		payload_start := off + 8
		if sz > u64(end - payload_start) { return .Invalid_Riff }
		plen := int(sz)
		payload := data[payload_start:payload_start + plen]
		if err := parse_one_chunk(st, cc, payload); err != .None { return err }
		next := payload_start + plen
		if (plen & 1) != 0 && next < end { next += 1 }
		off = next
	}
	if off != end && off + 1 != end { return .Invalid_Riff }
	return .None
}

// parse_container walks RIFF chunks once with checked slice arithmetic.
@(private, require_results)
parse_container :: proc(data: []u8) -> (c: Container, err: Error) {
	if len(data) == 0 { return {}, .Empty_Input }
	if len(data) < 12 { return {}, .Invalid_Riff }
	if read_le32(data, 0) != CC_RIFF || read_le32(data, 8) != CC_WEBP { return {}, .Invalid_Riff }
	riff_size := u64(read_le32(data, 4))
	declared_end := riff_size + 8
	if riff_size < 4 || declared_end > u64(len(data)) { return {}, .Invalid_Riff }
	st: Parse_State
	st.c.info.iccp = nil
	if serr := scan_riff_chunks(data, int(declared_end), &st); serr != .None { return {}, serr }
	c = st.c
	if c.has_vp8x {
		c.info.kind = .Extended
		c.info.width = st.vp8w
		c.info.height = st.vp8h
		c.info.has_animation = (c.vp8x_flags & 0x02) != 0
		c.info.has_alpha = (c.vp8x_flags & 0x10) != 0 || (len(c.vp8l) != 0 && c.vp8l_alpha_hint)
		if len(c.vp8) == 0 && len(c.vp8l) == 0 && !c.info.has_animation {
			return {}, .Unsupported_Format
		}
	} else if len(c.vp8l) != 0 {
		c.info.kind = .Lossless
		c.info.width = st.var_w
		c.info.height = st.var_h
		c.info.has_alpha = c.vp8l_alpha_hint
	} else if len(c.vp8) != 0 {
		c.info.kind = .Lossy
		c.info.width = st.var_w
		c.info.height = st.var_h
		c.info.has_alpha = c.has_alph
	} else {
		return {}, .Unsupported_Format
	}
	if st.have_vp8x && len(c.vp8) == 0 && len(c.vp8l) == 0 && !c.info.has_animation {
		return {}, .Unsupported_Format
	}
	if c.has_alph { c.info.has_alpha = true }
	return c, .None
}

// probe validates the container and extracts O(1) metadata without allocating.
@(require_results)
probe :: proc(data: []u8) -> (Info, Error) {
	c, err := parse_container(data)
	if err != .None {
		return {}, err
	}
	return c.info, .None
}

// decode_lossless_dispatch decodes a VP8L payload into a caller RGBA buffer.
@(private, require_results)
decode_lossless_dispatch :: proc(dst: []u8, payload: []u8, opts: Decode_Options, allocator: runtime.Allocator) -> (w, h: u32, alpha: bool, err: Error) {
	pw, ph, palpha, perr := parse_vp8l_header(payload)
	if perr != .None {
		return 0, 0, false, perr
	}
	byte_len, verr := validate_dimensions(pw, ph, opts)
	if verr != .None {
		return 0, 0, false, verr
	}
	if u64(len(dst)) < byte_len {
		return 0, 0, false, .Buffer_Too_Small
	}
	argb, derr := vp8l_decode_payload(payload, pw, ph, opts, allocator)
	if derr != .None {
		return 0, 0, false, derr
	}
	defer delete(argb, allocator)
	argb_slice_to_rgba(dst, argb)
	return pw, ph, palpha, .None
}

// decode_lossy_dispatch decodes a VP8 keyframe plus optional ALPH payload into
// a caller RGBA buffer.
@(private, require_results)
decode_lossy_dispatch :: proc(dst: []u8, vp8: []u8, alph: []u8, has_alph: bool, opts: Decode_Options, allocator: runtime.Allocator) -> (w, h: u32, alpha: bool, err: Error) {
	fw, fh, ferr := parse_vp8_header(vp8)
	if ferr != .None {
		return 0, 0, false, ferr
	}
	byte_len, verr := validate_dimensions(fw, fh, opts)
	if verr != .None {
		return 0, 0, false, verr
	}
	if u64(len(dst)) < byte_len {
		return 0, 0, false, .Buffer_Too_Small
	}
	alpha_plane: []u8
	defer if alpha_plane != nil { delete(alpha_plane, allocator) }
	if has_alph {
		a, aerr := decode_alpha_plane(alph, fw, fh, allocator)
		if aerr != .None {
			return 0, 0, false, aerr
		}
		alpha_plane = a
	}
	yuv, derr := vp8_decode_keyframe(vp8, opts, allocator)
	if derr != .None {
		return 0, 0, false, derr
	}
	defer vp8_yuv_destroy(&yuv)
	vp8_yuv_to_rgba(dst, &yuv, alpha_plane)
	return fw, fh, has_alph, .None
}

// decode_rgba_into_with_allocator is the shared decoder dispatch.
@(private, require_results)
decode_rgba_into_with_allocator :: proc(dst: []u8, data: []u8, opts: Decode_Options, allocator: runtime.Allocator) -> (Info, Error) {
	c, err := parse_container(data)
	if err != .None {
		return {}, err
	}
	if c.info.has_animation {
		return {}, .Unsupported_Feature
	}
	var_w, var_h: u32
	var_alpha: bool
	if len(c.vp8l) != 0 {
		var_w, var_h, var_alpha, err = decode_lossless_dispatch(dst, c.vp8l, opts, allocator)
	} else if len(c.vp8) != 0 {
		var_w, var_h, var_alpha, err = decode_lossy_dispatch(dst, c.vp8, c.alph, c.has_alph, opts, allocator)
	} else {
		return {}, .Unsupported_Format
	}
	if err != .None {
		return {}, err
	}
	info := c.info
	info.width = var_w
	info.height = var_h
	if info.kind == .Lossless {
		info.has_alpha = var_alpha
	}
	return info, .None
}

// decode_rgba_into writes packed RGBA8 directly into caller storage and reports
// the container metadata of the decoded still.
@(require_results)
decode_rgba_into :: proc(dst: []u8, data: []u8, opts := Decode_Options{}) -> (Info, Error) {
	return decode_rgba_into_with_allocator(dst, data, opts, context.allocator)
}

// decode_rgba decodes data into a newly allocated Image released by
// image_destroy.
@(require_results)
decode_rgba :: proc(data: []u8, opts := Decode_Options{}, allocator := context.allocator) -> (Image, Error) {
	c, err := parse_container(data)
	if err != .None {
		return {}, err
	}
	if c.info.has_animation {
		return {}, .Unsupported_Feature
	}
	var_w, var_h := c.info.width, c.info.height
	if len(c.vp8l) != 0 {
		pw, ph, _, perr := parse_vp8l_header(c.vp8l)
		if perr != .None {
			return {}, perr
		}
		var_w, var_h = pw, ph
	} else if len(c.vp8) != 0 {
		pw, ph, perr := parse_vp8_header(c.vp8)
		if perr != .None {
			return {}, perr
		}
		var_w, var_h = pw, ph
	} else {
		return {}, .Unsupported_Format
	}
	byte_len, verr := validate_dimensions(var_w, var_h, opts)
	if verr != .None {
		return {}, verr
	}
	pixels, merr := make([]u8, int(byte_len), allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	info, derr := decode_rgba_into_with_allocator(pixels, data, opts, allocator)
	if derr != .None {
		delete(pixels, allocator)
		return {}, derr
	}
	return Image{
		pixels = pixels,
		width = info.width,
		height = info.height,
		stride = info.width * 4,
		has_alpha = info.has_alpha,
		allocator = allocator,
	}, .None
}
