// H.264 bit reader (MSB-first, Exp-Golomb) and SPS parsing: the
// fields an MP4 sample entry needs from a sequence parameter set.

package mux

import "core:math/bits"


// Bits is an MSB-first bit reader with Exp-Golomb codes. Every read
// stops at the end of the buffer with Bitstream_Ended.
Bits :: struct {
	data: []byte,
	pos:  int,
}

bits_new :: proc(data: []byte) -> Bits {
	return Bits{data = data}
}

bits_bit :: proc(bits: ^Bits) -> (bit: u32, err: Error) {
	index := bits.pos / 8
	if index >= len(bits.data) {
		return 0, Mux_Error.Bitstream_Ended
	}
	value := (bits.data[index] >> uint(7 - bits.pos % 8)) & 1
	bits.pos += 1
	return u32(value), nil
}

bits_bits :: proc(bits: ^Bits, count: u32) -> (value: u32, err: Error) {
	result: u32 = 0
	for _ in 0 ..< int(count) {
		bit, berr := bits_bit(bits)
		if berr != nil {
			return 0, berr
		}
		result = (result << 1) | bit
	}
	return result, nil
}

bits_byte :: proc(bits: ^Bits) -> (value: u8, err: Error) {
	raw, berr := bits_bits(bits, 8)
	if berr != nil {
		return 0, berr
	}
	fitted := u8(raw)
	return fitted, nil
}

bits_ue :: proc(bits: ^Bits) -> (value: u32, err: Error) {
	zeros: u32 = 0
	for {
		bit, berr := bits_bit(bits)
		if berr != nil {
			return 0, berr
		}
		if bit != 0 {
			break
		}
		zeros += 1
		if zeros > 31 {
			return 0, Mux_Error.Bad_Exp_Golomb
		}
	}
	suffix, serr := bits_bits(bits, zeros)
	if serr != nil {
		return 0, serr
	}
	combined := ((u64(1) << uint(zeros)) - 1) + u64(suffix)
	fitted, ferr := fit_u32_from_u64(combined)
	if ferr != nil {
		return 0, ferr
	}
	return fitted, nil
}

bits_se :: proc(bits: ^Bits) -> (value: i32, err: Error) {
	unsigned, uerr := bits_ue(bits)
	if uerr != nil {
		return 0, uerr
	}
	v := i64(unsigned)
	result: i64 = 0
	if v % 2 == 1 {
		result = (v + 1) / 2
	} else {
		result = -(v / 2)
	}
	fitted, ferr := fit_i32_from_i64(result)
	if ferr != nil {
		return 0, ferr
	}
	return fitted, nil
}

fit_i32_from_i64 :: proc "contextless" (value: i64) -> (fitted: i32, err: Error) {
	if value < i64(min(i32)) || value > i64(max(i32)) {
		return 0, Mux_Error.Does_Not_Fit
	}
	return i32(value), nil
}

skip_bits_ue :: proc(bits: ^Bits) -> Error {
	_, err := bits_ue(bits)
	return err
}

skip_bits_bit :: proc(bits: ^Bits) -> Error {
	_, err := bits_bit(bits)
	return err
}

skip_bits_se :: proc(bits: ^Bits) -> Error {
	_, err := bits_se(bits)
	return err
}

checked_add_u32 :: proc "contextless" (a, b: u32) -> (sum: u32, ok: bool) {
	value, overflow := bits.overflowing_add(a, b)
	return value, !overflow
}

checked_mul_u32 :: proc "contextless" (a, b: u32) -> (product: u32, ok: bool) {
	value, overflow := bits.overflowing_mul(a, b)
	return value, !overflow
}

// Sar is a sample aspect ratio (num:den).
Sar :: struct {
	num: u32,
	den: u32,
}

// Sps holds the SPS fields an MP4 sample entry needs.
Sps :: struct {
	profile:        u8,
	compat:         u8,
	level:          u8,
	chroma_format:  u32,
	bit_depth_luma: u32,
	bit_depth_chroma: u32,
	width:          u32,
	height:         u32,
	// Sample aspect ratio from the VUI, (1, 1) when absent.
	sar: Sar,
}

// Table E-1 aspect ratios (aspect_ratio_idc 1..=16); index 0 unused.
SAR_TABLE :: [17]Sar{
	{0, 0},
	{1, 1},
	{12, 11},
	{10, 11},
	{16, 11},
	{40, 33},
	{24, 11},
	{20, 11},
	{32, 11},
	{80, 33},
	{18, 11},
	{15, 11},
	{64, 33},
	{160, 99},
	{4, 3},
	{3, 2},
	{2, 1},
}

