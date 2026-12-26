package keccak256

import "core:crypto/legacy/keccak"
import "core:testing"

@(private)
legacy_hash :: proc(data: []u8) -> [32]u8 {
	ctx: keccak.Context
	keccak.init_256(&ctx)
	keccak.update(&ctx, data)
	out: [32]u8
	keccak.final(&ctx, out[:])
	return out
}

@(private)
hex_digest :: proc(d: Digest) -> [64]u8 {
	digits := "0123456789abcdef"
	out: [64]u8
	for b, i in d {
		out[2 * i] = digits[b >> 4]
		out[2 * i + 1] = digits[b & 0x0f]
	}
	return out
}

@(test)
test_keccak256_vectors :: proc(t: ^testing.T) {
	empty := hash(nil)
	eh := hex_digest(empty)
	testing.expect_value(t, string(eh[:]), "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470")
	abc := hash(transmute([]u8)string("abc"))
	ah := hex_digest(abc)
	testing.expect_value(t, string(ah[:]), "4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45")
	sel := hash(transmute([]u8)string("transfer(address,uint256)"))
	sh := hex_digest(sel)
	testing.expect_value(t, string(sh[:]), "a9059cbb2ab09eb219583f4a59a5d0623ade346d962bcd4e46b11da047c9049b")
	multi := hash_multi(transmute([]u8)string("transfer(address,"), transmute([]u8)string("uint256)"))
	testing.expect(t, multi == sel)
	testing.expect(t, hash_multi() == empty)
}

@(test)
test_keccak256_matches_legacy :: proc(t: ^testing.T) {
	buf: [600]u8
	for &b, i in buf {
		b = u8(i * 31 + 7)
	}
	for n in 0 ..= len(buf) {
		want := legacy_hash(buf[:n])
		testing.expect(t, hash(buf[:n]) == want)
		// Streaming split at an awkward point, plus byte-at-a-time.
		split := n / 3
		ctx: Context
		update(&ctx, buf[:split])
		update(&ctx, buf[split:n])
		got: Digest
		final(&ctx, &got)
		testing.expect(t, got == want)
	}
}

@(test)
test_keccak256_streaming_and_zero_init :: proc(t: ^testing.T) {
	buf: [300]u8
	for &b, i in buf {
		b = u8(i * 13 + 5)
	}
	want := hash(buf[:])
	// Zero value is a valid Context; no init call needed.
	ctx: Context
	for i in 0 ..< len(buf) {
		update(&ctx, buf[i:i + 1])
	}
	got: Digest
	final(&ctx, &got)
	testing.expect(t, got == want)
	// final wiped the Context, so it is a fresh zero value and can hash
	// another message directly.
	testing.expect_value(t, ctx.pos, 0)
	testing.expect(t, ctx.st == [25]u64{})
	update(&ctx, transmute([]u8)string("abc"))
	final(&ctx, &got)
	testing.expect(t, got == hash(transmute([]u8)string("abc")))
	// init also works on a reused context and wipes stale state.
	update(&ctx, buf[:])
	init(&ctx)
	testing.expect_value(t, ctx.pos, 0)
	testing.expect(t, ctx.st == [25]u64{})
	update(&ctx, buf[:10])
	final(&ctx, &got)
	testing.expect(t, got == hash(buf[:10]))
	// A chunked message that ends exactly on the 136-byte rate boundary
	// through the unaligned byte path must still equal the one-shot hash.
	ctx2: Context
	update(&ctx2, buf[:129])
	update(&ctx2, buf[129:136])
	final(&ctx2, &got)
	testing.expect(t, got == hash(buf[:136]))
	ctx3: Context
	update(&ctx3, buf[:135])
	update(&ctx3, buf[135:136])
	final(&ctx3, &got)
	testing.expect(t, got == hash(buf[:136]))
	// final with nil out still wipes state.
	update(&ctx, buf[:])
	final(&ctx, nil)
	testing.expect(t, ctx.st == [25]u64{})
	// nil guards are safe.
	update(nil, buf[:])
	final(nil, &got)
}

@(private)
reference_round_constants := [24]u64{
	0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000,
	0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
	0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
	0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003,
	0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
	0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
}

// Rotation offsets indexed by x + 5*y.
@(private)
reference_rotations := [25]int{
	0, 1, 62, 28, 27,
	36, 44, 6, 55, 20,
	3, 10, 43, 25, 39,
	41, 45, 15, 21, 8,
	18, 2, 61, 56, 14,
}

@(private)
reference_rotate_left :: proc(x: u64, n: int) -> u64 {
	if n == 0 {
		return x
	}
	return (x << uint(n)) | (x >> uint(64 - n))
}

