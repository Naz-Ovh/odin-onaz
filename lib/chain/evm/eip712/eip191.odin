package eip712

import types "onaz:chain/evm/types"

// EIP-191 hashing: personal_sign and the validator-data form. Both
// procs are zero-allocation and hash with types.keccak256_multi over
// stack buffers / caller slices only.

// write_dec_len writes the decimal form of n (n >= 0) into buf and
// returns the used prefix. buf must hold at least 20 bytes.
write_dec_len :: proc(buf: []u8, n: int) -> []u8 {
	if n == 0 {
		buf[0] = '0'
		return buf[:1]
	}
	tmp: [20]u8
	count := 0
	v := u64(n)
	for v > 0 {
		tmp[count] = u8('0' + v % 10)
		v /= 10
		count += 1
	}
	for i in 0 ..< count {
		buf[i] = tmp[count - 1 - i]
	}
	return buf[:count]
}

// personal_sign_hash returns keccak256(0x19 || "Ethereum Signed
// Message:\n" || dec_len(message) || message) as in EIP-191. The
// decimal length is the byte length of message; the prefix and the
// decimal form live in stack buffers, so nothing is allocated.
personal_sign_hash :: proc(message: []u8) -> types.Hash {
	// NOTE: "\x19E" would be one hex escape in Odin, so the 0x19 byte
	// is its own multi part.
	sig_byte := "\x19"
	rest := "Ethereum Signed Message:\n"
	len_buf: [20]u8
	len_part := write_dec_len(len_buf[:], len(message))
	return types.keccak256_multi(transmute([]u8)sig_byte, transmute([]u8)rest, len_part, message)
}

// eip191_validator_hash returns keccak256(0x19 || 0x00 || validator
// || data), the EIP-191 validator-data hashing form. Zero allocation.
eip191_validator_hash :: proc(validator: types.Address, data: []u8) -> types.Hash {
	prefix := [2]u8{0x19, 0x00}
	addr := validator
	return types.keccak256_multi(prefix[:], addr[:], data)
}