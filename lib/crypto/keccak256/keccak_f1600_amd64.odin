#+build amd64

package keccak256

import "base:intrinsics"
import "core:crypto"

// Round constants for Keccak-f[1600] (FIPS 202 / Ethereum Keccak).
@(private, rodata)
round_constants := [24]u64{
	0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000,
	0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
	0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
	0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003,
	0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
	0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
}

// Workspace: lanes 0..24 are the second state buffer, lane 25 the round end.
@(private)
Keccak_Workspace :: [26]u64

// keccak_f1600_asm runs 24 rounds (two unrolled per loop) between st and the
// second buffer, converting back to st. Lanes use lane complementing (1,2,8,
// 12,17,20 inverted); p0..p4 hold C then one rho/pi plane, d0..d4 hold theta D,
// and tmp is the chi working lane. Callers keep internal complemented lanes.
@(private)
keccak_f1600_asm :: asm(st, ws, rc_in: ^u64) -> (rc: ^u64) [
	rc_in -> rc,
	p0: u64,
	p1: u64,
	p2: u64,
	p3: u64,
	p4: u64,
	d0: u64,
	d1: u64,
	d2: u64,
	d3: u64,
	d4: u64,
	tmp: u64,
	#clobber %flags,
	#clobber memory,
] {
	mov tmp, rc
	add tmp, 192
	mov [ws + 200], tmp
#align 16
.rounds:
	// round A: st -> ws
	mov d4, [st + 0]
	mov p0, [st + 8]
	mov d1, [st + 16]
	mov d2, [st + 24]
	mov d3, [st + 32]
	xor d4, [st + 40]
	xor p0, [st + 48]
	xor d1, [st + 56]
	xor d2, [st + 64]
	xor d3, [st + 72]
	xor d4, [st + 80]
	xor p0, [st + 88]
	xor d1, [st + 96]
	xor d2, [st + 104]
	xor d3, [st + 112]
	xor d4, [st + 120]
	xor p0, [st + 128]
	xor d1, [st + 136]
	xor d2, [st + 144]
	xor d3, [st + 152]
	xor d4, [st + 160]
	xor p0, [st + 168]
	xor d1, [st + 176]
	xor d2, [st + 184]
	xor d3, [st + 192]
	mov d0, p0
	rol d0, 1
	xor d0, d3
	rol d3, 1
	xor d3, d1
	rol d1, 1
	xor d1, d4
	rol d4, 1
	xor d4, d2
	rol d2, 1
	xor d2, p0
	// plane 0
	mov p0, d0
	mov p1, d1
	mov p2, d2
	mov p3, d3
	mov p4, d4
	xor p0, [st + 0]
	xor p1, [st + 48]
	xor p2, [st + 96]
	xor p3, [st + 144]
	xor p4, [st + 192]
	rol p1, 44
	rol p2, 43
	rol p3, 21
	rol p4, 14
	mov tmp, p1
	or tmp, p2
	xor tmp, p0
	xor tmp, [rc + 0]
	mov [ws + 0], tmp
	mov tmp, p3
	and tmp, p4
	xor tmp, p2
	mov [ws + 16], tmp
	not p2
	or p2, p3
	xor p2, p1
	mov [ws + 8], p2
	and p1, p0
	xor p1, p4
	mov [ws + 32], p1
	or p4, p0
	xor p4, p3
	mov [ws + 24], p4
	// plane 1
	mov p0, d3
	mov p1, d4
	mov p2, d0
	mov p3, d1
	mov p4, d2
	xor p0, [st + 24]
	xor p1, [st + 72]
	xor p2, [st + 80]
	xor p3, [st + 128]
	xor p4, [st + 176]
	rol p0, 28
	rol p1, 20
	rol p2, 3
	rol p3, 45
	rol p4, 61
	mov tmp, p1
	or tmp, p2
	xor tmp, p0
	mov [ws + 40], tmp
	mov tmp, p2
	and tmp, p3
	xor tmp, p1
	mov [ws + 48], tmp
	and p1, p0
	xor p1, p4
	mov [ws + 72], p1
	or p0, p4
	xor p0, p3
	mov [ws + 64], p0
	not p4
	or p4, p3
	xor p4, p2
	mov [ws + 56], p4
	// plane 2
	mov p0, d1
	mov p1, d2
	mov p2, d3
	mov p3, d4
	mov p4, d0
	xor p0, [st + 8]
	xor p1, [st + 56]
	xor p2, [st + 104]
	xor p3, [st + 152]
	xor p4, [st + 160]
	rol p0, 1
	rol p1, 6
	rol p2, 25
	rol p3, 8
	rol p4, 18
	mov tmp, p1
	or tmp, p2
	xor tmp, p0
	mov [ws + 80], tmp
	mov tmp, p2
	and tmp, p3
	xor tmp, p1
	mov [ws + 88], tmp
	and p1, p0
	xor p1, p4
	mov [ws + 112], p1
	not p3
	or p0, p4
	xor p0, p3
	mov [ws + 104], p0
	and p3, p4
	xor p3, p2
	mov [ws + 96], p3
	// plane 3
	mov p0, d4
	mov p1, d0
	mov p2, d1
	mov p3, d2
	mov p4, d3
	xor p0, [st + 32]
	xor p1, [st + 40]
	xor p2, [st + 88]
	xor p3, [st + 136]
	xor p4, [st + 184]
	rol p0, 27
	rol p1, 36
	rol p2, 10
	rol p3, 15
	rol p4, 56
	mov tmp, p1
	and tmp, p2
	xor tmp, p0
	mov [ws + 120], tmp
	mov tmp, p2
	or tmp, p3
	xor tmp, p1
	mov [ws + 128], tmp
	or p1, p0
	xor p1, p4
	mov [ws + 152], p1
	not p3
	and p0, p4
	xor p0, p3
	mov [ws + 144], p0
	or p3, p4
	xor p3, p2
	mov [ws + 136], p3
	// plane 4
	xor d2, [st + 16]
	xor d3, [st + 64]
	xor d4, [st + 112]
	xor d0, [st + 120]
	xor d1, [st + 168]
	rol d2, 62
	rol d3, 55
	rol d4, 39
	rol d0, 41
	rol d1, 2
	mov tmp, d0
	and tmp, d1
	xor tmp, d4
	mov [ws + 176], tmp
	mov tmp, d2
	and tmp, d3
	xor tmp, d1
	mov [ws + 192], tmp
	or d1, d2
	xor d1, d0
	mov [ws + 184], d1
	not d3
	or d0, d4
	xor d0, d3
	mov [ws + 168], d0
	and d3, d4
	xor d3, d2
	mov [ws + 160], d3
	// round B: ws -> st
	mov d4, [ws + 0]
	mov p0, [ws + 8]
	mov d1, [ws + 16]
	mov d2, [ws + 24]
	mov d3, [ws + 32]
	xor d4, [ws + 40]
	xor p0, [ws + 48]
	xor d1, [ws + 56]
	xor d2, [ws + 64]
	xor d3, [ws + 72]
	xor d4, [ws + 80]
	xor p0, [ws + 88]
	xor d1, [ws + 96]
	xor d2, [ws + 104]
	xor d3, [ws + 112]
	xor d4, [ws + 120]
	xor p0, [ws + 128]
	xor d1, [ws + 136]
	xor d2, [ws + 144]
	xor d3, [ws + 152]
	xor d4, [ws + 160]
	xor p0, [ws + 168]
	xor d1, [ws + 176]
	xor d2, [ws + 184]
	xor d3, [ws + 192]
	mov d0, p0
	rol d0, 1
	xor d0, d3
	rol d3, 1
	xor d3, d1
	rol d1, 1
	xor d1, d4
	rol d4, 1
	xor d4, d2
	rol d2, 1
	xor d2, p0
	// plane 0
	mov p0, d0
	mov p1, d1
	mov p2, d2
	mov p3, d3
	mov p4, d4
	xor p0, [ws + 0]
	xor p1, [ws + 48]
	xor p2, [ws + 96]
	xor p3, [ws + 144]
	xor p4, [ws + 192]
	rol p1, 44
	rol p2, 43
	rol p3, 21
	rol p4, 14
	mov tmp, p1
	or tmp, p2
	xor tmp, p0
	xor tmp, [rc + 8]
	mov [st + 0], tmp
	mov tmp, p3
	and tmp, p4
	xor tmp, p2
	mov [st + 16], tmp
	not p2
	or p2, p3
	xor p2, p1
	mov [st + 8], p2
	and p1, p0
	xor p1, p4
	mov [st + 32], p1
	or p4, p0
	xor p4, p3
	mov [st + 24], p4
	// plane 1
	mov p0, d3
	mov p1, d4
	mov p2, d0
	mov p3, d1
	mov p4, d2
	xor p0, [ws + 24]
	xor p1, [ws + 72]
	xor p2, [ws + 80]
	xor p3, [ws + 128]
	xor p4, [ws + 176]
	rol p0, 28
	rol p1, 20
	rol p2, 3
	rol p3, 45
	rol p4, 61
	mov tmp, p1
	or tmp, p2
	xor tmp, p0
	mov [st + 40], tmp
	mov tmp, p2
	and tmp, p3
	xor tmp, p1
	mov [st + 48], tmp
	and p1, p0
	xor p1, p4
	mov [st + 72], p1
	or p0, p4
	xor p0, p3
	mov [st + 64], p0
	not p4
	or p4, p3
	xor p4, p2
	mov [st + 56], p4
	// plane 2
	mov p0, d1
	mov p1, d2
	mov p2, d3
	mov p3, d4
	mov p4, d0
	xor p0, [ws + 8]
	xor p1, [ws + 56]
	xor p2, [ws + 104]
	xor p3, [ws + 152]
	xor p4, [ws + 160]
	rol p0, 1
	rol p1, 6
	rol p2, 25
	rol p3, 8
	rol p4, 18
	mov tmp, p1
	or tmp, p2
	xor tmp, p0
	mov [st + 80], tmp
	mov tmp, p2
	and tmp, p3
	xor tmp, p1
	mov [st + 88], tmp
	and p1, p0
	xor p1, p4
	mov [st + 112], p1
	not p3
	or p0, p4
	xor p0, p3
	mov [st + 104], p0
	and p3, p4
	xor p3, p2
	mov [st + 96], p3
	// plane 3
	mov p0, d4
	mov p1, d0
	mov p2, d1
	mov p3, d2
	mov p4, d3
	xor p0, [ws + 32]
	xor p1, [ws + 40]
	xor p2, [ws + 88]
	xor p3, [ws + 136]
	xor p4, [ws + 184]
	rol p0, 27
	rol p1, 36
	rol p2, 10
	rol p3, 15
	rol p4, 56
	mov tmp, p1
	and tmp, p2
	xor tmp, p0
	mov [st + 120], tmp
	mov tmp, p2
	or tmp, p3
	xor tmp, p1
	mov [st + 128], tmp
	or p1, p0
	xor p1, p4
	mov [st + 152], p1
	not p3
	and p0, p4
	xor p0, p3
	mov [st + 144], p0
	or p3, p4
	xor p3, p2
	mov [st + 136], p3
	// plane 4
	xor d2, [ws + 16]
	xor d3, [ws + 64]
	xor d4, [ws + 112]
	xor d0, [ws + 120]
	xor d1, [ws + 168]
	rol d2, 62
	rol d3, 55
	rol d4, 39
	rol d0, 41
	rol d1, 2
	mov tmp, d0
	and tmp, d1
	xor tmp, d4
	mov [st + 176], tmp
	mov tmp, d2
	and tmp, d3
	xor tmp, d1
	mov [st + 192], tmp
	or d1, d2
	xor d1, d0
	mov [st + 184], d1
	not d3
	or d0, d4
	xor d0, d3
	mov [st + 168], d0
	and d3, d4
	xor d3, d2
	mov [st + 160], d3
	add rc, 16
	cmp rc, [ws + 200]:u64
	jb .rounds
}