sps_dimension :: proc(units: u32, scale: u32, unit: u32, crop_a: u32, crop_b: u32) -> (size: u32, ok: bool) {
	full, mul_ok1 := checked_mul_u32(units, scale)
	if !mul_ok1 {
		return 0, false
	}
	full_scaled, mul_ok2 := checked_mul_u32(full, 16)
	if !mul_ok2 {
		return 0, false
	}
	crop_sum, add_ok := checked_add_u32(crop_a, crop_b)
	if !add_ok {
		return 0, false
	}
	crop, mul_ok3 := checked_mul_u32(unit, crop_sum)
	if !mul_ok3 {
		return 0, false
	}
	if crop >= full_scaled {
		return 0, true
	}
	return full_scaled - crop, true
}

skip_scaling_lists :: proc(bits: ^Bits, chroma_format: u32) -> Error {
	lists := 8
	if chroma_format == 3 {
		lists = 12
	}
	for i in 0 ..< lists {
		present, perr := bits_bit(bits)
		if perr != nil {
			return perr
		}
		if present == 1 {
			list_size := 16
			if i >= 6 {
				list_size = 64
			}
			// i64: a broken delta_scale near i32 limits must not overflow.
			last: i64 = 8
			next_value: i64 = 8
			for _ in 0 ..< list_size {
				if next_value != 0 {
					delta, serr := bits_se(bits)
					if serr != nil {
						return serr
					}
					next_value = (last + i64(delta) + 256) % 256
				}
				if next_value != 0 {
					last = next_value
				}
			}
		}
	}
	return nil
}

read_sar :: proc(bits: ^Bits) -> Sar {
	// VUI is optional for us: a truncated VUI keeps the 1:1 default.
	sar := Sar{num = 1, den = 1}
	first, ferr1 := bits_bit(bits)
	if ferr1 != nil || first != 1 {
		return sar
	}
	second, ferr2 := bits_bit(bits)
	if ferr2 != nil || second != 1 {
		return sar
	}
	idc, ierr := bits_bits(bits, 8)
	if ierr != nil {
		return sar
	}
	if idc == 255 {
		w, werr := bits_bits(bits, 16)
		h, herr := bits_bits(bits, 16)
		if werr == nil && herr == nil && w > 0 && h > 0 {
			sar = Sar{num = w, den = h}
		}
		return sar
	}
	if idc >= 1 && int(idc) < len(SAR_TABLE) {
		table := SAR_TABLE
		sar = table[idc]
	}
	return sar
}

