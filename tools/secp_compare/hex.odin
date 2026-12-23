package main

hex_nibble :: proc(n: u8) -> u8 {
	if n < 10 {
		return u8('0') + n
	}
	return u8('a') + (n - 10)
}

hex_encode :: proc(data: []u8, allocator := context.allocator) -> string {
	buf := make([]u8, len(data) * 2, allocator)
	for b, i in data {
		buf[i * 2] = hex_nibble(b >> 4)
		buf[i * 2 + 1] = hex_nibble(b & 0x0f)
	}
	return string(buf)
}

hex_digit :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

hex_decode :: proc(text: string, allocator := context.allocator) -> ([]u8, bool) {
	if len(text) % 2 != 0 {
		return nil, false
	}
	out := make([]u8, len(text) / 2, allocator)
	for i in 0 ..< len(out) {
		hi, ok_hi := hex_digit(text[i * 2])
		lo, ok_lo := hex_digit(text[i * 2 + 1])
		if !ok_hi || !ok_lo {
			delete(out, allocator)
			return nil, false
		}
		out[i] = (hi << 4) | lo
	}
	return out, true
}
