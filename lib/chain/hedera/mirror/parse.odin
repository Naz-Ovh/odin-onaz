package mirror

import "base:runtime"
import "core:mem"
import "core:strings"
import core "onaz:chain/hedera/core"

@(private, require_results)
map_core_error :: proc(err: core.Error) -> Error {
	switch err {
	case .None:
		return Decode_Error.None
	case .Overflow:
		return Decode_Error.Overflow
	case .Invalid_Timestamp:
		return Decode_Error.Invalid_Timestamp
	case .Invalid_Hex:
		return Decode_Error.Invalid_Hex
	case .Alloc_Failed:
		return Decode_Error.Allocation_Failed
	case .Invalid_Account_Id, .Invalid_Checksum, .Invalid_Format, .Invalid_Duration, .Invalid_Memo, .Invalid_Amount, .Invalid_Der, .Invalid_Key, .Invalid_Index, .Invalid_Mnemonic, .Derivation_Failed, .Invalid_Signature, .Invalid_Protobuf, .Crypto_Failed:
		return Decode_Error.Invalid_Account_Id
	}
	return Decode_Error.Invalid_Account_Id
}

@(private)
is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// parse_u64_strict parses decimal digits only (no sign, no spaces)
// with checked overflow.
@(private, require_results)
parse_u64_strict :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	value: u64
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u64(c - '0')
		if value > max(u64) / 10 || (value == max(u64) / 10 && digit > max(u64) % 10) {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

// parse_i64_strict parses an optional '-' plus decimal digits with
// checked i64 range. Used for tinybar amounts the mirror sends as
// JSON strings (e.g. max_fee) and for strict decimal fields.
@(private, require_results)
parse_i64_strict :: proc(s: string) -> (i64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	negative := false
	body := s
	if body[0] == '-' {
		negative = true
		body = body[1:]
		if len(body) == 0 {
			return 0, false
		}
	}
	magnitude, ok := parse_u64_strict(body)
	if !ok {
		return 0, false
	}
	if negative {
		if magnitude > u64(max(i64)) + 1 {
			return 0, false
		}
		if magnitude == u64(max(i64)) + 1 {
			return min(i64), true
		}
		return -i64(magnitude), true
	}
	if magnitude > u64(max(i64)) {
		return 0, false
	}
	return i64(magnitude), true
}

// timestamp_parse parses a mirror timestamp "secs[.frac]" (the
// OpenAPI Timestamp pattern ^\d+(\.\d{1,9})?$) into core seconds and
// nanoseconds: the fraction is right-padded to 9 digits, so "1.5"
// is 500000000 nanos and a missing fraction is 0. More than 9
// fraction digits, signs, spaces, and empty parts are rejected.
@(require_results)
timestamp_parse :: proc(s: string) -> (core.Timestamp, Error) {
	dot := -1
	for i in 0 ..< len(s) {
		if s[i] == '.' {
			if dot >= 0 {
				return {}, Decode_Error.Invalid_Timestamp
			}
			dot = i
		}
	}
	sec_part := s if dot < 0 else s[:dot]
	if len(sec_part) == 0 || len(sec_part) > 19 {
		return {}, Decode_Error.Invalid_Timestamp
	}
	secs_u, ok_secs := parse_u64_strict(sec_part)
	if !ok_secs || secs_u > u64(max(i64)) {
		if !ok_secs {
			return {}, Decode_Error.Invalid_Timestamp
		}
		return {}, Decode_Error.Overflow
	}
	nanos: i64 = 0
	if dot >= 0 {
		frac := s[dot + 1:]
		if len(frac) == 0 || len(frac) > 9 {
			return {}, Decode_Error.Invalid_Timestamp
		}
		frac_u, ok_frac := parse_u64_strict(frac)
		if !ok_frac {
			return {}, Decode_Error.Invalid_Timestamp
		}
		scale: i64 = 1
		for _ in 0 ..< (9 - len(frac)) {
			scale *= 10
		}
		nanos = i64(frac_u) * scale
	}
	return core.Timestamp{seconds = i64(secs_u), nanos = i32(nanos)}, nil
}

// timestamp_format renders ts as "secs.nanos" with the nanos part
// zero-padded to 9 digits, the mirror's canonical form. The string
// is caller-owned.
@(require_results)
timestamp_format :: proc(ts: core.Timestamp, allocator := context.allocator) -> (string, Error) {
	if err := core.timestamp_validate(ts); err != .None {
		return "", map_core_error(err)
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_u64_builder(&b, u64(ts.seconds))
	strings.write_byte(&b, '.')
	digits := u64(ts.nanos)
	pad: [9]u8
	for i := 8; i >= 0; i -= 1 {
		pad[i] = u8('0' + digits % 10)
		digits /= 10
	}
	strings.write_string(&b, transmute(string)pad[:])
	cloned, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

@(private)
write_u64_builder :: proc(b: ^strings.Builder, value: u64) {
	if value == 0 {
		strings.write_byte(b, '0')
		return
	}
	digits: [20]u8
	n := 0
	v := value
	for v > 0 {
		digits[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, digits[i])
	}
}

@(private)
write_i64_builder :: proc(b: ^strings.Builder, value: i64) {
	if value < 0 {
		strings.write_byte(b, '-')
		if value == min(i64) {
			write_u64_builder(b, u64(max(i64)) + 1)
			return
		}
		write_u64_builder(b, u64(-value))
		return
	}
	write_u64_builder(b, u64(value))
}

// parse_entity_id parses a mirror EntityId ("0.0.123", a bare num
// "123", or the HIP-15 with-checksum form, whose checksum letters
// are shape-checked but not value-checked because the ledger is
// not known here; mirror responses carry no checksum).
@(require_results)
parse_entity_id :: proc(s: string) -> (core.Account_Id, Error) {
	dash := -1
	for i in 0 ..< len(s) {
		if s[i] == '-' {
			dash = i
		}
	}
	if dash >= 0 {
		suffix := s[dash + 1:]
		if len(suffix) == 5 {
			is_sum := true
			for i in 0 ..< 5 {
				if suffix[i] < 'a' || suffix[i] > 'z' {
					is_sum = false
				}
			}
			if is_sum {
				id, err := core.account_id_parse(s[:dash], "")
				if err != .None {
					return {}, map_core_error(err)
				}
				return id, nil
			}
		}
		return {}, Decode_Error.Invalid_Account_Id
	}
	// Bare number form ("123") means shard.realm 0.0.
	is_bare := len(s) > 0
	for i in 0 ..< len(s) {
		if !is_digit(s[i]) {
			is_bare = false
		}
	}
	if is_bare {
		num, ok := parse_u64_strict(s)
		if !ok {
			return {}, Decode_Error.Invalid_Account_Id
		}
		if num > u64(max(i64)) {
			return {}, Decode_Error.Overflow
		}
		return core.Account_Id{num = num}, nil
	}
	id, err := core.account_id_parse(s, "")
	if err != .None {
		return {}, map_core_error(err)
	}
	return id, nil
}

// account_ref_from_id renders a numeric id as "0.0.123" or an
// EVM-address id as "0x..." for use as a path/query reference. Alias
// ids (other than a 20-byte EVM alias) have no mirror string form
// here; pass their base32 alias string directly instead. The string
// is caller-owned.
@(require_results)
account_ref_from_id :: proc(id: core.Account_Id, allocator := context.allocator) -> (string, Error) {
	if err := core.account_id_validate(id); err != .None {
		return "", map_core_error(err)
	}
	if core.account_id_is_numeric(id) {
		formatted, ferr := core.account_id_format(id, allocator)
		if ferr != .None {
			return "", map_core_error(ferr)
		}
		return formatted, nil
	}
	addr, aerr := core.account_id_evm_address(id)
	if aerr != .None {
		return "", map_core_error(aerr)
	}
	if !id.has_evm_address && len(id.alias) != 20 {
		return "", Decode_Error.Invalid_Account_Id
	}
	return evm_address_format(addr, allocator)
}

// evm_address_format renders a 20-byte address as "0x" plus 40
// lowercase hex chars. The string is caller-owned.
@(require_results)
evm_address_format :: proc(addr: [20]u8, allocator := context.allocator) -> (string, Error) {
	out, oerr := make([]u8, 42, allocator)
	if oerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	digits := "0123456789abcdef"
	out[0] = '0'
	out[1] = 'x'
	a := addr
	for i in 0 ..< 20 {
		out[2 + 2 * i] = digits[a[i] >> 4]
		out[2 + 2 * i + 1] = digits[a[i] & 0x0F]
	}
	return transmute(string)out, nil
}

@(private, require_results)
hex_nibble_value :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10, true
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10, true
	}
	return 0, false
}

// decode_hex_bytes decodes hex (optional 0x, even digit count) into
// a caller-owned slice. Empty input and "0x" decode to nil.
@(require_results)
decode_hex_bytes :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	body := s
	if len(body) >= 2 && body[0] == '0' && (body[1] == 'x' || body[1] == 'X') {
		body = body[2:]
	}
	if len(body) % 2 != 0 {
		return nil, Decode_Error.Invalid_Hex
	}
	if len(body) == 0 {
		return nil, nil
	}
	out, oerr := make([]u8, len(body) / 2, allocator)
	if oerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(out) {
		hi, ok_hi := hex_nibble_value(body[2 * i])
		lo, ok_lo := hex_nibble_value(body[2 * i + 1])
		if !ok_hi || !ok_lo {
			delete(out, allocator)
			return nil, Decode_Error.Invalid_Hex
		}
		out[i] = (hi << 4) | lo
	}
	return out, nil
}