// keccak_toggle_asm inverts the six complemented lanes in place.
@(private)
keccak_toggle_asm :: asm(st: ^u64) [
	#clobber memory,
] {
	not [st + 8]:u64
	not [st + 16]:u64
	not [st + 64]:u64
	not [st + 96]:u64
	not [st + 136]:u64
	not [st + 160]:u64
}

// keccak_toggle inverts the six complemented lanes in place.
@(private)
keccak_toggle :: #force_no_inline proc "contextless" (st: ^[25]u64) #no_bounds_check {
	keccak_toggle_asm(&st[0])
}

// keccak_permute_internal runs the permutation on internal complemented lanes.
@(private)
keccak_permute_internal :: #force_no_inline proc "contextless" (st: ^[25]u64, ws: ^Keccak_Workspace) #no_bounds_check {
	_ = keccak_f1600_asm(&st[0], &ws[0], &round_constants[0])
}

// keccak_permute_with runs the permutation on plain lanes using ws as scratch.
@(private)
keccak_permute_with :: #force_inline proc "contextless" (st: ^[25]u64, ws: ^Keccak_Workspace) #no_bounds_check {
	keccak_toggle(st)
	keccak_permute_internal(st, ws)
	keccak_toggle(st)
}

// keccak_absorb_blocks absorbs every whole block at the start of data into st
// and returns the tail; lanes are complemented once around the whole batch.
@(private)
keccak_absorb_blocks :: #force_no_inline proc "contextless" (st: ^[25]u64, data: []u8, ws: ^Keccak_Workspace) -> []u8 #no_bounds_check {
	if len(data) < BLOCK_SIZE {
		return data
	}
	keccak_toggle(st)
	d := data
	for len(d) >= BLOCK_SIZE {
		// d has >= BLOCK_SIZE bytes: the 136-byte unaligned load is in bounds.
		block := intrinsics.unaligned_load((^[17]u64)(raw_data(d)))
		for i in 0 ..< 17 {
			st[i] ~= block[i]
		}
		d = d[BLOCK_SIZE:]
		keccak_permute_internal(st, ws)
	}
	keccak_toggle(st)
	return d
}

// keccak_f1600 applies the 24-round Keccak-f[1600] permutation to plain lanes.
@(private)
keccak_f1600 :: #force_no_inline proc "contextless" (st: ^[25]u64) #no_bounds_check {
	// ws is left uninitialized: the asm writes ws[25] before reading it and round
	// A writes ws[0..24] before round B reads them, then the workspace is wiped.
	ws: Keccak_Workspace = ---
	keccak_permute_with(st, &ws)
	crypto.zero_explicit(&ws, size_of(Keccak_Workspace))
}