// reference_f1600 is a plain textbook Keccak-f[1600] permutation (no lane
// complementing) used only to cross-check the package permutation.
@(private)
reference_f1600 :: proc(st: ^[25]u64) {
	a := st^
	c: [5]u64
	d: [5]u64
	b: [25]u64
	for rnd in 0 ..< 24 {
		for x in 0 ..< 5 {
			c[x] = a[x] ~ a[x + 5] ~ a[x + 10] ~ a[x + 15] ~ a[x + 20]
		}
		for x in 0 ..< 5 {
			d[x] = c[(x + 4) % 5] ~ reference_rotate_left(c[(x + 1) % 5], 1)
		}
		for y in 0 ..< 5 {
			for x in 0 ..< 5 {
				b[y + 5 * ((2 * x + 3 * y) % 5)] =
					reference_rotate_left(a[x + 5 * y] ~ d[x], reference_rotations[x + 5 * y])
			}
		}
		for y in 0 ..< 5 {
			for x in 0 ..< 5 {
				a[x + 5 * y] = b[x + 5 * y] ~ ((~b[(x + 1) % 5 + 5 * y]) & b[(x + 2) % 5 + 5 * y])
			}
		}
		a[0] ~= reference_round_constants[rnd]
	}
	st^ = a
}

@(private)
reference_next_u64 :: proc(x: u64) -> u64 {
	z := x ~ (x >> 30)
	z *= 0xbf58476d1ce4e5b9
	z = z ~ (z >> 27)
	z *= 0x94d049bb133111eb
	return z ~ (z >> 31)
}

@(test)
test_keccak_f1600_matches_reference :: proc(t: ^testing.T) {
	zero: [25]u64
	got := zero
	want := zero
	keccak_f1600(&got)
	reference_f1600(&want)
	testing.expect(t, got == want)

	ones: [25]u64
	for &v in ones {
		v = ~u64(0)
	}
	got = ones
	want = ones
	keccak_f1600(&got)
	reference_f1600(&want)
	testing.expect(t, got == want)

	state: [25]u64
	rng: u64 = 0x9e3779b97f4a7c15
	for &v in state {
		rng = reference_next_u64(rng + 0x9e3779b97f4a7c15)
		v = rng
	}
	got = state
	want = state
	ok := true
	for _ in 0 ..< 10000 {
		keccak_f1600(&got)
		reference_f1600(&want)
		if got != want {
			ok = false
			break
		}
	}
	testing.expect(t, ok)
}

@(test)
test_keccak_f1600_live_registers :: proc(t: ^testing.T) {
	st: [25]u64
	live: [16]u64
	guard: [8]u64
	for i in 0 ..< len(live) {
		live[i] = u64(0x123456789abcdef0) ~ u64(i) * u64(0x9e3779b97f4a7c15)
	}
	for i in 0 ..< len(guard) {
		guard[i] = u64(0xfedcba9876543210) ~ u64(i) * u64(0x517cc1b727220a95)
	}
	live_before := live
	guard_before := guard
	ok := true
	for round in 0 ..< 8 {
		st[round] ~= u64(round) | (live[round] & 0xff)
		keccak_f1600(&st)
		if live != live_before || guard != guard_before {
			ok = false
			break
		}
		for i in 0 ..< len(live) {
			live[i] ~= st[i]
		}
		live_before = live
	}
	testing.expect(t, ok)
}

@(private)
bytes_are_zero :: proc(p: rawptr, n: int) -> bool {
	bytes := cast([^]u8)p
	for i in 0 ..< n {
		if bytes[i] != 0 {
			return false
		}
	}
	return true
}

@(test)
test_keccak_wipe_state :: proc(t: ^testing.T) {
	data: [300]u8
	for &b, i in data {
		b = u8(i * 17 + 3)
	}
	// hash: the same helper as hash wipes the combined Hasher struct.
	job: Hasher
	ptr := cast([^]u8)&job
	for i in 0 ..< size_of(Hasher) {
		ptr[i] = 0xaa
	}
	got := hash_job(data[:68], &job)
	testing.expect(t, got == hash(data[:68]))
	testing.expect(t, bytes_are_zero(&job, size_of(Hasher)))

	// hash_multi: the same helper as hash_multi wipes the combined struct.
	job = {}
	ptr = cast([^]u8)&job
	for i in 0 ..< size_of(Hasher) {
		ptr[i] = 0xaa
	}
	got = hash_multi_job(&job, data[:10], data[10:200])
	testing.expect(t, got == hash(data[:200]))
	testing.expect(t, got == hash_multi(data[:10], data[10:200]))
	testing.expect(t, bytes_are_zero(&job, size_of(Hasher)))

	// final: the same helper as final wipes ctx and workspace together.
	job = {}
	for i in 0 ..< size_of(Hasher) {
		ptr[i] = 0xaa
	}
	job.ctx = {}
	absorb_update(&job.ctx, data[:200], &job.ws)
	final_job(&job.ctx, &got, &job.ws)
	testing.expect(t, got == hash(data[:200]))
	testing.expect(t, bytes_are_zero(&job, size_of(Hasher)))

	// update: a batch that permuted wipes its workspace.
	job = {}
	for i in 0 ..< size_of(Hasher) {
		ptr[i] = 0xaa
	}
	job.ctx = {}
	update_job(&job.ctx, data[:], &job.ws)
	testing.expect(t, bytes_are_zero(&job.ws, size_of(Keccak_Workspace)))

	// Public final leaves the caller's Context a zero value.
	ctx: Context
	update(&ctx, data[:])
	final(&ctx, &got)
	testing.expect(t, bytes_are_zero(&ctx, size_of(Context)))
	testing.expect_value(t, ctx.pos, 0)
}
