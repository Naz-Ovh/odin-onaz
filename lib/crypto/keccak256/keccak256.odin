package keccak256

// Ethereum Keccak-256 (original Keccak padding 0x01, not NIST SHA-3).
//
// The Context is streaming and has a valid zero value: a zero-initialised
// Context starts an empty message. init is therefore optional and only
// resets an existing Context. update absorbs arbitrary chunks. final pads
// the message, writes the digest, and wipes the whole Context with
// zero_explicit before returning, so key material never stays in memory and
// the Context is left as a valid zero value for a new message.

import "core:crypto"
import "core:encoding/endian"

// DIGEST_SIZE is the Keccak-256 digest length in bytes.
DIGEST_SIZE :: 32

// BLOCK_SIZE is the Keccak-256 rate in bytes (1088 bits).
BLOCK_SIZE :: 136

// Digest is a 32-byte Keccak-256 digest.
Digest :: [DIGEST_SIZE]u8

// Context is the streaming Keccak-256 state. Its zero value is valid and
// represents an empty message; state is always raw little-endian lanes.
Context :: struct {
	st:  [25]u64,
	pos: int,
}

// init clears ctx to an empty message (a zero value is already valid).
init :: proc "contextless" (ctx: ^Context) {
	if ctx == nil {
		return
	}
	crypto.zero_explicit(ctx, size_of(Context))
}

// update absorbs data into ctx, processing every complete 136-byte block.
// Chunks may split the message anywhere, including mid-lane or mid-block.
update :: proc "contextless" (ctx: ^Context, data: []u8) #no_bounds_check {
	if ctx == nil {
		return
	}
	// #no_bounds_check proof: ctx.pos stays in 0..<136; st is indexed by
	// pos >> 3 in 0..16, and whole-lane loads happen only when len(d) >= 8.
	d := data
	for len(d) > 0 {
		if ctx.pos == BLOCK_SIZE {
			keccak_f1600(&ctx.st)
			ctx.pos = 0
		}
		if (ctx.pos & 7) != 0 {
			ctx.st[ctx.pos >> 3] ~= u64(d[0]) << uint((ctx.pos & 7) * 8)
			ctx.pos += 1
			d = d[1:]
			continue
		}
		if len(d) < 8 {
			break
		}
		for len(d) >= 8 && ctx.pos < BLOCK_SIZE {
			ctx.st[ctx.pos >> 3] ~= endian.unchecked_get_u64le(d[:8])
			ctx.pos += 8
			d = d[8:]
		}
		if ctx.pos == BLOCK_SIZE {
			keccak_f1600(&ctx.st)
			ctx.pos = 0
		}
	}
	if ctx.pos == BLOCK_SIZE {
		keccak_f1600(&ctx.st)
		ctx.pos = 0
	}
	for len(d) > 0 {
		ctx.st[ctx.pos >> 3] ~= u64(d[0]) << uint((ctx.pos & 7) * 8)
		ctx.pos += 1
		d = d[1:]
		if ctx.pos == BLOCK_SIZE {
			keccak_f1600(&ctx.st)
			ctx.pos = 0
		}
	}
}

// final pads and hashes the message, writes the 32-byte digest to out, and
// wipes ctx (leaving it a valid zero value). A nil out discards the digest
// but still wipes ctx; a nil ctx is ignored.
final :: proc "contextless" (ctx: ^Context, out: ^Digest) #no_bounds_check {
	if ctx == nil {
		return
	}
	// #no_bounds_check proof: ctx.pos is in 0..<136, so pos >> 3 is in 0..16
	// and out has exactly 4 digest lanes (indices 0..<4).
	if out != nil {
		ctx.st[ctx.pos >> 3] ~= u64(0x01) << uint((ctx.pos & 7) * 8)
		ctx.st[16] ~= u64(0x80) << 56
		keccak_f1600(&ctx.st)
		for i in 0 ..< 4 {
			endian.unchecked_put_u64le(out[i * 8:], ctx.st[i])
		}
	}
	crypto.zero_explicit(ctx, size_of(Context))
}

// hash returns the Keccak-256 digest of data in one call; the stack state
// is wiped before return.
@(require_results)
hash :: proc "contextless" (data: []u8) -> Digest {
	ctx: Context
	update(&ctx, data)
	out: Digest
	final(&ctx, &out)
	return out
}

// hash_multi returns the Keccak-256 digest of the concatenation of parts in
// order; it equals hash of the joined bytes.
@(require_results)
hash_multi :: proc "contextless" (parts: ..[]u8) -> Digest {
	ctx: Context
	for part in parts {
		update(&ctx, part)
	}
	out: Digest
	final(&ctx, &out)
	return out
}
