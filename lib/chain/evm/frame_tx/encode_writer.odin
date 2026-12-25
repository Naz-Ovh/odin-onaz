package evm_frame_tx

import "base:intrinsics"
import "core:encoding/endian"
import "core:math/bits"
import types "onaz:chain/evm/types"

// Zero-allocation RLP writer and checked length helpers for frame
// transactions. The checked length pass computes the exact output size; the
// write pass trusts that size and has no error plumbing. Every
// #no_bounds_check below relies on the same invariant as lib/chain/evm/tx:
// layout.total is the exact sum of written fields and pos never passes it.

@(private)
Writer :: struct {
	buf: []u8,
	pos: int,
}

@(private, require_results)
u64_byte_len :: #force_inline proc(v: u64) -> int {
	if v == 0 {
		return 0
	}
	return (64 - int(bits.count_leading_zeros(v)) + 7) >> 3
}

@(private, require_results)
u256_byte_len :: #force_inline proc(v: types.U256) -> int {
	for li := 3; li >= 0; li -= 1 {
		limb := v.limbs[li]
		if limb != 0 {
			return li * 8 + ((64 - int(bits.count_leading_zeros(limb)) + 7) >> 3)
		}
	}
	return 0
}

@(private, require_results)
int_enc_len :: #force_inline proc(n: int, single: u8) -> int {
	if n == 0 {
		return 1
	}
	if n == 1 && single < 0x80 {
		return 1
	}
	return 1 + n
}

@(private, require_results)
u64_enc_len :: #force_inline proc(v: u64) -> int {
	return int_enc_len(u64_byte_len(v), u8(v))
}

@(private, require_results)
u256_enc_len :: #force_inline proc(v: types.U256) -> int {
	return int_enc_len(u256_byte_len(v), u8(v.limbs[0]))
}

@(private, require_results)
header_byte_len :: #force_inline proc(payload_len: int) -> int {
	if payload_len < 56 {
		return 1
	}
	v := u64(payload_len)
	ll := 1
	for v > 0xff {
		v >>= 8
		ll += 1
	}
	return 1 + ll
}

@(private, require_results)
add_len :: #force_inline proc(a, b: int) -> (int, Error) {
	if a < 0 || b < 0 || a > max(int) - b {
		return 0, .Overflow
	}
	return a + b, .None
}

@(private, require_results)
checked_list_len :: #force_inline proc(payload_len: int) -> (int, Error) {
	if payload_len < 0 {
		return 0, .Overflow
	}
	return add_len(payload_len, header_byte_len(payload_len))
}

@(private, require_results)
checked_bytes_len :: #force_inline proc(data: []u8) -> (int, Error) {
	if len(data) == 1 && data[0] < 0x80 {
		return 1, .None
	}
	return add_len(len(data), header_byte_len(len(data)))
}

@(private, require_results)
checked_raw_bytes_len :: #force_inline proc(n: int) -> (int, Error) {
	if n < 0 {
		return 0, .Overflow
	}
	return add_len(n, header_byte_len(n))
}

@(private, require_results)
len_accum :: #force_inline proc(sum: ^int, field_len: int) -> Error {
	if sum^ < 0 || field_len < 0 || sum^ > max(int) - field_len {
		return .Overflow
	}
	sum^ += field_len
	return .None
}

// --- Unchecked writer operations ---

@(private)
w_byte :: #force_inline proc(w: ^Writer, b: u8) #no_bounds_check {
	w.buf[w.pos] = b
	w.pos += 1
}

@(private)
w_header :: #force_inline proc(w: ^Writer, is_list: bool, payload_len: int) #no_bounds_check {
	base: u8 = 0xc0 if is_list else 0x80
	if payload_len < 56 {
		w.buf[w.pos] = base + u8(payload_len)
		w.pos += 1
		return
	}
	v := u64(payload_len)
	ll := 1
	for v > 0xff {
		v >>= 8
		ll += 1
	}
	w.buf[w.pos] = base + 0x37 + u8(ll)
	for i in 0 ..< ll {
		w.buf[w.pos + 1 + i] = u8(u64(payload_len) >> uint((ll - 1 - i) * 8))
	}
	w.pos += 1 + ll
}

