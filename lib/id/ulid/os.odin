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

// Rng_Pool buffers CSPRNG output to amortize system calls across ULID draws.
// The zero value is valid: pos counts unread bytes remaining in buf.
Rng_Pool :: struct {
	buf: [4096]u8,
	pos: int,
}

@(private, require_results)
pool_entropy :: proc(p: ^Rng_Pool) -> [10]u8 {
	out: [10]u8
	if p.pos < len(out) {
		crypto.rand_bytes(p.buf[:])
		p.pos = len(p.buf)
	}
	start := p.pos - len(out)
	copy(out[:], p.buf[start:p.pos])
	p.pos = start
	return out
}

// pool_new returns a random ULID using buffered entropy from p.
@(require_results)
pool_new :: proc(p: ^Rng_Pool) -> (Ulid, Error) {
	return from_parts(now_unix_ms(), pool_entropy(p))
}

// pool_gen_new returns the next monotonic ULID using buffered entropy from p.
@(require_results)
pool_gen_new :: proc(p: ^Rng_Pool, g: ^Generator) -> (Ulid, Error) {
	return gen_next(g, now_unix_ms(), pool_entropy(p))
}
