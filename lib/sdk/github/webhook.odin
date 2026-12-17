// Constant-time, zero-allocation GitHub webhook HMAC-SHA256 verification.
package github

import "core:crypto"
import "core:crypto/hmac"

@(private, require_results)
hex_nibble :: proc "contextless" (b: u8) -> (value: u8, ok: bool) {
	switch {
	case b >= '0' && b <= '9':
		return b - '0', true
	case b >= 'a' && b <= 'f':
		return b - 'a' + 10, true
	case b >= 'A' && b <= 'F':
		return b - 'A' + 10, true
	}
	return 0, false
}

// verify_webhook_signature verifies X-Hub-Signature-256 (`sha256=<hex>`) over
// payload with secret. It allocates nothing and compares in constant time.
@(require_results)
verify_webhook_signature :: proc(secret: []u8, payload: []u8, sig_header: string) -> bool {
	PREFIX :: "sha256="
	if len(sig_header) != len(PREFIX) + 64 {
		return false
	}
	if sig_header[:len(PREFIX)] != PREFIX {
		return false
	}
	provided: [32]u8
	for i in 0 ..< 32 {
		hi, hi_ok := hex_nibble(sig_header[len(PREFIX) + i * 2])
		lo, lo_ok := hex_nibble(sig_header[len(PREFIX) + i * 2 + 1])
		if !hi_ok || !lo_ok {
			return false
		}
		provided[i] = (hi << 4) | lo
	}
	expected: [32]u8
	hmac.sum(.SHA256, expected[:], payload, secret)
	return crypto.compare_constant_time(expected[:], provided[:]) == 1
}
