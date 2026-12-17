// Decoder for canonical Ethereum RLP over a borrowed byte slice.
//
// Decoding never allocates or copies: byte strings, strings, lists, and raw
// items are zero-copy views into the input. Every decode_* proc leaves the
// cursor position unchanged on error, so a failed item can be retried or
// inspected. Integer zero is the empty string (0x80); a payload with a
// leading 0x00 byte is rejected as Non_Canonical_Int, while the same bytes
// remain valid when decoded as a byte string.
package rlp

// decoder_init returns a cursor over data at position 0 and depth 0. data is
// borrowed, not owned.
decoder_init :: proc(data: []u8) -> Decoder {
	return Decoder{data = data, pos = 0, depth = 0}
}

// decoder_remaining returns the not-yet-consumed suffix of the cursor.
decoder_remaining :: proc(d: ^Decoder) -> []u8 {
	if d == nil {
		return nil
	}
	if d.pos <= 0 {
		return d.data
	}
	if d.pos >= len(d.data) {
		return d.data[len(d.data):]
	}
	return d.data[d.pos:]
}

// decoder_is_empty reports whether the cursor has no remaining bytes.
decoder_is_empty :: proc(d: ^Decoder) -> bool {
	if d == nil {
		return true
	}
	return d.pos >= len(d.data)
}

// decode_header decodes and consumes the length prefix at the cursor,
// advancing pos past the prefix only (not the payload). It is a peek-style
// alternative to header_decode(decoder_remaining(d)) for callers that manage
// the payload themselves; callers wanting a whole item should use
// decode_bytes, decode_list, or decode_raw_item instead of following this
// with a payload decode on the same item. On error the cursor is unchanged.
@(require_results)
decode_header :: proc(d: ^Decoder) -> (Header, Error) {
	if d == nil {
		return {}, .Alloc_Failed
	}
	h, consumed, herr := header_decode(decoder_remaining(d))
	if herr != .None {
		return {}, herr
	}
	d.pos += consumed
	return h, .None
}

// peek_string_payload returns the payload and total encoded size of the next
// item without advancing the cursor, rejecting lists.
@(private = "package", require_results)
peek_string_payload :: proc(d: ^Decoder) -> (payload: []u8, total: int, err: Error) {
	rem := decoder_remaining(d)
	h, consumed, herr := header_decode(rem)
	if herr != .None {
		err = herr
		return
	}
	if h.is_list {
		err = .Unexpected_List
		return
	}
	start, total_end := payload_range(rem, h, consumed)
	payload = rem[start:total_end]
	total = total_end
	return
}

// peek_int_payload is peek_string_payload plus the canonical integer checks:
// no leading zero byte, and a payload that fits in max_bytes.
@(private = "package", require_results)
peek_int_payload :: proc(d: ^Decoder, max_bytes: int) -> (payload: []u8, total: int, err: Error) {
	payload, total, err = peek_string_payload(d)
	if err != .None {
		return
	}
	if len(payload) > 0 && payload[0] == 0 {
		payload = nil
		total = 0
		err = .Non_Canonical_Int
		return
	}
	if len(payload) > max_bytes {
		payload = nil
		total = 0
		err = .Int_Overflow
		return
	}
	return
}

// decode_bytes returns the next byte-string payload as a zero-copy slice
// into the decoder input and advances the cursor past the whole item.
@(require_results)
decode_bytes :: proc(d: ^Decoder) -> ([]u8, Error) {
	if d == nil {
		return nil, .Alloc_Failed
	}
	payload, total, err := peek_string_payload(d)
	if err != .None {
		return nil, err
	}
	d.pos += total
	return payload, .None
}

// decode_fixed copies the next byte-string payload into out, requiring an
// exact length match. A mismatched payload length yields Length_Overflow
// and leaves both out and the cursor unchanged.
@(require_results)
decode_fixed :: proc(d: ^Decoder, out: []u8) -> Error {
	if d == nil {
		return .Alloc_Failed
	}
	payload, total, err := peek_string_payload(d)
	if err != .None {
		return err
	}
	if len(payload) != len(out) {
		return .Length_Overflow
	}
	copy(out, payload)
	d.pos += total
	return .None
}

// decode_string returns the next byte-string payload as a zero-copy string
// view into the decoder input and advances the cursor past the whole item.
@(require_results)
decode_string :: proc(d: ^Decoder) -> (string, Error) {
	b, err := decode_bytes(d)
	if err != .None {
		return "", err
	}
	return string(b), .None
}

// decode_bool decodes false from 0x80 and true from 0x01. Any other string
// payload (including the non-canonical integer zero 0x00) is rejected as
// Non_Canonical_Int; a list yields Unexpected_List.
@(require_results)
decode_bool :: proc(d: ^Decoder) -> (bool, Error) {
	if d == nil {
		return false, .Alloc_Failed
	}
	payload, total, err := peek_string_payload(d)
	if err != .None {
		return false, err
	}
	if len(payload) == 0 {
		d.pos += total
		return false, .None
	}
	if len(payload) == 1 && payload[0] == 1 {
		d.pos += total
		return true, .None
	}
	return false, .Non_Canonical_Int
}

// decode_u8 decodes the next item as an unsigned 8-bit RLP integer.
@(require_results)
decode_u8 :: proc(d: ^Decoder) -> (u8, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	payload, total, err := peek_int_payload(d, 1)
	if err != .None {
		return 0, err
	}
	v: u8
	for b in payload {
		v = (v << 8) | b
	}
	d.pos += total
	return v, .None
}

