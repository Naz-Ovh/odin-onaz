// Pure-Odin ULID core: 48-bit Unix ms timestamp plus 80-bit entropy.
package ulid

// Ulid is a 128-bit Universally Unique Lexicographically Sortable Identifier.
Ulid :: [16]u8

// NIL is the all-zero ULID. The zero value is valid and equals NIL.
NIL :: Ulid{}

// MAX is the all-ones ULID.
MAX :: Ulid{
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
}

// ENCODED_LEN is the length of a Crockford Base32 ULID string.
ENCODED_LEN :: 26

// MAX_TIMESTAMP_MS is the largest 48-bit Unix millisecond timestamp.
MAX_TIMESTAMP_MS :: (u64(1) << 48) - 1

// ALPHABET is the Crockford Base32 alphabet used for ULID text.
ALPHABET :: "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

// Error is the result code of every fallible operation. None is zero.
Error :: enum u8 {
	None,
	Invalid_Length,
	Invalid_Character,
	Overflow,
	Clock_Overflow,
	Buffer_Too_Small,
	Out_Of_Memory,
}

// Generator tracks the last ULID for monotonic same-millisecond generation.
Generator :: struct {
	last:     Ulid,
	has_last: bool,
}

// from_parts builds a ULID from a 48-bit Unix ms timestamp and 10 entropy bytes.
@(require_results)
from_parts :: proc(unix_ms: u64, rand_bytes: [10]u8) -> (Ulid, Error) {
	if unix_ms > MAX_TIMESTAMP_MS {
		return Ulid{}, .Clock_Overflow
	}
	u: Ulid
	u[0] = u8(unix_ms >> 40)
	u[1] = u8(unix_ms >> 32)
	u[2] = u8(unix_ms >> 24)
	u[3] = u8(unix_ms >> 16)
	u[4] = u8(unix_ms >> 8)
	u[5] = u8(unix_ms)
	for i in 0 ..< len(rand_bytes) {
		u[6 + i] = rand_bytes[i]
	}
	return u, .None
}

// from_bytes reinterprets 16 raw bytes as a ULID.
@(require_results)
from_bytes :: proc(raw: [16]u8) -> Ulid {
	return raw
}

// to_bytes returns the raw 16 bytes of a ULID.
@(require_results)
to_bytes :: proc(u: Ulid) -> [16]u8 {
	return u
}

// timestamp_ms returns the 48-bit big-endian Unix millisecond timestamp.
@(require_results)
timestamp_ms :: proc(u: Ulid) -> u64 {
	return u64(u[0]) << 40 |
		u64(u[1]) << 32 |
		u64(u[2]) << 24 |
		u64(u[3]) << 16 |
		u64(u[4]) << 8 |
		u64(u[5])
}

// entropy returns the 80-bit big-endian randomness as 10 bytes.
@(require_results)
entropy :: proc(u: Ulid) -> [10]u8 {
	out: [10]u8
	for i in 0 ..< len(out) {
		out[i] = u[6 + i]
	}
	return out
}

// is_nil reports whether u is the Nil ULID.
@(require_results)
is_nil :: proc(u: Ulid) -> bool {
	return u == NIL
}

// is_max reports whether u is the Max ULID.
@(require_results)
is_max :: proc(u: Ulid) -> bool {
	return u == MAX
}

// compare orders two ULIDs lexicographically by their big-endian bytes.
@(require_results)
compare :: proc(a, b: Ulid) -> int {
	for i in 0 ..< len(Ulid) {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	return 0
}

@(private, require_results)
entropy_is_max :: proc(u: Ulid) -> bool {
	for i in 6 ..< len(Ulid) {
		if u[i] != 0xff {
			return false
		}
	}
	return true
}

// gen_next returns the next monotonic ULID for unix_ms.
@(require_results)
gen_next :: proc(g: ^Generator, unix_ms: u64, rand_bytes: [10]u8) -> (Ulid, Error) {
	if !g.has_last || unix_ms > timestamp_ms(g.last) {
		next, err := from_parts(unix_ms, rand_bytes)
		if err != .None {
			return Ulid{}, err
		}
		g.last = next
		g.has_last = true
		return next, .None
	}
	if entropy_is_max(g.last) {
		return Ulid{}, .Overflow
	}
	next := g.last
	for i := len(next) - 1; i >= 6; i -= 1 {
		if next[i] != 0xff {
			next[i] += 1
			break
		}
		next[i] = 0
	}
	g.last = next
	return next, .None
}
