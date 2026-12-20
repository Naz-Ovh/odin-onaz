package tx

import types "onaz:chain/evm/types"
import rlp "onaz:encoding/rlp"

// Zero-allocation RLP writer and checked length helpers for transaction
// serialization. The length pass validates and computes the exact output
// size; the write pass fills an already-sized slice without allocating.

@(private)
RLP_Writer :: struct {
	buf:    []u8,
	pos:    int,
	failed: bool,
}

@(private, require_results)
rlp_writer_init :: proc(buf: []u8) -> RLP_Writer {
	return RLP_Writer{buf = buf}
}

@(private)
rlp_writer_byte :: proc(w: ^RLP_Writer, b: u8) {
	if w.failed || w.pos >= len(w.buf) {
		w.failed = true
		return
	}
	w.buf[w.pos] = b
	w.pos += 1
}

@(private)
rlp_writer_bytes :: proc(w: ^RLP_Writer, data: []u8) {
	if w.failed || len(data) == 0 {
		return
	}
	if len(data) > len(w.buf) - w.pos {
		w.failed = true
		return
	}
	copy(w.buf[w.pos:], data)
	w.pos += len(data)
}

@(private)
rlp_writer_header :: proc(w: ^RLP_Writer, is_list: bool, payload_len: int) {
	if w.failed {
		return
	}
	tmp: [9]u8
	n, err := rlp.header_encode_buf(
		rlp.Header{is_list = is_list, payload_len = payload_len}, tmp[:],
	)
	if err != .None {
		w.failed = true
		return
	}
	rlp_writer_bytes(w, tmp[:n])
}

@(private)
rlp_write_bytes :: proc(w: ^RLP_Writer, data: []u8) {
	if len(data) == 1 && data[0] < 0x80 {
		rlp_writer_byte(w, data[0])
		return
	}
	rlp_writer_header(w, false, len(data))
	rlp_writer_bytes(w, data)
}

@(private)
rlp_write_u8 :: proc(w: ^RLP_Writer, v: u8) {
	if v == 0 {
		rlp_writer_byte(w, 0x80)
		return
	}
	if v < 0x80 {
		rlp_writer_byte(w, v)
		return
	}
	rlp_writer_header(w, false, 1)
	rlp_writer_byte(w, v)
}

@(private)
rlp_u64_payload_len :: proc(v: u64) -> int {
	n := 0
	x := v
	for x > 0 {
		n += 1
		x >>= 8
	}
	return n
}

@(private)
rlp_write_u64 :: proc(w: ^RLP_Writer, v: u64) {
	if v == 0 {
		rlp_writer_byte(w, 0x80)
		return
	}
	if v < 0x80 {
		rlp_writer_byte(w, u8(v))
		return
	}
	n := rlp_u64_payload_len(v)
	rlp_writer_header(w, false, n)
	for i in 0 ..< n {
		shift := uint(n - 1 - i) * 8
		rlp_writer_byte(w, u8(v >> shift))
	}
}

@(private)
rlp_write_u256 :: proc(w: ^RLP_Writer, v: types.U256) {
	n := types.u256_byte_len(v)
	if n == 0 {
		rlp_writer_byte(w, 0x80)
		return
	}
	if n == 1 && v.limbs[0] < 0x80 {
		rlp_writer_byte(w, u8(v.limbs[0]))
		return
	}
	rlp_writer_header(w, false, n)
	for i in 0 ..< n {
		from_lsb := n - 1 - i
		limb := v.limbs[from_lsb / 8]
		shift := uint(from_lsb % 8) * 8
		rlp_writer_byte(w, u8(limb >> shift))
	}
}

// Checked length arithmetic. Any overflow maps to Invalid_Rlp, matching
// the previous RLP encoder mapping for Length_Overflow.

@(private, require_results)
len_accum :: proc(sum: ^int, field_len: int) -> Error {
	if sum^ < 0 || field_len < 0 || sum^ > max(int) - field_len {
		return .Invalid_Rlp
	}
	sum^ += field_len
	return .None
}

@(private, require_results)
add_len :: proc(a, b: int) -> (int, Error) {
	if a < 0 || b < 0 || a > max(int) - b {
		return 0, .Invalid_Rlp
	}
	return a + b, .None
}

@(private, require_results)
checked_list_len :: proc(payload_len: int) -> (int, Error) {
	if payload_len < 0 {
		return 0, .Invalid_Rlp
	}
	head := rlp.list_header_len(payload_len)
	if head <= 0 {
		return 0, .Invalid_Rlp
	}
	return add_len(payload_len, head)
}