// parse_evm_address parses 40 hex chars (optional 0x) into 20 bytes.
@(require_results)
parse_evm_address :: proc(s: string) -> ([20]u8, Error) {
	body := s
	if len(body) >= 2 && body[0] == '0' && (body[1] == 'x' || body[1] == 'X') {
		body = body[2:]
	}
	out: [20]u8
	if len(body) != 40 {
		return {}, Decode_Error.Invalid_Address
	}
	for i in 0 ..< 20 {
		hi, ok_hi := hex_nibble_value(body[2 * i])
		lo, ok_lo := hex_nibble_value(body[2 * i + 1])
		if !ok_hi || !ok_lo {
			return {}, Decode_Error.Invalid_Address
		}
		out[i] = (hi << 4) | lo
	}
	return out, nil
}

@(private)
write_hex_lower :: proc(b: ^strings.Builder, data: []u8) {
	digits := "0123456789abcdef"
	for i in 0 ..< len(data) {
		strings.write_byte(b, digits[data[i] >> 4])
		strings.write_byte(b, digits[data[i] & 0x0F])
	}
}

// dash_positions collects the offsets of '-' in s (up to 4 slots).
@(private, require_results)
dash_positions :: proc(s: string) -> (positions: [4]int, count: int) {
	n := 0
	for i in 0 ..< len(s) {
		if s[i] == '-' {
			if n < 4 {
				positions[n] = i
			}
			n += 1
		}
	}
	return positions, n
}

