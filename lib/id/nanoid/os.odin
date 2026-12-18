// Native OS helpers: CSPRNG stack-buffered generators and allocating wrappers.
#+build !js
#+build !freestanding
package nanoid

import "base:runtime"
import "core:crypto"

@(private)
STACK_ENTROPY_BYTES :: 256

// generate_into fills dst with a default-alphabet NanoID using the OS CSPRNG.
@(require_results)
generate_into :: proc(dst: []u8) -> (string, Error) {
	n := len(dst)
	if n == 0 {
		return "", .Invalid_Length
	}
	entropy: [STACK_ENTROPY_BYTES]u8
	filled := 0
	for filled < n {
		chunk := n - filled
		if chunk > STACK_ENTROPY_BYTES {
			chunk = STACK_ENTROPY_BYTES
		}
		step := recommended_step(len(DEFAULT_ALPHABET), chunk)
		if step <= 0 {
			step = chunk
		}
		if step > STACK_ENTROPY_BYTES {
			step = STACK_ENTROPY_BYTES
		}
		crypto.rand_bytes(entropy[:step])
		_, err := from_entropy_into(dst[filled:filled + chunk], entropy[:step])
		if err != .None {
			return "", err
		}
		filled += chunk
	}
	return string(dst), .None
}

// generate_custom_into fills dst with a custom-alphabet NanoID using the OS CSPRNG.
@(require_results)
generate_custom_into :: proc(dst: []u8, alpha: Alphabet) -> (string, Error) {
	n := len(dst)
	if n == 0 {
		return "", .Invalid_Length
	}
	alpha_len := int(alpha.len)
	if alpha_len < MIN_ALPHABET_LEN || alpha_len > MAX_ALPHABET_LEN {
		return "", .Invalid_Alphabet
	}
	entropy: [STACK_ENTROPY_BYTES]u8
	filled := 0
	for filled < n {
		remaining := n - filled
		chunk := remaining
		if chunk > STACK_ENTROPY_BYTES {
			chunk = STACK_ENTROPY_BYTES
		}
		step := recommended_step(alpha_len, chunk)
		if step < 1 {
			return "", .Invalid_Alphabet
		}
		if step > STACK_ENTROPY_BYTES {
			step = STACK_ENTROPY_BYTES
		}
		crypto.rand_bytes(entropy[:step])
		written, _, err := from_entropy_custom_into(
			dst[filled:filled + chunk],
			alpha,
			entropy[:step],
		)
		if err != .None && err != .Insufficient_Entropy {
			return "", err
		}
		advance := len(written)
		if advance == 0 && err == .Insufficient_Entropy {
			continue
		}
		filled += advance
	}
	return string(dst), .None
}

// new_fixed fills a stack-allocated [DEFAULT_LEN]u8 with a default NanoID.
@(require_results)
new_fixed :: proc() -> [DEFAULT_LEN]u8 {
	buf: [DEFAULT_LEN]u8
	_, err := generate_into(buf[:])
	if err != .None {
		return [DEFAULT_LEN]u8{}
	}
	return buf
}

// new returns a freshly allocated default-length NanoID.
@(require_results)
new :: proc(allocator := context.allocator) -> (string, Error) {
	return new_len(DEFAULT_LEN, allocator)
}

// new_len returns a freshly allocated default-alphabet NanoID of size bytes.
@(require_results)
new_len :: proc(size: int, allocator := context.allocator) -> (string, Error) {
	if size <= 0 {
		return "", .Invalid_Length
	}
	buf, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	s, err := generate_into(buf)
	if err != .None {
		runtime.delete(buf, allocator)
		return "", err
	}
	return s, .None
}

// new_custom returns a freshly allocated custom-alphabet NanoID of size bytes.
@(require_results)
new_custom :: proc(
	size: int,
	alpha: Alphabet,
	allocator := context.allocator,
) -> (string, Error) {
	if size <= 0 {
		return "", .Invalid_Length
	}
	buf, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	s, err := generate_custom_into(buf, alpha)
	if err != .None {
		runtime.delete(buf, allocator)
		return "", err
	}
	return s, .None
}

// Rng_Pool is a caller-owned CSPRNG cache; zero-init is valid. pos counts
// unread bytes in the trailing pos bytes of buf; refills from crypto.rand_bytes.
Rng_Pool :: struct {
	buf: [4096]u8,
	pos: int,
}

// pool_refill replaces the pool buffer with fresh CSPRNG bytes.
@(private)
pool_refill :: proc(p: ^Rng_Pool) {
	crypto.rand_bytes(p.buf[:])
	p.pos = len(p.buf)
}

// pool_generate_into fills dst with a default-alphabet NanoID from the pool.
@(require_results)
pool_generate_into :: proc(p: ^Rng_Pool, dst: []u8) -> (string, Error) {
	n := len(dst)
	if n == 0 {
		return "", .Invalid_Length
	}
	filled := 0
	for filled < n {
		if p.pos <= 0 || p.pos > len(p.buf) {
			pool_refill(p)
		}
		start := len(p.buf) - p.pos
		remaining := n - filled
		chunk := remaining
		if chunk > p.pos {
			chunk = p.pos
		}
		_, err := from_entropy_into(
			dst[filled:filled + chunk],
			p.buf[start:start + chunk],
		)
		if err != .None {
			return "", err
		}
		p.pos -= chunk
		filled += chunk
	}
	return string(dst), .None
}

// pool_generate_custom_into fills dst with a custom-alphabet NanoID from the pool.
@(require_results)
pool_generate_custom_into :: proc(
	p: ^Rng_Pool,
	dst: []u8,
	alpha: Alphabet,
) -> (string, Error) {
	n := len(dst)
	if n == 0 {
		return "", .Invalid_Length
	}
	alpha_len := int(alpha.len)
	if alpha_len < MIN_ALPHABET_LEN || alpha_len > MAX_ALPHABET_LEN {
		return "", .Invalid_Alphabet
	}
	filled := 0
	for filled < n {
		if p.pos <= 0 || p.pos > len(p.buf) {
			pool_refill(p)
		}
		start := len(p.buf) - p.pos
		written, consumed, err := from_entropy_custom_into(
			dst[filled:],
			alpha,
			p.buf[start:],
		)
		if consumed > 0 {
			p.pos -= consumed
		}
		filled += len(written)
		if err == .None {
			return string(dst), .None
		}
		if err != .Insufficient_Entropy {
			return "", err
		}
		if consumed == 0 {
			pool_refill(p)
		}
	}
	return string(dst), .None
}

// pool_new_fixed fills a stack-allocated [DEFAULT_LEN]u8 from the pool.
@(require_results)
pool_new_fixed :: proc(p: ^Rng_Pool) -> [DEFAULT_LEN]u8 {
	buf: [DEFAULT_LEN]u8
	_, err := pool_generate_into(p, buf[:])
	if err != .None {
		return [DEFAULT_LEN]u8{}
	}
	return buf
}

// pool_new returns a freshly allocated default-length NanoID from the pool.
@(require_results)
pool_new :: proc(p: ^Rng_Pool, allocator := context.allocator) -> (string, Error) {
	buf, aerr := make([]u8, DEFAULT_LEN, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	s, err := pool_generate_into(p, buf)
	if err != .None {
		runtime.delete(buf, allocator)
		return "", err
	}
	return s, .None
}
