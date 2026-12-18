// Pure-Odin ULID core: 48-bit Unix ms timestamp plus 80-bit entropy.
package ulid

import "base:intrinsics"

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

// ENTROPY_MASK selects the low 80 bits (entropy) of a 128-bit ULID value.
ENTROPY_MASK :: (u128(1) << 80) - 1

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
	v := u128(unix_ms) << 80
	for i in 0 ..< len(rand_bytes) {
		v |= u128(rand_bytes[i]) << uint(72 - 8 * i)
	}
	return transmute(Ulid)u128be(v), .None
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
	return u64(u128(transmute(u128be)u) >> 80)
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
compare :: #force_inline proc(a, b: Ulid) -> int {
	av := u128(transmute(u128be)a)
	bv := u128(transmute(u128be)b)
	if av < bv {
		return -1
	}
	if av > bv {
		return 1
	}
	return 0
}

// gen_next returns the next monotonic ULID for unix_ms.
@(require_results)
gen_next :: #force_inline proc(g: ^Generator, unix_ms: u64, rand_bytes: [10]u8) -> (Ulid, Error) {
	// Bounds: g points to a live Generator; last is 16 bytes at offset 0.
	// Unaligned loads/stores need no alignment and access only g.last.
	gp := uintptr(g)
	lo_raw := intrinsics.unaligned_load((^u64)(gp))
	blo := intrinsics.byte_swap(lo_raw)
	if !g.has_last || unix_ms > (blo >> 16) {
		next, err := from_parts(unix_ms, rand_bytes)
		if err != .None {
			return Ulid{}, err
		}
		g.last = next
		g.has_last = true
		return next, .None
	}
	// Fast path: increment the last entropy byte in the raw little-endian word.
	hi_raw := intrinsics.unaligned_load((^u64)(gp + 8))
	if hi_raw >> 56 != 0xff {
		new_hi := hi_raw + (u64(1) << 56)
		intrinsics.unaligned_store((^u64)(gp + 8), new_hi)
		next: Ulid
		nbase := uintptr(&next[0])
		intrinsics.unaligned_store((^u64)(nbase), lo_raw)
		intrinsics.unaligned_store((^u64)(nbase + 8), new_hi)
		return next, .None
	}
	bhi := intrinsics.byte_swap(hi_raw)
	next_bhi := bhi + 1
	next_blo := blo
	if next_bhi == 0 {
		// Carry out of the low 64 entropy bits; max entropy overflows.
		if blo & 0xffff == 0xffff {
			return Ulid{}, .Overflow
		}
		next_blo = blo + 1
		intrinsics.unaligned_store((^u64)(gp), intrinsics.byte_swap(next_blo))
	}
	new_hi := intrinsics.byte_swap(next_bhi)
	intrinsics.unaligned_store((^u64)(gp + 8), new_hi)
	next: Ulid
	nbase := uintptr(&next[0])
	intrinsics.unaligned_store((^u64)(nbase), intrinsics.byte_swap(next_blo))
	intrinsics.unaligned_store((^u64)(nbase + 8), new_hi)
	return next, .None}
