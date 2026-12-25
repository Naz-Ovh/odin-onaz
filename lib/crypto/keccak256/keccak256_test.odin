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