// transaction_id_parse parses the mirror transaction id form
// "shard.realm.num-seconds-nanos" (TransactionIdStr in the spec,
// nanos 1..9 digits, leading zeros allowed) into a
// core.Transaction_Id, with an optional HIP-15 checksum segment
// after the account ("0.0.123-abcde-1700000000-000000001") whose
// letters are shape-checked only. Seconds follow the account
// component rules: no leading zero unless exactly "0".
@(require_results)
transaction_id_parse :: proc(s: string) -> (core.Transaction_Id, Error) {
	positions, count := dash_positions(s)
	acct_part: string
	secs_part: string
	nanos_part: string
	switch count {
	case 2:
		acct_part = s[:positions[0]]
		secs_part = s[positions[0] + 1:positions[1]]
		nanos_part = s[positions[1] + 1:]
	case 3:
		acct_part = s[:positions[0]]
		sum := s[positions[0] + 1:positions[1]]
		if len(sum) != 5 {
			return {}, Decode_Error.Invalid_Transaction_Id
		}
		for i in 0 ..< 5 {
			if sum[i] < 'a' || sum[i] > 'z' {
				return {}, Decode_Error.Invalid_Transaction_Id
			}
		}
		secs_part = s[positions[1] + 1:positions[2]]
		nanos_part = s[positions[2] + 1:]
	case:
		return {}, Decode_Error.Invalid_Transaction_Id
	}
	account, aerr := parse_entity_id(acct_part)
	if aerr != nil {
		return {}, aerr
	}
	if !core.account_id_is_numeric(account) {
		return {}, Decode_Error.Invalid_Transaction_Id
	}
	if len(secs_part) == 0 || len(secs_part) > 19 {
		return {}, Decode_Error.Invalid_Transaction_Id
	}
	if len(secs_part) > 1 && secs_part[0] == '0' {
		return {}, Decode_Error.Invalid_Transaction_Id
	}
	secs_u, ok_secs := parse_u64_strict(secs_part)
	if !ok_secs {
		return {}, Decode_Error.Invalid_Transaction_Id
	}
	if secs_u > u64(max(i64)) {
		return {}, Decode_Error.Overflow
	}
	if len(nanos_part) == 0 || len(nanos_part) > 9 {
		return {}, Decode_Error.Invalid_Transaction_Id
	}
	nanos_u, ok_nanos := parse_u64_strict(nanos_part)
	if !ok_nanos {
		return {}, Decode_Error.Invalid_Transaction_Id
	}
	return core.Transaction_Id{
		account = account,
		valid_start = core.Timestamp{seconds = i64(secs_u), nanos = i32(nanos_u)},
	}, nil
}

