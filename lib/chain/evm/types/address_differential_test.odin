package types

import "core:testing"

// check_address_parse compares the new address parsing and checksum
// validation against the old oracle for one input string.
@(private)
check_address_parse :: proc(t: ^testing.T, s: string) {
	a1, e1 := address_from_hex(s)
	a2, e2 := old_address_from_hex(s)
	testing.expect_value(t, e1, e2)
	testing.expect(t, a1 == a2)
	s1, se1 := address_from_hex_eip55(s)
	s2, se2 := old_address_from_hex_eip55(s)
	testing.expect_value(t, se1, se2)
	testing.expect(t, s1 == s2)
	_, se3 := old_address_from_hex_eip55(s)
	testing.expect_value(t, address_is_valid_checksum(s), se3 == .None)
}

@(test)
test_address_from_hex_every_byte_every_position :: proc(t: ^testing.T) {
	base: [40]u8
	for &b in base {
		b = '0'
	}
	for pos in 0 ..< 40 {
		for value in 0 ..< 256 {
			base[pos] = u8(value)
			check_address_parse(t, string(base[:]))
		}
		base[pos] = '0'
	}
}

@(test)
test_address_from_hex_all_lengths_with_prefix :: proc(t: ^testing.T) {
	digits: [50]u8
	for &b in digits {
		b = '0'
	}
	with_prefix: [52]u8
	with_prefix[0] = '0'
	with_prefix[1] = 'x'
	for n in 0 ..= 50 {
		check_address_parse(t, string(digits[:n]))
		with_prefix[1] = 'x'
		copy(with_prefix[2:][:n], digits[:n])
		check_address_parse(t, string(with_prefix[:2 + n]))
		with_prefix[1] = 'X'
		check_address_parse(t, string(with_prefix[:2 + n]))
	}
}

@(test)
test_address_random_differential :: proc(t: ^testing.T) {
	state := u64(0x51A7_5EED_0BAD_F00D)
	addr: Address
	for iter in 0 ..< 20000 {
		for i in 0 ..< 20 {
			addr[i] = u8(next_rand(&state))
		}
		lower: [40]u8
		old_hex_encode_buf(addr[:], lower[:])
		checksum: [40]u8
		old_checksum_hex(addr, &checksum)
		new_checksum: [40]u8
		address_checksum_hex(addr, &new_checksum)
		testing.expect(t, new_checksum == checksum)
		buf: [42]u8
		got_buf := address_to_checksum_buf(addr, &buf)
		testing.expect_value(t, len(got_buf), 42)
		testing.expect(t, got_buf[0] == '0' && got_buf[1] == 'x')
		testing.expect_value(t, got_buf[2:], string(checksum[:]))
		upper: [40]u8
		copy(upper[:], lower[:])
		for i in 0 ..< 40 {
			if upper[i] >= 'a' && upper[i] <= 'f' {
				upper[i] -= 32
			}
		}
		mixed: [40]u8
		copy(mixed[:], lower[:])
		for i in 0 ..< 40 {
			if mixed[i] >= 'a' && mixed[i] <= 'f' && next_rand(&state) & 1 == 1 {
				mixed[i] -= 32
			}
		}
		raw: [40]u8
		switch iter % 4 {
		case 0:
			raw = lower
		case 1:
			raw = upper
		case 2:
			raw = checksum
		case 3:
			raw = mixed
		}
		text: [42]u8
		n := 40
		if next_rand(&state) & 1 == 1 {
			text[0] = '0'
			text[1] = next_rand(&state) & 1 == 1 ? 'x' : 'X'
			copy(text[2:], raw[:])
			n = 42
		} else {
			copy(text[:], raw[:])
		}
		check_address_parse(t, string(text[:n]))
	}
}
