package tx

import "base:intrinsics"
import "core:encoding/endian"
import "core:math/bits"
import types "onaz:chain/evm/types"

// Zero-allocation RLP writer and checked length helpers for transaction
// serialization. The length pass validates and computes the exact output
// size; the write pass fills an already-sized slice without allocating.
// Writer methods trust that exact size, so every #no_bounds_check below
// relies on: layout.total equals the sum of the field encodings written,
// callers slice the destination to layout.total, and pos only advances by
// those validated field sizes (never past layout.total).

@(private)
Tx_Writer :: struct {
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

// int_enc_len is the RLP encoded length of an integer whose minimal
// big-endian payload has n bytes and low byte single.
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

// header_byte_len returns the canonical prefix length for payload_len >= 0.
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
		return 0, .Invalid_Rlp
	}
	return a + b, .None
}

@(private, require_results)
checked_list_len :: #force_inline proc(payload_len: int) -> (int, Error) {
	if payload_len < 0 {
		return 0, .Invalid_Rlp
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
len_accum :: #force_inline proc(sum: ^int, field_len: int) -> Error {
	if sum^ < 0 || field_len < 0 || sum^ > max(int) - field_len {
		return .Invalid_Rlp
	}
	sum^ += field_len
	return .None
}

@(private, require_results)
access_item_payload_len :: proc(item: Access_List_Item) -> (out: int, err_: Error) {
	// Each storage key is a 32-byte Hash, which always encodes as 33 bytes.
	nkeys := len(item.storage_keys)
	if nkeys > max(int) / 33 {
		return 0, .Invalid_Rlp
	}
	payload := 21
	keys_payload := nkeys * 33
	keys_len := checked_list_len(keys_payload) or_return
	len_accum(&payload, keys_len) or_return
	return payload, .None
}

@(private, require_results)
access_list_payload_len :: proc(items: []Access_List_Item) -> (out: int, err_: Error) {
	payload := 0
	for item in items {
		item_payload := access_item_payload_len(item) or_return
		item_len := checked_list_len(item_payload) or_return
		len_accum(&payload, item_len) or_return
	}
	return payload, .None
}

@(private, require_results)
auth_item_payload_len :: proc(sa: Signed_Authorization) -> (out: int, err_: Error) {
	if sa.signature.y_parity > 1 {
		return 0, .Invalid_V
	}
	payload := u256_enc_len(sa.auth.chain_id) + 21 + u64_enc_len(sa.auth.nonce) +
		int_enc_len(u64_byte_len(u64(sa.signature.y_parity)), sa.signature.y_parity) +
		u256_enc_len(sa.signature.r) + u256_enc_len(sa.signature.s)
	return payload, .None
}

@(private, require_results)
auth_list_payload_len :: proc(items: []Signed_Authorization) -> (out: int, err_: Error) {
	payload := 0
	for sa in items {
		item_payload := auth_item_payload_len(sa) or_return
		item_len := checked_list_len(item_payload) or_return
		len_accum(&payload, item_len) or_return
	}
	return payload, .None
}

// --- Unchecked writer operations (pos invariants above) ---

// #no_bounds_check proof: one byte written at pos, which stays <= len(buf)
// by the layout.total invariant; callers never write past layout.total.
@(private)
w_byte :: #force_inline proc(w: ^Tx_Writer, b: u8) #no_bounds_check {
	w.buf[w.pos] = b
	w.pos += 1
}

// #no_bounds_check proof: header length is 1 for payload_len < 56 and
// 1 + ll otherwise; layout validation bounded pos + that prefix by total.
@(private)
w_header :: #force_inline proc(w: ^Tx_Writer, is_list: bool, payload_len: int) #no_bounds_check {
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

// #no_bounds_check proof: copy writes len(data) bytes at pos; the length
// pass added exactly that encoded payload length to layout.total.
@(private)
w_bytes_raw :: #force_inline proc(w: ^Tx_Writer, data: []u8) #no_bounds_check {
	if len(data) == 0 {
		return
	}
	copy(w.buf[w.pos:], data)
	w.pos += len(data)
}

// #no_bounds_check proof: delegates to w_header/w_bytes_raw with the same
// exact-size invariant; a single byte below 0x80 writes one byte at pos.
@(private)
w_rlp_bytes :: #force_inline proc(w: ^Tx_Writer, data: []u8) #no_bounds_check {
	if len(data) == 1 && data[0] < 0x80 {
		w.buf[w.pos] = data[0]
		w.pos += 1
		return
	}
	w_header(w, false, len(data))
	w_bytes_raw(w, data)
}

// #no_bounds_check proof: integer payloads are at most 32 bytes, so their
// string header is one byte and all stores stay in the validated payload.
@(private)
w_u64 :: #force_inline proc(w: ^Tx_Writer, v: u64) #no_bounds_check {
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

// #no_bounds_check proof: parity is a single byte; same invariant as w_u64.
@(private)
w_u8 :: #force_inline proc(w: ^Tx_Writer, v: u8) #no_bounds_check {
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

// w_u256_n writes an integer with n precomputed payload bytes. For n >= 8
// the top partial limb is one unaligned 8-byte big-endian store at the
// payload start (later full-limb stores overwrite its zero tail), then each
// full limb is one unaligned 8-byte store.
// #no_bounds_check proof: payload occupies n <= 32 validated bytes at pos;
// the top store needs 8 bytes and only runs when n >= 8, each full-limb
// offset is within [0, n - 8], and n <= 8 uses exact-size stores or a loop
// bounded by n.
@(private)
w_u256_n :: #force_inline proc(w: ^Tx_Writer, v: types.U256, n: int) #no_bounds_check {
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

// #no_bounds_check proof: computes n from the value and delegates to
// w_u256_n, whose proof covers the same n-byte payload.
@(private)
w_u256 :: #force_inline proc(w: ^Tx_Writer, v: types.U256) #no_bounds_check {
	w_u256_n(w, v, u256_byte_len(v))
}

@(private)
w_access_list :: proc(w: ^Tx_Writer, items: []Access_List_Item) {
	if len(items) == 0 {
		w_byte(w, 0xc0)
		return
	}
	payload, err := access_list_payload_len(items)
	if err != .None {
		return
	}
	w_header(w, true, payload)
	for item in items {
		item_payload, ierr := access_item_payload_len(item)
		if ierr != .None {
			return
		}
		w_header(w, true, item_payload)
		a := item.address
		w_rlp_bytes(w, a[:])
		keys_payload := len(item.storage_keys) * 33
		w_header(w, true, keys_payload)
		for key in item.storage_keys {
			k := key
			w_rlp_bytes(w, k[:])
		}
	}
}

@(private)
w_auth_list :: proc(w: ^Tx_Writer, items: []Signed_Authorization) {
	if len(items) == 0 {
		w_byte(w, 0xc0)
		return
	}
	payload, err := auth_list_payload_len(items)
	if err != .None {
		return
	}
	w_header(w, true, payload)
	for sa in items {
		item_payload, ierr := auth_item_payload_len(sa)
		if ierr != .None {
			return
		}
		w_header(w, true, item_payload)
		w_u256(w, sa.auth.chain_id)
		a := sa.auth.address
		w_rlp_bytes(w, a[:])
		w_u64(w, sa.auth.nonce)
		w_u8(w, sa.signature.y_parity)
		w_u256(w, sa.signature.r)
		w_u256(w, sa.signature.s)
	}
}
