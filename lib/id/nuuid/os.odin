// Native OS helpers: CSPRNG entropy and current Unix time via core:time.
#+build !js
#+build !freestanding
package nuuid

import "core:crypto"
import "core:time"

@(private, require_results)
now_unix_ms :: proc() -> u64 {
	ns := time.to_unix_nanoseconds(time.now())
	if ns <= 0 {
		return 0
	}
	return u64(ns / 1_000_000)
}

// new_v4 returns a random RFC 9562 version 4 UUID.
@(require_results)
new_v4 :: proc() -> Uuid {
	entropy: [16]u8
	crypto.rand_bytes(entropy[:])
	return v4_from_bytes(entropy)
}

// new_v7 returns a random RFC 9562 version 7 UUID with the current Unix ms.
@(require_results)
new_v7 :: proc() -> (Uuid, Error) {
	entropy: [10]u8
	crypto.rand_bytes(entropy[:])
	return v7_from_bytes(now_unix_ms(), entropy)
}

// v7_gen_new returns the next monotonic v7 UUID with the current Unix ms.
@(require_results)
v7_gen_new :: proc(g: ^V7_Generator) -> (Uuid, Error) {
	entropy: [10]u8
	crypto.rand_bytes(entropy[:])
	return v7_gen_next(g, now_unix_ms(), entropy)
}
