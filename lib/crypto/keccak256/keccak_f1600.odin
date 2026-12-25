package keccak256

// Keccak-f[1600] 24-round permutation with XKCP's "bebigokimisa" lane
// complementing (lanes 1,2,8,12,17,20 are stored complemented while the
// permutation runs) and a fused theta/rho/pi write into B. The state seen
// by callers is plain little-endian lanes; conversion happens on entry and
// exit so a zero-initialised state is valid.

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

// keccak_f1600 applies the 24-round Keccak-f[1600] permutation to st.
// #no_bounds_check proof: every st index is a literal 0..24 and every
// round_constants index is blk in 0..<24, so all accesses are in bounds.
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
	b0: u64
	b1: u64
	b2: u64
	b3: u64
	b4: u64
	b5: u64
	b6: u64
	b7: u64
	b8: u64
	b9: u64
	b10: u64
	b11: u64
	b12: u64
	b13: u64
	b14: u64
	b15: u64
	b16: u64
	b17: u64
	b18: u64
	b19: u64
	b20: u64
	b21: u64
	b22: u64
	b23: u64
	b24: u64
	c0, d0: u64
	c1, d1: u64
	c2, d2: u64
	c3, d3: u64
	c4, d4: u64
	for blk in 0 ..< 24 {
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
		b0 = (a0 ~ d0)
		b10 = bits.rotate_left64(a1 ~ d1, 1)
		b20 = bits.rotate_left64(a2 ~ d2, 62)
		b5 = bits.rotate_left64(a3 ~ d3, 28)
		b15 = bits.rotate_left64(a4 ~ d4, 27)
		b16 = bits.rotate_left64(a5 ~ d0, 36)
		b1 = bits.rotate_left64(a6 ~ d1, 44)
		b11 = bits.rotate_left64(a7 ~ d2, 6)
		b21 = bits.rotate_left64(a8 ~ d3, 55)
		b6 = bits.rotate_left64(a9 ~ d4, 20)
		b7 = bits.rotate_left64(a10 ~ d0, 3)
		b17 = bits.rotate_left64(a11 ~ d1, 10)
		b2 = bits.rotate_left64(a12 ~ d2, 43)
		b12 = bits.rotate_left64(a13 ~ d3, 25)
		b22 = bits.rotate_left64(a14 ~ d4, 39)
		b23 = bits.rotate_left64(a15 ~ d0, 41)
		b8 = bits.rotate_left64(a16 ~ d1, 45)
		b18 = bits.rotate_left64(a17 ~ d2, 15)
		b3 = bits.rotate_left64(a18 ~ d3, 21)
		b13 = bits.rotate_left64(a19 ~ d4, 8)
		b14 = bits.rotate_left64(a20 ~ d0, 18)
		b24 = bits.rotate_left64(a21 ~ d1, 2)
		b9 = bits.rotate_left64(a22 ~ d2, 61)
		b19 = bits.rotate_left64(a23 ~ d3, 56)
		b4 = bits.rotate_left64(a24 ~ d4, 14)
		a0 = b0 ~ (b1 | b2)
		a1 = b1 ~ (~(b2 & ~b3))
		a2 = b2 ~ (b3 & b4)
		a3 = b3 ~ (b4 | b0)
		a4 = b4 ~ (b0 & b1)
		a5 = b5 ~ (b6 | b7)
		a6 = b6 ~ (b7 & b8)
		a7 = b7 ~ (b8 | ~b9)
		a8 = b8 ~ (b9 | b5)
		a9 = b9 ~ (b5 & b6)
		a10 = b10 ~ (b11 | b12)
		a11 = b11 ~ (b12 & b13)
		a12 = b12 ~ (~b13 & b14)
		a13 = b13 ~ (~(b14 | b10))
		a14 = b14 ~ (b10 & b11)
		a15 = b15 ~ (b16 & b17)
		a16 = b16 ~ (b17 | b18)
		a17 = b17 ~ (~(b18 & ~b19))
		a18 = b18 ~ (~(b19 & b15))
		a19 = b19 ~ (b15 | b16)
		a20 = b20 ~ (~b21 & b22)
		a21 = b21 ~ (~(b22 | b23))
		a22 = b22 ~ (b23 & b24)
		a23 = b23 ~ (b24 | b20)
		a24 = b24 ~ (b20 & b21)
		a0 ~= round_constants[blk]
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
