// Hedera identifiers: Account_Id, Transaction_Id, Timestamp and
// Duration, with HIP-15 checksum parsing/formatting.
//
// Proto layout from hashgraph/hedera-protobufs services/basic_types.proto
// at commit 8c27786cec93abab974309074feaef9b48a695b7 (2025-05-16,
// synced with hiero-consensus-node v0.62.2):
//   basic_types.proto  AccountID { shardNum=1 int64, realmNum=2 int64,
//     oneof account { accountNum=3 int64, alias=4 bytes } }
//     A 20-byte EVM address is carried in alias (field 4); AccountID has
//     no field 5.
//   basic_types.proto  ContractID { shardNum=1 int64, realmNum=2 int64,
//     oneof contract { contractNum=3 int64, evm_address=4 bytes } }
//     (ContractID is not modeled in this package.)
//   basic_types.proto  TransactionID { transactionValidStart=1
//     Timestamp, accountID=2 AccountID, scheduled=3 bool, nonce=4 int32 }
//   timestamp.proto    Timestamp { seconds=1 int64, nanos=2 int32 }
//   duration.proto     Duration { seconds=1 int64 }
//
// Account_Id.alias is a borrowed-or-owned byte view depending on how
// the value was produced (see the ownership notes on the constructors
// and on *_from_bytes); Account_Id.evm_address is inline fixed storage
// so an EVM-address id never references a caller buffer. Both the alias
// and EVM-address forms encode on the wire as alias=4.
package hedera_core

import "core:mem"
import "core:strings"

// Timestamp is a proto Timestamp: whole seconds since the Unix epoch
// (greater than 0 for a transaction valid start) and nanoseconds within
// the second (0 <= nanos < 1_000_000_000).
Timestamp :: struct {
	seconds: i64,
	nanos:   i32,
}

// Duration is a proto Duration: a length of time in whole seconds.
Duration :: struct {
	seconds: i64,
}

// Account_Id is a proto AccountID. Exactly one of the numeric form
// (num, with alias empty and has_evm_address false), the alias form
// (alias set) or the EVM-address form (has_evm_address set) is used on
// the wire; see the file comment for field numbers.
Account_Id :: struct {
	shard:            i64,
	realm:            i64,
	num:              u64,
	alias:            []u8,
	evm_address:      [20]u8,
	has_evm_address:  bool,
}

// Transaction_Id is a proto TransactionID. scheduled and nonce must be
// unset (false/0) in a user-submitted transaction; they are carried
// here so low-level callers can decode/inspect them.
Transaction_Id :: struct {
	account:     Account_Id,
	valid_start: Timestamp,
	scheduled:   bool,
	nonce:       i32,
}

// Ledger_Id names a HIP-15 ledger by its ledger-ID bytes, held as a
// string of bytes (index it for individual bytes; do not range it as
// runes). The named networks are MAINNET_LEDGER_ID (0x00),
// TESTNET_LEDGER_ID (0x01) and PREVIEWNET_LEDGER_ID (0x02); arbitrary
// ledger IDs (as in the HIP-15 worked examples) are passed the same
// way, e.g. "\xa1\xff\x01".
Ledger_Id :: string

// account_id_validate checks the numeric ranges and oneof discipline
// of id without encoding it: shard and realm are non-negative int64,
// num fits the int64 accountNum field, and alias and evm_address are
// never both set.
@(require_results)
account_id_validate :: proc(id: Account_Id) -> Error {
	if id.shard < 0 || id.realm < 0 {
		return .Invalid_Account_Id
	}
	if id.num > u64(max(i64)) {
		return .Invalid_Account_Id
	}
	if len(id.alias) > 0 && id.has_evm_address {
		return .Invalid_Account_Id
	}
	return .None
}

// account_id_is_numeric reports whether id uses the shard.realm.num
// form (no alias, no EVM address).
account_id_is_numeric :: proc(id: Account_Id) -> bool {
	return len(id.alias) == 0 && !id.has_evm_address
}

// account_id_equal compares two ids by value, including alias bytes.
account_id_equal :: proc(a, b: Account_Id) -> bool {
	if a.shard != b.shard || a.realm != b.realm || a.num != b.num || a.has_evm_address != b.has_evm_address {
		return false
	}
	if a.has_evm_address && a.evm_address != b.evm_address {
		return false
	}
	if len(a.alias) != len(b.alias) {
		return false
	}
	for i in 0 ..< len(a.alias) {
		if a.alias[i] != b.alias[i] {
			return false
		}
	}
	return true
}

// account_id_from_evm_address builds the EVM-address form of an id in
// shard/realm with the given 20-byte address. The address is copied
// inline into the value.
account_id_from_evm_address :: proc(shard, realm: i64, evm_address: [20]u8) -> Account_Id {
	return Account_Id{shard = shard, realm = realm, evm_address = evm_address, has_evm_address = true}
}