@(private)
w_bytes_raw :: #force_inline proc(w: ^Writer, data: []u8) #no_bounds_check {
	if len(data) == 0 {
		return
	}
	copy(w.buf[w.pos:], data)
	w.pos += len(data)
}

@(private)
w_rlp_bytes :: #force_inline proc(w: ^Writer, data: []u8) #no_bounds_check {
	if len(data) == 1 && data[0] < 0x80 {
		w.buf[w.pos] = data[0]
		w.pos += 1
		return
	}
	w_header(w, false, len(data))
	w_bytes_raw(w, data)
}

@(private)
w_u64 :: #force_inline proc(w: ^Writer, v: u64) #no_bounds_check {
	if v == 0 {
		w_byte(w, 0x80)
		return
	}
	if v < 0x80 {
		w_byte(w, u8(v))
		return
	}
	n := u64_byte_len(v)
	w_byte(w, 0x80 + u8(n))
	switch n {
	case 1:
		w.buf[w.pos] = u8(v)
		w.pos += 1
	case 2:
		endian.unchecked_put_u16be(w.buf[w.pos:], u16(v))
		w.pos += 2
	case 4:
		endian.unchecked_put_u32be(w.buf[w.pos:], u32(v))
		w.pos += 4
	case 8:
		endian.unchecked_put_u64be(w.buf[w.pos:], v)
		w.pos += 8
	case:
		for i in 0 ..< n {
			w.buf[w.pos + i] = u8(v >> uint((n - 1 - i) * 8))
		}
		w.pos += n
	}
}

@(private)
w_u8 :: #force_inline proc(w: ^Writer, v: u8) #no_bounds_check {
	if v == 0 {
		w_byte(w, 0x80)
		return
	}
	if v < 0x80 {
		w_byte(w, v)
		return
	}
	w_byte(w, 0x81)
	w_byte(w, v)
}

// #no_bounds_check proof: n <= 32 validated payload bytes at pos; n <= 8
// uses exact-size stores or a loop bounded by n, and for n > 8 the top
// partial store needs 8 bytes at pos only when rem != 0, while each full
// limb store sits at n - (k+1)*8 within [0, n-8].
@(private)
w_u256_n :: #force_inline proc(w: ^Writer, v: types.U256, n: int) #no_bounds_check {
	if n == 0 {
		w_byte(w, 0x80)
		return
	}
	if n == 1 && u8(v.limbs[0]) < 0x80 {
		w_byte(w, u8(v.limbs[0]))
		return
	}
	w_byte(w, 0x80 + u8(n))
	if n <= 8 {
		v0 := v.limbs[0]
		switch n {
		case 1:
			w.buf[w.pos] = u8(v0)
			w.pos += 1
		case 2:
			endian.unchecked_put_u16be(w.buf[w.pos:], u16(v0))
			w.pos += 2
		case 4:
			endian.unchecked_put_u32be(w.buf[w.pos:], u32(v0))
			w.pos += 4
		case 8:
			endian.unchecked_put_u64be(w.buf[w.pos:], v0)
			w.pos += 8
		case:
			for i in 0 ..< n {
				w.buf[w.pos + i] = u8(v0 >> uint((n - 1 - i) * 8))
			}
			w.pos += n
		}
		return
	}
	full := n / 8
	rem := n % 8
	if rem != 0 {
		top := v.limbs[full]
		endian.unchecked_put_u64be(w.buf[w.pos:], top << uint((8 - rem) * 8))
	}
	for k in 0 ..< full {
		off := n - (k + 1) * 8
		endian.unchecked_put_u64be(w.buf[w.pos + off:], v.limbs[k])
	}
	w.pos += n
}

@(private)
w_u256 :: #force_inline proc(w: ^Writer, v: types.U256) #no_bounds_check {
	w_u256_n(w, v, u256_byte_len(v))
}
