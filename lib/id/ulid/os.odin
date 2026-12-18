// Native OS helpers: CSPRNG entropy and current Unix time via core:time.
#+build !js
#+build !freestanding
package ulid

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

// new returns a random ULID stamped with the current Unix millisecond.
@(require_results)
new :: proc() -> (Ulid, Error) {
	entropy_bytes: [10]u8
	crypto.rand_bytes(entropy_bytes[:])
	return from_parts(now_unix_ms(), entropy_bytes)
}

// gen_new returns the next monotonic ULID stamped with the current Unix millisecond.
@(require_results)
gen_new :: proc(g: ^Generator) -> (Ulid, Error) {
	entropy_bytes: [10]u8
	crypto.rand_bytes(entropy_bytes[:])
	return gen_next(g, now_unix_ms(), entropy_bytes)
}
