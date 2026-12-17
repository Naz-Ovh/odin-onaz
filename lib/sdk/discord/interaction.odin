// Zero-allocation Discord Interactions Ed25519 signature verification.
package discord

import "base:runtime"
import "core:crypto/ed25519"

@(private)
INTERACTION_STACK_MESSAGE_MAX :: 4096

@(private)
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

@(private)
decode_hex_exact :: proc "contextless" (text: string, dst: []u8) -> bool {
	if len(text) != len(dst) * 2 {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, hi_ok := hex_nibble(text[i * 2])
		lo, lo_ok := hex_nibble(text[i * 2 + 1])
		if !hi_ok || !lo_ok {
			return false
		}
		dst[i] = (hi << 4) | lo
	}
	return true
}

// verify_interaction_signature verifies Discord's X-Signature-Ed25519 header
// over timestamp || body against the application public key. The signed
// message is assembled on the stack when it fits; oversized bodies use one
// temporary allocation from context.allocator. Any malformed hex fails.
@(require_results)
verify_interaction_signature :: proc(
	public_key_hex: string,
	signature_hex: string,
	timestamp: string,
	body: []u8,
) -> bool {
	if len(timestamp) == 0 {
		return false
	}
	if len(public_key_hex) != 64 || len(signature_hex) != 128 {
		return false
	}
	pub_bytes: [ed25519.PUBLIC_KEY_SIZE]u8
	sig_bytes: [ed25519.SIGNATURE_SIZE]u8
	if !decode_hex_exact(public_key_hex, pub_bytes[:]) {
		return false
	}
	if !decode_hex_exact(signature_hex, sig_bytes[:]) {
		return false
	}
	pub: ed25519.Public_Key
	if !ed25519.public_key_set_bytes(&pub, pub_bytes[:]) {
		return false
	}
	if len(timestamp) > max(int) - len(body) {
		return false
	}
	total := len(timestamp) + len(body)
	if total <= INTERACTION_STACK_MESSAGE_MAX {
		msg: [INTERACTION_STACK_MESSAGE_MAX]u8
		copy(msg[:len(timestamp)], timestamp)
		copy(msg[len(timestamp):total], body)
		return ed25519.verify(&pub, msg[:total], sig_bytes[:])
	}
	msg, aerr := make([]u8, total, context.allocator)
	if aerr != nil {
		return false
	}
	defer runtime.delete(msg, context.allocator)
	copy(msg[:len(timestamp)], timestamp)
	copy(msg[len(timestamp):], body)
	return ed25519.verify(&pub, msg, sig_bytes[:])
}
