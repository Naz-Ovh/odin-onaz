#+build !amd64

package keccak256

// Keccak-f[1600] with XKCP's lane complementing (lanes 1, 2, 8, 12, 17 and 20 are
// inverted inside the permutation) and its 8-NOT chi. Rounds work in place: the
// rho/pi cycle runs through one temporary lane and four rounds are unrolled, so
// no state is copied between rounds. The caller's state stays plain lanes.

import "core:encoding/endian"
import "core:math/bits"

@(private, rodata)
round_constants := [24]u64{
	0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000,
	0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
	0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
	0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003,
	0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
	0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
}

// Keccak_Workspace is empty on non-amd64 targets; their permutation is in place.
@(private)
Keccak_Workspace :: struct{}

// keccak_permute_with permutes plain lanes with the in-place Odin permutation.
@(private)
keccak_permute_with :: #force_inline proc "contextless" (st: ^[25]u64, _: ^Keccak_Workspace) {
	keccak_f1600(st)
}

// keccak_absorb_blocks absorbs every whole block at the start of data into st
// and returns the tail; ws is unused because the permutation is in place.
@(private)
keccak_absorb_blocks :: proc "contextless" (st: ^[25]u64, data: []u8, _: ^Keccak_Workspace) -> []u8 #no_bounds_check {
	d := data
	for len(d) >= BLOCK_SIZE {
		for i in 0 ..< 17 {
			st[i] ~= endian.unchecked_get_u64le(d[i * 8:])
		}
		d = d[BLOCK_SIZE:]
		keccak_f1600(st)
	}
	return d
}

