package main

// Deterministic splitmix64 generator for reproducible diff runs.

Random :: struct {
	state: u64,
}

rand_new :: proc(seed: u64) -> Random {
	return Random{state = seed}
}

rand_next :: proc(r: ^Random) -> u64 {
	r.state += 0x9e3779b97f4a7c15
	z := r.state
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

rand_bytes :: proc(r: ^Random, out: []u8) {
	i: int = 0
	for i < len(out) {
		v := rand_next(r)
		for j in 0 ..< 8 {
			if i >= len(out) {
				break
			}
			out[i] = u8(v >> uint(j * 8))
			i += 1
		}
	}
}

rand_scalar :: proc(r: ^Random) -> [32]u8 {
	out: [32]u8
	for {
		rand_bytes(r, out[:])
		if bytes_equal(out[:], CURVE_N[:]) || !bytes_less(out[:], CURVE_N[:]) {
			continue
		}
		nonzero := false
		for b in out {
			if b != 0 {
				nonzero = true
				break
			}
		}
		if nonzero {
			return out
		}
	}
}

rand_hash :: proc(r: ^Random) -> [32]u8 {
	out: [32]u8
	rand_bytes(r, out[:])
	return out
}

flip_bit :: proc(data: []u8, bit_index: int) {
	idx := bit_index % (len(data) * 8)
	data[idx / 8] ~= u8(1 << uint(idx % 8))
}
