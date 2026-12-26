package keccak256

// Ethereum Keccak-256 (original Keccak padding 0x01, not NIST SHA-3).
//
// The Context is streaming and has a valid zero value: a zero-initialised
// Context starts an empty message. init is therefore optional and only
// resets an existing Context. update absorbs arbitrary chunks. final pads
// the message, writes the digest, and wipes the whole Context with
// zero_explicit before returning, so key material never stays in memory and
// the Context is left as a valid zero value for a new message.

import "base:intrinsics"
import "core:crypto"
import "core:encoding/endian"

// DIGEST_SIZE is the Keccak-256 digest length in bytes.
DIGEST_SIZE :: 32

// BLOCK_SIZE is the Keccak-256 rate in bytes (1088 bits).
BLOCK_SIZE :: 136

// Digest is a 32-byte Keccak-256 digest.
Digest :: [DIGEST_SIZE]u8

// Context is the streaming Keccak-256 state. Its zero value is valid and
// represents an empty message; state is always plain little-endian lanes.
Context :: struct {
	st:  [25]u64,
	pos: int,
}

// Hasher holds a Context and its scratch workspace so hash and hash_multi
// can wipe both with one zero_explicit over one contiguous struct.
@(private)
Hasher :: struct {
	ctx: Context,
	ws:  Keccak_Workspace,
}

// zero_two wipes two regions with the same volatile zero and single memory
// fence as core:crypto.zero_explicit, without paying a second fence.
@(private)
zero_two :: proc "contextless" (a: rawptr, alen: int, b: rawptr, blen: int) {
	if alen > 0 {
		intrinsics.mem_zero_volatile(a, alen)
	}
	if blen > 0 {
		intrinsics.mem_zero_volatile(b, blen)
	}
	intrinsics.atomic_thread_fence(.Seq_Cst)
}

// init clears ctx to an empty message (a zero value is already valid).
init :: proc "contextless" (ctx: ^Context) {
	if ctx == nil {
		return
	}
	crypto.zero_explicit(ctx, size_of(Context))
}

// absorb_update absorbs data into ctx using ws for any permutation and
// returns whether a permutation ran (and therefore ws holds secret state).
@(private)
absorb_update :: proc "contextless" (ctx: ^Context, data: []u8, ws: ^Keccak_Workspace) -> bool #no_bounds_check {
	// #no_bounds_check proof: ctx.pos stays in 0..136; st is indexed by
	// pos >> 3 in 0..16, and whole-lane loads only happen if len(d) >= 8.
	d := data
	used := false
	if ctx.pos != 0 {
		for len(d) > 0 && ctx.pos < BLOCK_SIZE {
			if (ctx.pos & 7) == 0 && len(d) >= 8 {
				ctx.st[ctx.pos >> 3] ~= endian.unchecked_get_u64le(d[:8])
				ctx.pos += 8
				d = d[8:]
				continue
			}
			ctx.st[ctx.pos >> 3] ~= u64(d[0]) << uint((ctx.pos & 7) * 8)
			ctx.pos += 1
			d = d[1:]
		}
		if ctx.pos == BLOCK_SIZE {
			keccak_permute_with(&ctx.st, ws)
			ctx.pos = 0
			used = true
		}
		if len(d) == 0 {
			return used
		}
	}
	if len(d) >= BLOCK_SIZE {
		d = keccak_absorb_blocks(&ctx.st, d, ws)
		used = true
	}
	for len(d) >= 8 {
		ctx.st[ctx.pos >> 3] ~= endian.unchecked_get_u64le(d[:8])
		ctx.pos += 8
		d = d[8:]
	}
	for len(d) > 0 {
		ctx.st[ctx.pos >> 3] ~= u64(d[0]) << uint((ctx.pos & 7) * 8)
		ctx.pos += 1
		d = d[1:]
	}
	return used
}

// update_job absorbs data into ctx and wipes ws only if a permutation ran.
@(private)
update_job :: proc "contextless" (ctx: ^Context, data: []u8, ws: ^Keccak_Workspace) {
	used := absorb_update(ctx, data, ws)
	if used && size_of(Keccak_Workspace) > 0 {
		crypto.zero_explicit(ws, size_of(Keccak_Workspace))
	}
}

// update absorbs data into ctx, processing every complete 136-byte block.
// Chunks may split the message anywhere, including mid-lane or mid-block.
update :: proc "contextless" (ctx: ^Context, data: []u8) {
	if ctx == nil {
		return
	}
	// ws is uninitialized: any path that sets used ran the asm, which writes
	// ws[25] before reading it and ws[0..24] before round B reads them.
	ws: Keccak_Workspace = ---
	update_job(ctx, data, &ws)
}

