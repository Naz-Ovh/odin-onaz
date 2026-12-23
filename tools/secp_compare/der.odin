package main

// Strict DER readers for ECDSA signatures and SPKI public keys.

@(private)
parse_der_length :: proc(data: []u8, offset: int) -> (length: int, next: int, ok: bool) {
	if offset >= len(data) {
		return 0, offset, false
	}
	first := data[offset]
	if first < 0x80 {
		return int(first), offset + 1, true
	}
	if first == 0x80 {
		return 0, offset, false
	}
	count := int(first & 0x7f)
	if count > 4 || count > len(data) - offset - 1 {
		return 0, offset, false
	}
	if data[offset + 1] == 0 {
		return 0, offset, false
	}
	value: u64 = 0
	for i in 0 ..< count {
		value = (value << 8) | u64(data[offset + 1 + i])
	}
	if value < 128 {
		return 0, offset, false
	}
	return int(value), offset + 1 + count, true
}

@(private)
parse_der_tlv :: proc(data: []u8, offset: int, tag: u8) -> (content: []u8, next: int, ok: bool) {
	if offset >= len(data) || data[offset] != tag {
		return nil, offset, false
	}
	length, start, len_ok := parse_der_length(data, offset + 1)
	if !len_ok || start > len(data) || length > len(data) - start {
		return nil, offset, false
	}
	return data[start:start + length], start + length, true
}

@(private)
parse_der_integer :: proc(data: []u8, offset: int) -> (value: [32]u8, next: int, ok: bool) {
	body, after, tlv_ok := parse_der_tlv(data, offset, 0x02)
	if !tlv_ok || len(body) == 0 {
		return {}, offset, false
	}
	if (body[0] & 0x80) != 0 {
		return {}, offset, false
	}
	if len(body) > 1 && body[0] == 0 && (body[1] & 0x80) == 0 {
		return {}, offset, false
	}
	if len(body) > 1 && body[0] == 0 {
		body = body[1:]
	}
	if len(body) > 32 {
		return {}, offset, false
	}
	copy(value[32 - len(body):], body)
	return value, after, true
}

parse_der_signature :: proc(data: []u8) -> (sig: Signature, ok: bool) {
	seq, end, seq_ok := parse_der_tlv(data, 0, 0x30)
	if !seq_ok || end != len(data) {
		return {}, false
	}
	r, after_r, r_ok := parse_der_integer(seq, 0)
	if !r_ok {
		return {}, false
	}
	s, after_s, s_ok := parse_der_integer(seq, after_r)
	if !s_ok || after_s != len(seq) {
		return {}, false
	}
	out: Signature
	copy(out[:32], r[:])
	copy(out[32:], s[:])
	return out, true
}

parse_spki_point :: proc(data: []u8) -> (point: []u8, ok: bool) {
	seq, end, seq_ok := parse_der_tlv(data, 0, 0x30)
	if !seq_ok || end != len(data) {
		return nil, false
	}
	algorithm, after_alg, alg_ok := parse_der_tlv(seq, 0, 0x30)
	if !alg_ok || !bytes_equal(algorithm, SPKI_ALGORITHM[:]) {
		return nil, false
	}
	bits, after_bits, bits_ok := parse_der_tlv(seq, after_alg, 0x03)
	if !bits_ok || after_bits != len(seq) || len(bits) < 2 || bits[0] != 0 {
		return nil, false
	}
	return bits[1:], true
}