// account_id_evm_address returns the 20-byte EVM address of id: the
// stored evm_address when set, a 20-byte alias when the alias form is
// used, or the synthesized "long zero" address (4-byte big-endian
// shard, 8-byte big-endian realm, 8-byte big-endian num) for a numeric
// id. Anything else is .Invalid_Account_Id.
@(require_results)
account_id_evm_address :: proc(id: Account_Id) -> ([20]u8, Error) {
	if err := account_id_validate(id); err != .None {
		return {}, err
	}
	out: [20]u8
	if id.has_evm_address {
		return id.evm_address, .None
	}
	if len(id.alias) == 20 {
		copy(out[:], id.alias)
		return out, .None
	}
	if len(id.alias) > 0 {
		return {}, .Invalid_Account_Id
	}
	if id.shard > i64(max(u32)) {
		return {}, .Overflow
	}
	shard32 := u32(id.shard)
	out[0] = u8(shard32 >> 24)
	out[1] = u8(shard32 >> 16)
	out[2] = u8(shard32 >> 8)
	out[3] = u8(shard32)
	realm64 := u64(id.realm)
	for i in 0 ..< 8 {
		out[4 + i] = u8(realm64 >> (uint(7 - i) * 8))
	}
	for i in 0 ..< 8 {
		out[12 + i] = u8(id.num >> (uint(7 - i) * 8))
	}
	return out, .None
}

// destroy_id frees an allocator-owned alias and zeroes id. Only call
// destroy procs on values produced by *_from_bytes or transfer_hbar,
// which own their slices; hand-built values borrow (see README).
account_id_destroy :: proc(id: ^Account_Id, allocator := context.allocator) {
	if id == nil {
		return
	}
	delete(id.alias, allocator)
	mem.zero(id, size_of(Account_Id))
}

// transaction_id_destroy frees the owned alias inside tid, if any, and
// zeroes tid. Same ownership rule as account_id_destroy.
transaction_id_destroy :: proc(tid: ^Transaction_Id, allocator := context.allocator) {
	if tid == nil {
		return
	}
	account_id_destroy(&tid.account, allocator)
	mem.zero(tid, size_of(Transaction_Id))
}

// timestamp_validate checks seconds >= 0 and 0 <= nanos < 1e9.
@(require_results)
timestamp_validate :: proc(ts: Timestamp) -> Error {
	if ts.seconds < 0 || ts.nanos < 0 || ts.nanos >= 1_000_000_000 {
		return .Invalid_Timestamp
	}
	return .None
}

// append_decimal writes the decimal form of v at buf[pos:] and returns
// the new position. Callers size buf for three u64s plus two dots
// (62 bytes), which always fits.
@(private = "package", require_results)
append_decimal :: proc(buf: []u8, pos: int, v: u64) -> int {
	digits: [20]u8
	n := 0
	x := v
	for {
		digits[n] = u8(u64('0') + x % 10)
		n += 1
		x /= 10
		if x == 0 {
			break
		}
	}
	p := pos
	for i := n - 1; i >= 0; i -= 1 {
		buf[p] = digits[i]
		p += 1
	}
	return p
}

// canonical_id_bytes writes the no-checksum "shard.realm.num" form of
// a numeric id into buf and returns the filled prefix.
@(private = "package", require_results)
canonical_id_bytes :: proc(id: Account_Id, buf: []u8) -> []u8 {
	pos := append_decimal(buf, 0, u64(id.shard))
	buf[pos] = '.'
	pos += 1
	pos = append_decimal(buf, pos, u64(id.realm))
	buf[pos] = '.'
	pos += 1
	pos = append_decimal(buf, pos, id.num)
	return buf[:pos]
}

// account_id_checksum computes the 5-letter HIP-15 checksum of a
// numeric id for ledger_id. The ledger bytes are followed by six zero
// bytes exactly as HIP-15 specifies; an empty ledger_id therefore
// hashes six zero bytes. The result is five lowercase ASCII letters.
@(require_results)
account_id_checksum :: proc(id: Account_Id, ledger_id: Ledger_Id) -> ([5]u8, Error) {
	if err := account_id_validate(id); err != .None {
		return {}, err
	}
	if !account_id_is_numeric(id) {
		return {}, .Invalid_Account_Id
	}
	buf: [62]u8
	a := canonical_id_bytes(id, buf[:])
	p3 := 26 * 26 * 26
	p5 := 26 * 26 * 26 * 26 * 26
	sd0: int
	sd1: int
	sd: int
	for i in 0 ..< len(a) {
		digit := int(10) if a[i] == '.' else int(a[i] - '0')
		sd = (31 * sd + digit) % p3
		if i % 2 == 0 {
			sd0 = (sd0 + digit) % 11
		} else {
			sd1 = (sd1 + digit) % 11
		}
	}
	sh: int
	for i in 0 ..< len(ledger_id) {
		sh = (31 * sh + int(ledger_id[i])) % p5
	}
	for _ in 0 ..< 6 {
		sh = (31 * sh) % p5
	}
	c := ((((len(a) % 5) * 11 + sd0) * 11 + sd1) * p3 + sd + sh) % p5
	cp := (c * 1_000_003) % p5
	out: [5]u8
	for i := 4; i >= 0; i -= 1 {
		out[i] = u8(int('a') + cp % 26)
		cp /= 26
	}
	return out, .None
}