// checked_bytes_len returns the canonical RLP byte-string length.
// String and list headers have the same prefix length for a given
// payload size, so rlp.list_header_len is valid for byte strings too;
// the only difference is the single-byte form below 0x80, which is
// handled before calling it. rlp.list_header_len does not check the
// prefix + payload addition, so add_len rejects int overflow here.
@(private, require_results)
checked_bytes_len :: proc(data: []u8) -> (int, Error) {
	if len(data) == 1 && data[0] < 0x80 {
		return 1, .None
	}
	head := rlp.list_header_len(len(data))
	if head <= 0 {
		return 0, .Invalid_Rlp
	}
	return add_len(head, len(data))
}

@(private, require_results)
sum_u8 :: proc(payload: ^int, v: u8) -> Error {
	return len_accum(payload, rlp.u64_encoded_len(u64(v)))
}

@(private, require_results)
sum_u64 :: proc(payload: ^int, v: u64) -> Error {
	return len_accum(payload, rlp.u64_encoded_len(v))
}

@(private, require_results)
sum_u256 :: proc(payload: ^int, v: types.U256) -> Error {
	return len_accum(payload, rlp.u256_limbs_encoded_len(v.limbs))
}

@(private, require_results)
sum_bytes :: proc(payload: ^int, data: []u8) -> Error {
	n := checked_bytes_len(data) or_return
	return len_accum(payload, n)
}

@(private, require_results)
sum_to_field :: proc(payload: ^int, to: Maybe(types.Address)) -> Error {
	addr, ok := to.?
	if !ok {
		return len_accum(payload, 1)
	}
	a := addr
	return sum_bytes(payload, a[:])
}

@(private, require_results)
access_item_payload_len :: proc(item: Access_List_Item) -> (out: int, err_: Error) {
	payload := 0
	a := item.address
	sum_bytes(&payload, a[:]) or_return
	keys_payload := 0
	for key in item.storage_keys {
		k := key
		sum_bytes(&keys_payload, k[:]) or_return
	}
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
sum_access_list :: proc(payload: ^int, items: []Access_List_Item) -> Error {
	list_payload := access_list_payload_len(items) or_return
	list_len := checked_list_len(list_payload) or_return
	return len_accum(payload, list_len)
}

@(private, require_results)
auth_item_payload_len :: proc(sa: Signed_Authorization) -> (out: int, err_: Error) {
	if sa.signature.y_parity > 1 {
		return 0, .Invalid_V
	}
	payload := 0
	sum_u256(&payload, sa.auth.chain_id) or_return
	a := sa.auth.address
	sum_bytes(&payload, a[:]) or_return
	sum_u64(&payload, sa.auth.nonce) or_return
	sum_u8(&payload, sa.signature.y_parity) or_return
	sum_u256(&payload, sa.signature.r) or_return
	sum_u256(&payload, sa.signature.s) or_return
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

@(private, require_results)
sum_auth_list :: proc(payload: ^int, items: []Signed_Authorization) -> Error {
	list_payload := auth_list_payload_len(items) or_return
	list_len := checked_list_len(list_payload) or_return
	return len_accum(payload, list_len)
}

@(private)
write_access_list :: proc(w: ^RLP_Writer, items: []Access_List_Item) {
	payload, err := access_list_payload_len(items)
	if err != .None {
		w.failed = true
		return
	}
	rlp_writer_header(w, true, payload)
	for item in items {
		item_payload, ierr := access_item_payload_len(item)
		if ierr != .None {
			w.failed = true
			return
		}
		rlp_writer_header(w, true, item_payload)
		a := item.address
		rlp_write_bytes(w, a[:])
		keys_payload := 0
		for key in item.storage_keys {
			k := key
			if serr := sum_bytes(&keys_payload, k[:]); serr != .None {
				w.failed = true
				return
			}
		}
		rlp_writer_header(w, true, keys_payload)
		for key in item.storage_keys {
			k := key
			rlp_write_bytes(w, k[:])
		}
	}
}

@(private)
write_auth_list :: proc(w: ^RLP_Writer, items: []Signed_Authorization) {
	payload, err := auth_list_payload_len(items)
	if err != .None {
		w.failed = true
		return
	}
	rlp_writer_header(w, true, payload)
	for sa in items {
		item_payload, ierr := auth_item_payload_len(sa)
		if ierr != .None {
			w.failed = true
			return
		}
		rlp_writer_header(w, true, item_payload)
		rlp_write_u256(w, sa.auth.chain_id)
		a := sa.auth.address
		rlp_write_bytes(w, a[:])
		rlp_write_u64(w, sa.auth.nonce)
		rlp_write_u8(w, sa.signature.y_parity)
		rlp_write_u256(w, sa.signature.r)
		rlp_write_u256(w, sa.signature.s)
	}
}
