package sui_core

import "core:mem"

// Bech32 (BIP-173, checksum constant 1) for Sui `suiprivkey1...` strings.
// This is the classic Bech32 encoding used by @mysten/sui via @scure/base
// `bech32`, not Bech32m. Kept package-private and allocation-explicit so the
// keypair code can wipe decoded payloads on every exit path.

@(private = "package")
BECH32_CHARSET :: "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

@(private = "package")
BECH32_GEN := [5]u32{0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3}

@(private = "package")
BECH32_MAX_LENGTH :: 90

@(private = "package")
Bech32_Decoded :: struct {
	hrp:  string,
	data: []u8,
}

@(private = "package")
bech32_decoded_destroy :: proc(d: ^Bech32_Decoded, allocator := context.allocator) {
	if d == nil {
		return
	}
	delete(d.hrp, allocator)
	delete(d.data, allocator)
	d^ = {}
}

@(private = "package", require_results)
bech32_polymod_step :: proc "contextless" (pre: u32, value: u8) -> u32 {
	top := pre >> 25
	chk := ((pre & 0x1ffffff) << 5) | u32(value)
	for i in 0 ..< 5 {
		if (top >> uint(i)) & 1 != 0 {
			chk ~= BECH32_GEN[i]
		}
	}
	return chk
}

@(private = "package", require_results)
bech32_hrp_polymod :: proc "contextless" (hrp: string, chk: u32) -> u32 {
	c := chk
	for i in 0 ..< len(hrp) {
		c = bech32_polymod_step(c, hrp[i] >> 5)
	}
	c = bech32_polymod_step(c, 0)
	for i in 0 ..< len(hrp) {
		c = bech32_polymod_step(c, hrp[i] & 0x1f)
	}
	return c
}

@(private = "package", require_results)
bech32_lower_char :: proc "contextless" (c: u8) -> (out: u8, upper: bool) {
	if c >= 'A' && c <= 'Z' {
		return c - 'A' + 'a', true
	}
	return c, false
}

@(private = "package", require_results)
bech32_charset_value :: proc "contextless" (c: u8) -> (value: u8, ok: bool) {
	low, _ := bech32_lower_char(c)
	charset := BECH32_CHARSET
	for i in 0 ..< len(charset) {
		if charset[i] == low {
			return u8(i), true
		}
	}
	return 0, false
}

@(private = "package", require_results)
bech32_verify_checksum :: proc "contextless" (s: string, hrp_len, data_len: int, words: []u8) -> bool {
	chk := u32(1)
	for i in 0 ..< hrp_len {
		c, _ := bech32_lower_char(s[i])
		chk = bech32_polymod_step(chk, c >> 5)
	}
	chk = bech32_polymod_step(chk, 0)
	for i in 0 ..< hrp_len {
		c, _ := bech32_lower_char(s[i])
		chk = bech32_polymod_step(chk, c & 0x1f)
	}
	for i in 0 ..< data_len {
		chk = bech32_polymod_step(chk, words[i])
	}
	return chk == 1
}

@(private = "package", require_results)
bech32_convert_5_to_8 :: proc "contextless" (words: []u8, out: []u8) -> (n: int, err: Error) {
	acc: u32 = 0
	bits := 0
	for word in words {
		acc = (acc << 5) | u32(word)
		bits += 5
		for bits >= 8 {
			bits -= 8
			out[n] = u8((acc >> uint(bits)) & 0xff)
			n += 1
		}
		if bits > 0 {
			acc &= (u32(1) << uint(bits)) - 1
		} else {
			acc = 0
		}
	}
	if bits >= 5 {
		return 0, .Invalid_Bech32_Padding
	}
	if bits > 0 && ((acc << uint(8 - bits)) & 0xff) != 0 {
		return 0, .Invalid_Bech32_Padding
	}
	return n, .None
}