// decode_u16 decodes the next item as an unsigned 16-bit RLP integer.
@(require_results)
decode_u16 :: proc(d: ^Decoder) -> (u16, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	payload, total, err := peek_int_payload(d, 2)
	if err != .None {
		return 0, err
	}
	v: u16
	for b in payload {
		v = (v << 8) | u16(b)
	}
	d.pos += total
	return v, .None
}

// decode_u32 decodes the next item as an unsigned 32-bit RLP integer.
@(require_results)
decode_u32 :: proc(d: ^Decoder) -> (u32, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	payload, total, err := peek_int_payload(d, 4)
	if err != .None {
		return 0, err
	}
	v: u32
	for b in payload {
		v = (v << 8) | u32(b)
	}
	d.pos += total
	return v, .None
}

// decode_u64 decodes the next item as an unsigned 64-bit RLP integer.
@(require_results)
decode_u64 :: proc(d: ^Decoder) -> (u64, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	payload, total, err := peek_int_payload(d, 8)
	if err != .None {
		return 0, err
	}
	v: u64
	for b in payload {
		v = (v << 8) | u64(b)
	}
	d.pos += total
	return v, .None
}

// decode_u128 decodes the next item as an unsigned 128-bit RLP integer.
@(require_results)
decode_u128 :: proc(d: ^Decoder) -> (u128, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	payload, total, err := peek_int_payload(d, 16)
	if err != .None {
		return 0, err
	}
	v: u128
	for b in payload {
		v = (v << 8) | u128(b)
	}
	d.pos += total
	return v, .None
}

// decode_u256_limbs decodes the next item as a 256-bit RLP integer in
// little-endian limbs (limbs[0] least significant), matching
// encode_u256_limbs. Payloads over 32 bytes yield Int_Overflow.
@(require_results)
decode_u256_limbs :: proc(d: ^Decoder) -> ([4]u64, Error) {
	if d == nil {
		return {}, .Alloc_Failed
	}
	payload, total, err := peek_int_payload(d, 32)
	if err != .None {
		return {}, err
	}
	limbs: [4]u64
	for i := len(payload) - 1; i >= 0; i -= 1 {
		from_lsb := len(payload) - 1 - i
		shift := uint(from_lsb % 8) * 8
		limbs[from_lsb / 8] |= u64(payload[i]) << shift
	}
	d.pos += total
	return limbs, .None
}

// decode_list consumes the next item as a list and returns a bounded child
// cursor scoped to the list payload (depth incremented), advancing the
// parent past the whole list. Nesting beyond MAX_DEPTH yields
// Max_Depth_Exceeded; a string item yields Unexpected_String.
@(require_results)
decode_list :: proc(d: ^Decoder) -> (Decoder, Error) {
	if d == nil {
		return {}, .Alloc_Failed
	}
	rem := decoder_remaining(d)
	h, consumed, herr := header_decode(rem)
	if herr != .None {
		return {}, herr
	}
	if !h.is_list {
		return {}, .Unexpected_String
	}
	child_depth := d.depth + 1
	if child_depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	start, total_end := payload_range(rem, h, consumed)
	payload := rem[start:total_end]
	child := Decoder{data = payload, pos = 0, depth = child_depth}
	d.pos += total_end
	return child, .None
}

// decode_raw_item returns the exact encoded bytes of the next item (string
// or list, validated at the outer header only) and advances the cursor past
// it. Inner list contents are not validated; use validate or the typed
// decoders for that.
@(require_results)
decode_raw_item :: proc(d: ^Decoder) -> ([]u8, Error) {
	if d == nil {
		return nil, .Alloc_Failed
	}
	rem := decoder_remaining(d)
	h, consumed, herr := header_decode(rem)
	if herr != .None {
		return nil, herr
	}
	_, total := payload_range(rem, h, consumed)
	raw := rem[:total]
	d.pos += total
	return raw, .None
}

// validate_item validates one item at the start of input, where
// enclosing_depth is the nesting depth of its parent list (0 at the top
// level), and returns its total encoded size.
@(private = "package", require_results)
validate_item :: proc(input: []u8, enclosing_depth: int) -> (total: int, err: Error) {
	h, consumed, herr := header_decode(input)
	if herr != .None {
		err = herr
		return
	}
	_, total = payload_range(input, h, consumed)
	if !h.is_list {
		return
	}
	child_depth := enclosing_depth + 1
	if child_depth > MAX_DEPTH {
		total = 0
		err = .Max_Depth_Exceeded
		return
	}
	pos := consumed
	end := total
	for pos < end {
		child_size, cerr := validate_item(input[pos:end], child_depth)
		if cerr != .None {
			total = 0
			err = cerr
			return
		}
		pos += child_size
	}
	return
}

// validate checks an entire RLP payload: exactly one canonical item, nested
// lists within MAX_DEPTH, and no trailing bytes. Empty input yields
// Input_Too_Short.
@(require_results)
validate :: proc(data: []u8) -> Error {
	if len(data) == 0 {
		return .Input_Too_Short
	}
	consumed, err := validate_item(data, 0)
	if err != .None {
		return err
	}
	if consumed != len(data) {
		return .Trailing_Bytes
	}
	return .None
}