// keccak_f1600 applies the 24-round Keccak-f[1600] permutation to st.
// #no_bounds_check proof: every st index is a literal 0..24 and every
// round_constants index is blk*4+u in 0..<24, so all accesses are in bounds.
@(private)
keccak_f1600 :: proc "contextless" (st: ^[25]u64) #no_bounds_check {
	a0 := st[0]
	a1 := ~st[1]
	a2 := ~st[2]
	a3 := st[3]
	a4 := st[4]
	a5 := st[5]
	a6 := st[6]
	a7 := st[7]
	a8 := ~st[8]
	a9 := st[9]
	a10 := st[10]
	a11 := st[11]
	a12 := ~st[12]
	a13 := st[13]
	a14 := st[14]
	a15 := st[15]
	a16 := st[16]
	a17 := ~st[17]
	a18 := st[18]
	a19 := st[19]
	a20 := ~st[20]
	a21 := st[21]
	a22 := st[22]
	a23 := st[23]
	a24 := st[24]
	c0, d0: u64
	c1, d1: u64
	c2, d2: u64
	c3, d3: u64
	c4, d4: u64
	vtmp, vnext: u64
	t0: u64
	t1: u64
	t2: u64
	t3: u64
	t4: u64
	for blk in 0 ..< 6 {
		#unroll for u in 0 ..< 4 {
			c0 = a0 ~ a5 ~ a10 ~ a15 ~ a20
			c1 = a1 ~ a6 ~ a11 ~ a16 ~ a21
			c2 = a2 ~ a7 ~ a12 ~ a17 ~ a22
			c3 = a3 ~ a8 ~ a13 ~ a18 ~ a23
			c4 = a4 ~ a9 ~ a14 ~ a19 ~ a24
			d0 = c4 ~ bits.rotate_left64(c1, 1)
			d1 = c0 ~ bits.rotate_left64(c2, 1)
			d2 = c1 ~ bits.rotate_left64(c3, 1)
			d3 = c2 ~ bits.rotate_left64(c4, 1)
			d4 = c3 ~ bits.rotate_left64(c0, 1)
			a0 ~= d0
			vtmp = a1 ~ d1
			vnext = a10 ~ d0
			a10 = bits.rotate_left64(vtmp, 1)
			vtmp = vnext
			vnext = a7 ~ d2
			a7 = bits.rotate_left64(vtmp, 3)
			vtmp = vnext
			vnext = a11 ~ d1
			a11 = bits.rotate_left64(vtmp, 6)
			vtmp = vnext
			vnext = a17 ~ d2
			a17 = bits.rotate_left64(vtmp, 10)
			vtmp = vnext
			vnext = a18 ~ d3
			a18 = bits.rotate_left64(vtmp, 15)
			vtmp = vnext
			vnext = a3 ~ d3
			a3 = bits.rotate_left64(vtmp, 21)
			vtmp = vnext
			vnext = a5 ~ d0
			a5 = bits.rotate_left64(vtmp, 28)
			vtmp = vnext
			vnext = a16 ~ d1
			a16 = bits.rotate_left64(vtmp, 36)
			vtmp = vnext
			vnext = a8 ~ d3
			a8 = bits.rotate_left64(vtmp, 45)
			vtmp = vnext
			vnext = a21 ~ d1
			a21 = bits.rotate_left64(vtmp, 55)
			vtmp = vnext
			vnext = a24 ~ d4
			a24 = bits.rotate_left64(vtmp, 2)
			vtmp = vnext
			vnext = a4 ~ d4
			a4 = bits.rotate_left64(vtmp, 14)
			vtmp = vnext
			vnext = a15 ~ d0
			a15 = bits.rotate_left64(vtmp, 27)
			vtmp = vnext
			vnext = a23 ~ d3
			a23 = bits.rotate_left64(vtmp, 41)
			vtmp = vnext
			vnext = a19 ~ d4
			a19 = bits.rotate_left64(vtmp, 56)
			vtmp = vnext
			vnext = a13 ~ d3
			a13 = bits.rotate_left64(vtmp, 8)
			vtmp = vnext
			vnext = a12 ~ d2
			a12 = bits.rotate_left64(vtmp, 25)
			vtmp = vnext
			vnext = a2 ~ d2
			a2 = bits.rotate_left64(vtmp, 43)
			vtmp = vnext
			vnext = a20 ~ d0
			a20 = bits.rotate_left64(vtmp, 62)
			vtmp = vnext
			vnext = a14 ~ d4
			a14 = bits.rotate_left64(vtmp, 18)
			vtmp = vnext
			vnext = a22 ~ d2
			a22 = bits.rotate_left64(vtmp, 39)
			vtmp = vnext
			vnext = a9 ~ d4
			a9 = bits.rotate_left64(vtmp, 61)
			vtmp = vnext
			vnext = a6 ~ d1
			a6 = bits.rotate_left64(vtmp, 20)
			vtmp = vnext
			a1 = bits.rotate_left64(vtmp, 44)
			t0 = a0
			t1 = a1
			t2 = a2
			t3 = a3
			t4 = a4
			a0 = t0 ~ (t1 | t2)
			a1 = t1 ~ ((~t2) | t3)
			a2 = t2 ~ (t3 & t4)
			a3 = t3 ~ (t4 | t0)
			a4 = t4 ~ (t0 & t1)
			t0 = a5
			t1 = a6
			t2 = a7
			t3 = a8
			t4 = a9
			a5 = t0 ~ (t1 | t2)
			a6 = t1 ~ (t2 & t3)
			a7 = t2 ~ (t3 | (~t4))
			a8 = t3 ~ (t4 | t0)
			a9 = t4 ~ (t0 & t1)
			t0 = a10
			t1 = a11
			t2 = a12
			t3 = a13
			t4 = a14
			a10 = t0 ~ (t1 | t2)
			a11 = t1 ~ (t2 & t3)
			a12 = t2 ~ ((~t3) & t4)
			a13 = (~t3) ~ (t4 | t0)
			a14 = t4 ~ (t0 & t1)
			t0 = a15
			t1 = a16
			t2 = a17
			t3 = a18
			t4 = a19
			a15 = t0 ~ (t1 & t2)
			a16 = t1 ~ (t2 | t3)
			a17 = t2 ~ ((~t3) | t4)
			a18 = (~t3) ~ (t4 & t0)
			a19 = t4 ~ (t0 | t1)
			t0 = a20
			t1 = a21
			t2 = a22
			t3 = a23
			t4 = a24
			a20 = t0 ~ ((~t1) & t2)
			a21 = (~t1) ~ (t2 | t3)
			a22 = t2 ~ (t3 & t4)
			a23 = t3 ~ (t4 | t0)
			a24 = t4 ~ (t0 & t1)
			a0 ~= round_constants[blk * 4 + u]
		}
	}
	st[0] = a0
	st[1] = ~a1
	st[2] = ~a2
	st[3] = a3
	st[4] = a4
	st[5] = a5
	st[6] = a6
	st[7] = a7
	st[8] = ~a8
	st[9] = a9
	st[10] = a10
	st[11] = a11
	st[12] = ~a12
	st[13] = a13
	st[14] = a14
	st[15] = a15
	st[16] = a16
	st[17] = ~a17
	st[18] = a18
	st[19] = a19
	st[20] = ~a20
	st[21] = a21
	st[22] = a22
	st[23] = a23
	st[24] = a24
}