// parse_sps parses the SPS fields a sample entry needs. Truncated NALs
// and out-of-range values are errors, never overflows.
parse_sps :: proc(nal: []byte, allocator := context.allocator) -> (sps: Sps, err: Error) {
	if nal_type(nal) != NAL_SPS || len(nal) < 4 {
		return {}, Mux_Error.Bad_Sps
	}
	rbsp, uerr := unescape(nal[1:], allocator)
	if uerr != nil {
		return {}, uerr
	}
	defer delete(rbsp)
	reader := bits_new(rbsp[:])
	profile, e1 := bits_byte(&reader)
	if e1 != nil {
		return {}, e1
	}
	compat, e2 := bits_byte(&reader)
	if e2 != nil {
		return {}, e2
	}
	level, e3 := bits_byte(&reader)
	if e3 != nil {
		return {}, e3
	}
	if err = skip_bits_ue(&reader); err != nil {
		return {}, err
	}
	chroma_format: u32 = 1
	depth_luma: u32 = 8
	depth_chroma: u32 = 8
	high_profile := profile == 100 || profile == 110 || profile == 122 || profile == 244 || profile == 44 || profile == 83 || profile == 86 || profile == 118 || profile == 128 || profile == 138 || profile == 139 || profile == 134 || profile == 135
	if high_profile {
		chroma, e4 := bits_ue(&reader)
		if e4 != nil {
			return {}, e4
		}
		chroma_format = chroma
		if chroma_format == 3 {
			if err = skip_bits_bit(&reader); err != nil {
				return {}, err
			}
		}
		extra_luma, e5 := bits_ue(&reader)
		if e5 != nil {
			return {}, e5
		}
		depth_ok1 := false
		depth_luma, depth_ok1 = checked_add_u32(extra_luma, 8)
		if !depth_ok1 {
			return {}, Mux_Error.Bad_Sps
		}
		extra_chroma, e6 := bits_ue(&reader)
		if e6 != nil {
			return {}, e6
		}
		depth_ok2 := false
		depth_chroma, depth_ok2 = checked_add_u32(extra_chroma, 8)
		if !depth_ok2 {
			return {}, Mux_Error.Bad_Sps
		}
		if err = skip_bits_bit(&reader); err != nil {
			return {}, err
		}
		scaling_present, e7 := bits_bit(&reader)
		if e7 != nil {
			return {}, e7
		}
		if scaling_present == 1 {
			if err = skip_scaling_lists(&reader, chroma_format); err != nil {
				return {}, err
			}
		}
	}
	if err = skip_bits_ue(&reader); err != nil {
		return {}, err
	}
	pic_order_type, e8 := bits_ue(&reader)
	if e8 != nil {
		return {}, e8
	}
	if pic_order_type == 0 {
		if err = skip_bits_ue(&reader); err != nil {
			return {}, err
		}
	} else if pic_order_type == 1 {
		if err = skip_bits_bit(&reader); err != nil {
			return {}, err
		}
		if err = skip_bits_se(&reader); err != nil {
			return {}, err
		}
		if err = skip_bits_se(&reader); err != nil {
			return {}, err
		}
		offset_count, e9 := bits_ue(&reader)
		if e9 != nil {
			return {}, e9
		}
		for _ in 0 ..< int(offset_count) {
			if err = skip_bits_se(&reader); err != nil {
				return {}, err
			}
		}
	}
	if err = skip_bits_ue(&reader); err != nil {
		return {}, err
	}
	if err = skip_bits_bit(&reader); err != nil {
		return {}, err
	}
	width_minus1, e10 := bits_ue(&reader)
	if e10 != nil {
		return {}, e10
	}
	width_mbs, width_ok := checked_add_u32(width_minus1, 1)
	if !width_ok {
		return {}, Mux_Error.Bad_Sps
	}
	height_minus1, e11 := bits_ue(&reader)
	if e11 != nil {
		return {}, e11
	}
	height_units, height_ok := checked_add_u32(height_minus1, 1)
	if !height_ok {
		return {}, Mux_Error.Bad_Sps
	}
	frame_mbs_only, e12 := bits_bit(&reader)
	if e12 != nil {
		return {}, e12
	}
	if frame_mbs_only == 0 {
		if err = skip_bits_bit(&reader); err != nil {
			return {}, err
		}
	}
	if err = skip_bits_bit(&reader); err != nil {
		return {}, err
	}
	crop_l: u32 = 0
	crop_r: u32 = 0
	crop_t: u32 = 0
	crop_b: u32 = 0
	crop_present, e13 := bits_bit(&reader)
	if e13 != nil {
		return {}, e13
	}
	if crop_present == 1 {
		crop_l, err = bits_ue(&reader)
		if err != nil {
			return {}, err
		}
		crop_r, err = bits_ue(&reader)
		if err != nil {
			return {}, err
		}
		crop_t, err = bits_ue(&reader)
		if err != nil {
			return {}, err
		}
		crop_b, err = bits_ue(&reader)
		if err != nil {
			return {}, err
		}
	}
	sar := read_sar(&reader)
	two_minus_frame := u32(2) - frame_mbs_only
	unit_x: u32 = 2
	unit_y: u32 = two_minus_frame
	if chroma_format == 0 || chroma_format == 3 {
		unit_x = 1
		unit_y = two_minus_frame
	} else if chroma_format == 1 {
		unit_x = 2
		unit_y = 2 * two_minus_frame
	}
	width, size_ok1 := sps_dimension(width_mbs, 1, unit_x, crop_l, crop_r)
	if !size_ok1 {
		return {}, Mux_Error.Bad_Sps
	}
	height, size_ok2 := sps_dimension(height_units, two_minus_frame, unit_y, crop_t, crop_b)
	if !size_ok2 {
		return {}, Mux_Error.Bad_Sps
	}
	return Sps{
		profile = profile,
		compat = compat,
		level = level,
		chroma_format = chroma_format,
		bit_depth_luma = depth_luma,
		bit_depth_chroma = depth_chroma,
		width = width,
		height = height,
		sar = sar,
	}, nil
}
