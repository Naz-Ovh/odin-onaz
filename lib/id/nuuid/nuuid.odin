// Pure-Odin RFC 9562 UUID core: v4, v5, monotonic v7, v8, and inspectors.
package nuuid

import "base:intrinsics"
import "core:crypto/hash"

// Uuid is a 16-byte RFC 9562 UUID. The zero value is Nil.
Uuid :: [16]u8

// NIL is the all-zero UUID.
NIL :: Uuid{}

// MAX is the all-ones UUID.
MAX :: Uuid{
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
}

// NS_DNS is the RFC 9562 DNS namespace UUID.
NS_DNS :: Uuid{
	0x6b, 0xa7, 0xb8, 0x10, 0x9d, 0xad, 0x11, 0xd1,
	0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8,
}

// NS_URL is the RFC 9562 URL namespace UUID.
NS_URL :: Uuid{
	0x6b, 0xa7, 0xb8, 0x11, 0x9d, 0xad, 0x11, 0xd1,
	0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8,
}

// NS_OID is the RFC 9562 OID namespace UUID.
NS_OID :: Uuid{
	0x6b, 0xa7, 0xb8, 0x12, 0x9d, 0xad, 0x11, 0xd1,
	0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8,
}

// NS_X500 is the RFC 9562 X.500 namespace UUID.
NS_X500 :: Uuid{
	0x6b, 0xa7, 0xb8, 0x14, 0x9d, 0xad, 0x11, 0xd1,
	0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8,
}

// CANONICAL_LEN is the lowercase canonical string length.
CANONICAL_LEN :: 36

// COMPACT_LEN is the hyphenless lowercase string length.
COMPACT_LEN :: 32

// URN_LEN is the "urn:uuid:" prefixed canonical string length.
URN_LEN :: 45

// Variant classifies the RFC 9562 variant bits.
Variant :: enum u8 {
	NCS,
	RFC4122,
	Microsoft,
	Future,
}

// Error is the result code of every fallible operation. None is zero.
Error :: enum u8 {
	None,
	Invalid_Length,
	Invalid_Syntax,
	Invalid_Hex,
	Buffer_Too_Small,
	Clock_Overflow,
	Out_Of_Memory,
}

// V7_Generator tracks monotonic v7 state across calls.
V7_Generator :: struct {
	last_ms:  u64,
	seq:      u16,
	has_last: bool,
}

@(private)
MAX_UNIX_MS :: u64(1) << 48

// version returns the UUID version nibble.
@(require_results)
version :: proc(u: Uuid) -> u8 {
	return u[6] >> 4
}

// variant returns the UUID variant field.
@(require_results)
variant :: proc(u: Uuid) -> Variant {
	if (u[8] & 0x80) == 0 {
		return .NCS
	}
	if (u[8] & 0xc0) == 0x80 {
		return .RFC4122
	}
	if (u[8] & 0xe0) == 0xc0 {
		return .Microsoft
	}
	return .Future
}

// is_nil reports whether u is the Nil UUID.
@(require_results)
is_nil :: proc(u: Uuid) -> bool {
	return u == NIL
}

// is_max reports whether u is the Max UUID.
@(require_results)
is_max :: proc(u: Uuid) -> bool {
	return u == MAX
}

// timestamp_ms returns the 48-bit Unix millisecond timestamp of a v7 UUID.
@(require_results)
timestamp_ms :: proc(u: Uuid) -> (u64, bool) {
	if version(u) != 7 {
		return 0, false
	}
	return u64(transmute(u128be)u >> 80), true
}

// compare orders two UUIDs lexicographically by their big-endian bytes.
@(require_results)
compare :: proc(a, b: Uuid) -> int {
	ai := transmute(u128be)a
	bi := transmute(u128be)b
	if ai < bi {
		return -1
	}
	if ai > bi {
		return 1
	}
	return 0
}

// v4_from_bytes stamps RFC 9562 version 4 and the RFC variant onto entropy.
@(require_results)
v4_from_bytes :: proc(entropy: [16]u8) -> Uuid {
	u := entropy
	u[6] = (u[6] & 0x0f) | 0x40
	u[8] = (u[8] & 0x3f) | 0x80
	return u
}

// v5 computes SHA-1(namespace || name) and stamps version 5 and the RFC variant.
@(require_results)
v5 :: proc(ns: Uuid, name: []u8) -> Uuid {
	digest: [20]u8
	ctx: hash.Context
	ns_bytes := ns
	hash.init(&ctx, .Insecure_SHA1)
	hash.update(&ctx, ns_bytes[:])
	hash.update(&ctx, name)
	hash.final(&ctx, digest[:])

	u: Uuid
	copy(u[:], digest[:16])
	u[6] = (u[6] & 0x0f) | 0x50
	u[8] = (u[8] & 0x3f) | 0x80
	return u
}

@(private, require_results)
compose_v7 :: proc(unix_ms: u64, seq: u16, rand_bytes: [10]u8) -> Uuid {
	// Load rand_bytes[2:10] as big-endian from a local copy; the 8-byte
	// unaligned window fits its 10 bytes and is used immediately.
	rb := rand_bytes
	tail_raw := u64(intrinsics.unaligned_load((^u64be)(&rb[2])))
	tail := (tail_raw & 0x3fff_ffff_ffff_ffff) | 0x8000_0000_0000_0000
	head := (unix_ms << 16) | u64(0x7000 | (seq & 0x0fff))
	return transmute(Uuid)u128be((u128(head) << 64) | u128(tail))
}

// v7_from_bytes builds a v7 UUID from Unix milliseconds and ten entropy bytes.
@(require_results)
v7_from_bytes :: proc(unix_ms: u64, rand_bytes: [10]u8) -> (Uuid, Error) {
	if unix_ms >= MAX_UNIX_MS {
		return Uuid{}, .Clock_Overflow
	}
	seq := (u16(rand_bytes[0]) << 8 | u16(rand_bytes[1])) & 0x0fff
	return compose_v7(unix_ms, seq, rand_bytes), .None
}

// v7_gen_next returns the next strictly monotonic v7 UUID for unix_ms.
@(require_results)
v7_gen_next :: proc(g: ^V7_Generator, unix_ms: u64, rand_bytes: [10]u8) -> (Uuid, Error) {
	if !g.has_last || unix_ms > g.last_ms {
		if unix_ms >= MAX_UNIX_MS {
			return Uuid{}, .Clock_Overflow
		}
		g.last_ms = unix_ms
		g.seq = (u16(rand_bytes[0]) << 8 | u16(rand_bytes[1])) & 0x0fff
		g.has_last = true
		return compose_v7(g.last_ms, g.seq, rand_bytes), .None
	}
	if g.seq == 0x0fff {
		if g.last_ms + 1 >= MAX_UNIX_MS {
			return Uuid{}, .Clock_Overflow
		}
		g.last_ms += 1
		g.seq = 0
	} else {
		g.seq += 1
	}
	return compose_v7(g.last_ms, g.seq, rand_bytes), .None
}

// v8 stamps RFC 9562 version 8 and the RFC variant onto custom bytes.
@(require_results)
v8 :: proc(custom: [16]u8) -> Uuid {
	u := custom
	u[6] = (u[6] & 0x0f) | 0x80
	u[8] = (u[8] & 0x3f) | 0x80
	return u
}