// bech32_decode decodes a BIP-173 string, enforcing ASCII 33..126 without
// mixed case, length <= 90, HRP 1..83, at least 6 checksum words, the
// Bech32 checksum, and strict 5-to-8 bit padding. Returned strings/slices
// are allocated with allocator; release them with bech32_decoded_destroy.
@(private = "package", require_results)
bech32_decode :: proc(s: string, allocator := context.allocator) -> (Bech32_Decoded, Error) {
	if len(s) < 8 || len(s) > BECH32_MAX_LENGTH {
		return {}, .Invalid_Bech32_Length
	}
	has_lower := false
	has_upper := false
	for i in 0 ..< len(s) {
		c := s[i]
		if c < 33 || c > 126 {
			return {}, .Invalid_Bech32_Character
		}
		if c >= 'a' && c <= 'z' {
			has_lower = true
		} else if c >= 'A' && c <= 'Z' {
			has_upper = true
		}
	}
	if has_lower && has_upper {
		return {}, .Invalid_Bech32_Mixed_Case
	}
	sep := -1
	for i := len(s) - 1; i >= 0; i -= 1 {
		if s[i] == '1' {
			sep = i
			break
		}
	}
	if sep < 1 || sep > 83 || len(s) - sep - 1 < 6 {
		return {}, .Invalid_Bech32_Length
	}
	hrp_len := sep
	data_len := len(s) - sep - 1
	words: [BECH32_MAX_LENGTH]u8
	for i in 0 ..< data_len {
		v, ok := bech32_charset_value(s[sep + 1 + i])
		if !ok {
			return {}, .Invalid_Bech32_Character
		}
		words[i] = v
	}
	if !bech32_verify_checksum(s, hrp_len, data_len, words[:data_len]) {
		return {}, .Invalid_Bech32_Checksum
	}
	payload_words := data_len - 6
	// out_buf (and words) hold decoded key material; wipe both on
	// every exit path once conversion has consumed them.
	defer mem.zero_explicit(raw_data(&words), size_of(words))
	out_buf: [BECH32_MAX_LENGTH]u8
	defer mem.zero_explicit(raw_data(&out_buf), size_of(out_buf))
	n, conv_err := bech32_convert_5_to_8(words[:payload_words], out_buf[:])
	if conv_err != .None {
		return {}, conv_err
	}

	hrp_buf: [83]u8
	for i in 0 ..< hrp_len {
		c, _ := bech32_lower_char(s[i])
		hrp_buf[i] = c
	}
	hrp_out, herr := make([]u8, hrp_len, allocator)
	if herr != nil {
		return {}, .Alloc_Failed
	}
	copy(hrp_out, hrp_buf[:hrp_len])
	data_out: []u8
	if n > 0 {
		allocated, aerr := make([]u8, n, allocator)
		if aerr != nil {
			delete(hrp_out, allocator)
			return {}, .Alloc_Failed
		}
		copy(allocated, out_buf[:n])
		data_out = allocated
	}
	return Bech32_Decoded{hrp = string(hrp_out), data = data_out}, .None
}

// bech32_encode encodes hrp and data with the BIP-173 Bech32 checksum.
// hrp must be lowercase ASCII 33..126, 1..83 characters; total length is
// capped at 90. The returned string is caller-owned (delete with allocator).
@(private = "package", require_results)
bech32_encode :: proc(hrp: string, data: []u8, allocator := context.allocator) -> (string, Error) {
	if len(hrp) < 1 || len(hrp) > 83 {
		return "", .Invalid_Bech32_Length
	}
	for i in 0 ..< len(hrp) {
		c := hrp[i]
		if c < 33 || c > 126 || (c >= 'A' && c <= 'Z') {
			return "", .Invalid_Bech32
		}
	}
	words_needed := (len(data) * 8 + 4) / 5
	total_len := len(hrp) + 1 + words_needed + 6
	if total_len > BECH32_MAX_LENGTH {
		return "", .Invalid_Bech32_Length
	}
	words: [BECH32_MAX_LENGTH]u8
	acc: u32 = 0
	bits := 0
	word_count := 0
	for i in 0 ..< len(data) {
		acc = (acc << 8) | u32(data[i])
		bits += 8
		for bits >= 5 {
			bits -= 5
			words[word_count] = u8((acc >> uint(bits)) & 0x1f)
			word_count += 1
		}
		if bits > 0 {
			acc &= (u32(1) << uint(bits)) - 1
		} else {
			acc = 0
		}
	}
	if bits > 0 {
		words[word_count] = u8((acc << uint(5 - bits)) & 0x1f)
		word_count += 1
	}
	if word_count != words_needed {
		return "", .Invalid_Bech32
	}
	chk := u32(1)
	chk = bech32_hrp_polymod(hrp, chk)
	for i in 0 ..< word_count {
		chk = bech32_polymod_step(chk, words[i])
	}
	for _ in 0 ..< 6 {
		chk = bech32_polymod_step(chk, 0)
	}
	chk ~= 1

	out_len := len(hrp) + 1 + word_count + 6
	out, aerr := make([]u8, out_len, allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	charset := BECH32_CHARSET
	copy(out[:len(hrp)], transmute([]u8)hrp)
	out[len(hrp)] = '1'
	for i in 0 ..< word_count {
		out[len(hrp) + 1 + i] = charset[words[i]]
	}
	for i in 0 ..< 6 {
		v := u8((chk >> uint(5 * (5 - i))) & 0x1f)
		out[len(hrp) + 1 + word_count + i] = charset[v]
	}
	return string(out), .None
}