// account_id_format renders a numeric id in no-checksum form
// ("0.0.1234"). The returned string is caller-owned: delete it with
// the same allocator. Non-numeric ids are .Invalid_Account_Id.
@(require_results)
account_id_format :: proc(id: Account_Id, allocator := context.allocator) -> (string, Error) {
	if err := account_id_validate(id); err != .None {
		return "", err
	}
	if !account_id_is_numeric(id) {
		return "", .Invalid_Account_Id
	}
	buf: [62]u8
	a := canonical_id_bytes(id, buf[:])
	cloned, cerr := strings.clone(transmute(string)a, allocator)
	if cerr != nil {
		return "", .Alloc_Failed
	}
	return cloned, .None
}

// account_id_format_with_checksum renders a numeric id in HIP-15
// with-checksum form ("0.0.1234-abcde") for ledger_id. The returned
// string is caller-owned: delete it with the same allocator.
@(require_results)
account_id_format_with_checksum :: proc(
	id: Account_Id,
	ledger_id: Ledger_Id,
	allocator := context.allocator,
) -> (string, Error) {
	if err := account_id_validate(id); err != .None {
		return "", err
	}
	if !account_id_is_numeric(id) {
		return "", .Invalid_Account_Id
	}
	buf: [62]u8
	a := canonical_id_bytes(id, buf[:])
	sum, serr := account_id_checksum(id, ledger_id)
	if serr != .None {
		return "", serr
	}
	out, oerr := make([]u8, len(a) + 6, allocator)
	if oerr != nil {
		return "", .Alloc_Failed
	}
	copy(out, a)
	out[len(a)] = '-'
	copy(out[len(a) + 1:], sum[:])
	return transmute(string)out, .None
}

// parse_component parses one HIP-15 numeric component: decimal digits,
// no leading zero unless the component is exactly "0", checked u64.
@(private = "package", require_results)
parse_component :: proc(s: string) -> (u64, Error) {
	if len(s) == 0 {
		return 0, .Invalid_Format
	}
	if len(s) > 1 && s[0] == '0' {
		return 0, .Invalid_Format
	}
	value: u64
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, .Invalid_Format
		}
		digit := u64(c - '0')
		if value > (max(u64) - digit) / 10 {
			return 0, .Overflow
		}
		value = value * 10 + digit
	}
	return value, .None
}

// index_of_byte returns the offset of the first c in s, or -1.
@(private = "package", require_results)
index_of_byte :: proc(s: string, c: u8) -> int {
	for i in 0 ..< len(s) {
		if s[i] == c {
			return i
		}
	}
	return -1
}

// account_id_parse parses the no-checksum form ("0.0.1234") or the
// HIP-15 with-checksum form ("0.0.1234-abcde"). Per HIP-15 the input
// must match ^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([a-z]{5}))?$
// with each component fitting its int64 proto field; a checksum, when
// present, is validated against ledger_id (.Invalid_Checksum on a
// mismatch, .Invalid_Format on any malformed input, including leading
// zeros and uppercase checksum letters).
@(require_results)
account_id_parse :: proc(s: string, ledger_id: Ledger_Id) -> (Account_Id, Error) {
	p1 := index_of_byte(s, '.')
	if p1 <= 0 {
		return {}, .Invalid_Format
	}
	rest := s[p1 + 1:]
	p2rel := index_of_byte(rest, '.')
	if p2rel < 0 {
		return {}, .Invalid_Format
	}
	p2 := p1 + 1 + p2rel
	third := s[p2 + 1:]
	given: string
	num_part := third
	has_checksum := false
	if dash := index_of_byte(third, '-'); dash >= 0 {
		num_part = third[:dash]
		given = third[dash + 1:]
		has_checksum = true
	}
	shard64, e1 := parse_component(s[:p1])
	if e1 != .None {
		return {}, e1
	}
	realm64, e2 := parse_component(s[p1 + 1:p2])
	if e2 != .None {
		return {}, e2
	}
	num64, e3 := parse_component(num_part)
	if e3 != .None {
		return {}, e3
	}
	if shard64 > u64(max(i64)) || realm64 > u64(max(i64)) || num64 > u64(max(i64)) {
		return {}, .Overflow
	}
	id := Account_Id{shard = i64(shard64), realm = i64(realm64), num = num64}
	if has_checksum {
		if len(given) != 5 {
			return {}, .Invalid_Format
		}
		for i in 0 ..< 5 {
			if given[i] < 'a' || given[i] > 'z' {
				return {}, .Invalid_Format
			}
		}
		want, cerr := account_id_checksum(id, ledger_id)
		if cerr != .None {
			return {}, cerr
		}
		if transmute(string)want[:] != given {
			return {}, .Invalid_Checksum
		}
	}
	return id, .None
}