// transaction_id_format renders tid in mirror form with nanos
// zero-padded to 9 digits ("0.0.123-1700000000-000000001"). The
// account must be numeric. The string is caller-owned.
@(require_results)
transaction_id_format :: proc(tid: core.Transaction_Id, allocator := context.allocator) -> (string, Error) {
	if err := core.timestamp_validate(tid.valid_start); err != .None {
		return "", map_core_error(err)
	}
	if !core.account_id_is_numeric(tid.account) {
		return "", Decode_Error.Invalid_Transaction_Id
	}
	acct, aerr := account_ref_from_id(tid.account, allocator)
	if aerr != nil {
		return "", aerr
	}
	defer delete(acct, allocator)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, acct)
	strings.write_byte(&b, '-')
	write_u64_builder(&b, u64(tid.valid_start.seconds))
	strings.write_byte(&b, '-')
	digits := u64(tid.valid_start.nanos)
	pad: [9]u8
	for i := 8; i >= 0; i -= 1 {
		pad[i] = u8('0' + digits % 10)
		digits /= 10
	}
	strings.write_string(&b, transmute(string)pad[:])
	cloned, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

// wipe_bytes zeroes a byte slice with mem.zero_explicit.
wipe_bytes :: proc(data: []u8) {
	if len(data) > 0 {
		mem.zero_explicit(raw_data(data), len(data))
	}
}

// clone_bytes_owned copies src into a fresh allocator-owned slice.
@(private, require_results)
clone_bytes_owned :: proc(src: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(src) == 0 {
		return nil, nil
	}
	out, oerr := make([]u8, len(src), allocator)
	if oerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, src)
	return out, nil
}
