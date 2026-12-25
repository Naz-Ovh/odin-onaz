package bench_compare

import types "onaz:chain/evm/types"

@(private)
row_keccak :: proc(ctx: ^Ctx, which: int, mode: Row_Mode, iters: int) -> u64 {
	buf := ctx.keccak_inputs[which]
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			orig := buf[len(buf) - 1]
			buf[len(buf) - 1] = u8(i + 1)
			d := types.keccak256(buf)
			h = fnv_hash(h, d)
			buf[len(buf) - 1] = orig
		}
		return h
	}
	sink: u64 = 0
	last := len(buf) - 1
	for i in 0 ..< iters {
		buf[last] = u8(i)
		d := types.keccak256(buf)
		consume_hash(&sink, d)
	}
	return sink
}

row_keccak_32 :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_keccak(ctx, 0, mode, iters)
}

row_keccak_68 :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_keccak(ctx, 1, mode, iters)
}

row_keccak_4096 :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_keccak(ctx, 2, mode, iters)
}

@(private)
row_addr_parse :: proc(ctx: ^Ctx, checksummed: bool, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			s := ctx.addr_checksum_str[i] if checksummed else ctx.addr_lower_str[i]
			a, err := types.address_from_hex(s)
			assert(err == .None, "address parse fixture failed")
			h = fnv_addr(h, a)
		}
		return h
	}
	sink: u64 = 0
	pool := ctx.pool_checksum if checksummed else ctx.pool_lower
	for i in 0 ..< iters {
		idx := i % POOL_N
		a, err := types.address_from_hex(string(pool[idx][:]))
		if err == .None {
			sink ~= u64(a[0]) | (u64(a[19]) << 8) | (u64(a[10]) << 16)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_address_parse_lower :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_addr_parse(ctx, false, mode, iters)
}

row_address_parse_checksum :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_addr_parse(ctx, true, mode, iters)
}

row_address_checksum_write :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			a, err := types.address_from_hex(ctx.addr_lower_str[i])
			assert(err == .None, "checksum fixture failed")
			buf: [42]u8
			s := types.address_to_checksum_buf(a, &buf)
			assert(s == ctx.addr_checksum_str[i], "checksum fixture mismatch")
			h = fnv_str(h, s)
		}
		return h
	}
	sink: u64 = 0
	buf: [42]u8
	for i in 0 ..< iters {
		idx := i % POOL_N
		s := types.address_to_checksum_buf(ctx.pool_addr[idx], &buf)
		sink ~= u64(s[0]) | (u64(s[41]) << 8) | (u64(s[20]) << 16)
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_u256_dec_read :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			v, err := types.u256_from_dec(ctx.u256_dec_str[i])
			assert(err == .None, "decimal fixture failed")
			h = fnv_u256(h, v)
		}
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		v, err := types.u256_from_dec(ctx.u256_dec_str[i & 7])
		if err == .None {
			be := types.u256_to_be_bytes(v)
			sink ~= u64(be[0]) | (u64(be[31]) << 8) | (u64(be[15]) << 16)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_u256_hex_read :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			v, err := types.u256_from_quantity_hex(ctx.u256_hex_str[i])
			assert(err == .None, "hex fixture failed")
			h = fnv_u256(h, v)
		}
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		v, err := types.u256_from_quantity_hex(ctx.u256_hex_str[i & 7])
		if err == .None {
			be := types.u256_to_be_bytes(v)
			sink ~= u64(be[0]) | (u64(be[31]) << 8) | (u64(be[15]) << 16)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_u256_dec_write :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			buf: [80]u8
			s, err := types.u256_to_dec_buf(ctx.u256_dec_vals[i], buf[:])
			assert(err == .None, "decimal write failed")
			h = fnv_str(h, s)
		}
		return h
	}
	sink: u64 = 0
	buf: [80]u8
	for i in 0 ..< iters {
		s, err := types.u256_to_dec_buf(ctx.u256_dec_vals[i & 7], buf[:])
		if err == .None {
			sink ~= u64(s[0]) | (u64(s[len(s) - 1]) << 8) | (u64(len(s)) << 16)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_u256_hex_write :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			buf: [66]u8
			s, err := types.u256_to_quantity_hex_buf(ctx.u256_hex_vals[i], buf[:])
			assert(err == .None, "hex write failed")
			h = fnv_str(h, s)
		}
		return h
	}
	sink: u64 = 0
	buf: [66]u8
	for i in 0 ..< iters {
		s, err := types.u256_to_quantity_hex_buf(ctx.u256_hex_vals[i & 7], buf[:])
		if err == .None {
			sink ~= u64(s[0]) | (u64(s[len(s) - 1]) << 8) | (u64(len(s)) << 16)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}