// final_into pads ctx, writes the digest to out if non-nil, and leaves
// ctx's state unchanged for the caller to wipe.
@(private)
final_into :: proc "contextless" (ctx: ^Context, out: ^Digest, ws: ^Keccak_Workspace) #no_bounds_check {
	// #no_bounds_check proof: ctx.pos is in 0..<136, so pos >> 3 is in 0..16
	// and out has exactly 4 digest lanes (indices 0..<4).
	if out != nil {
		ctx.st[ctx.pos >> 3] ~= u64(0x01) << uint((ctx.pos & 7) * 8)
		ctx.st[16] ~= u64(0x80) << 56
		keccak_permute_with(&ctx.st, ws)
		for i in 0 ..< 4 {
			endian.unchecked_put_u64le(out[i * 8:], ctx.st[i])
		}
	}
}

// final_job pads, extracts the digest, and wipes ctx and ws with one fence.
@(private)
final_job :: proc "contextless" (ctx: ^Context, out: ^Digest, ws: ^Keccak_Workspace) {
	final_into(ctx, out, ws)
	zero_two(ctx, size_of(Context), ws, size_of(Keccak_Workspace))
}

// final pads and hashes the message, writes the 32-byte digest to out, and
// wipes ctx (leaving it a valid zero value). A nil out discards the digest
// but still wipes ctx; a nil ctx is ignored.
final :: proc "contextless" (ctx: ^Context, out: ^Digest) {
	if ctx == nil {
		return
	}
	// ws is uninitialized: final_into writes all workspace lanes through the
	// asm before any read if out is non-nil, and is overwritten here anyway.
	ws: Keccak_Workspace = ---
	final_job(ctx, out, &ws)
}

// hash_job hashes data using job and wipes job before returning.
@(private)
hash_job :: #force_inline proc "contextless" (data: []u8, job: ^Hasher) -> Digest #no_bounds_check {
	job.ctx = {}
	out: Digest
	if len(data) < BLOCK_SIZE {
		// Direct one-block path: pack the message and padding into zero state.
		// #no_bounds_check proof: len(data) < 136 means at most 16 whole lanes
		// plus one partial lane, and the padding lane index is at most 16.
		left := data
		lane := 0
		for len(left) >= 8 {
			job.ctx.st[lane] ~= endian.unchecked_get_u64le(left[:8])
			left = left[8:]
			lane += 1
		}
		if len(left) > 0 {
			word: u64
			if len(left) >= 1 { word |= u64(left[0]) }
			if len(left) >= 2 { word |= u64(left[1]) << 8 }
			if len(left) >= 3 { word |= u64(left[2]) << 16 }
			if len(left) >= 4 { word |= u64(left[3]) << 24 }
			if len(left) >= 5 { word |= u64(left[4]) << 32 }
			if len(left) >= 6 { word |= u64(left[5]) << 40 }
			if len(left) >= 7 { word |= u64(left[6]) << 48 }
			job.ctx.st[lane] ~= word
		}
		job.ctx.st[len(data) >> 3] ~= u64(0x01) << uint((len(data) & 7) * 8)
		job.ctx.st[16] ~= u64(0x80) << 56
		keccak_permute_with(&job.ctx.st, &job.ws)
		for i in 0 ..< 4 {
			endian.unchecked_put_u64le(out[i * 8:], job.ctx.st[i])
		}
	} else {
		absorb_update(&job.ctx, data, &job.ws)
		final_into(&job.ctx, &out, &job.ws)
	}
	crypto.zero_explicit(job, size_of(Hasher))
	return out
}

// hash returns the Keccak-256 digest of data in one call; the stack state
// is wiped before return.
@(require_results)
hash :: proc "contextless" (data: []u8) -> Digest {
	// job.ws is uninitialized; hash_job writes every workspace lane through the
	// asm before reading it and wipes the whole struct before returning.
	job: Hasher = ---
	return hash_job(data, &job)
}

// hash_multi_job hashes the concatenation of parts using job and wipes job.
@(private)
hash_multi_job :: proc "contextless" (job: ^Hasher, parts: ..[]u8) -> Digest {
	if len(parts) == 1 {
		return hash_job(parts[0], job)
	}
	job.ctx = {}
	for part in parts {
		absorb_update(&job.ctx, part, &job.ws)
	}
	out: Digest
	final_into(&job.ctx, &out, &job.ws)
	crypto.zero_explicit(job, size_of(Hasher))
	return out
}

// hash_multi returns the Keccak-256 digest of the concatenation of parts in
// order; it equals hash of the joined bytes.
@(require_results)
hash_multi :: proc "contextless" (parts: ..[]u8) -> Digest {
	// job.ws is uninitialized; hash_multi_job writes every workspace lane through
	// the asm before reading it and wipes the whole struct before returning.
	job: Hasher = ---
	return hash_multi_job(&job, ..parts)
}
