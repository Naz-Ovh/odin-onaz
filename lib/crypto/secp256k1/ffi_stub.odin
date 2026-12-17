#+build !linux
#+build !windows
#+build !darwin
#+build !js
package secp256k1

import "core:c"

// SECP256K1_SUPPORTED is false here; context_create returns
// Error.Unsupported_Platform without touching any of these stubs, but the
// names must exist so the shared secp256k1.odin type-checks for every
// target.
SECP256K1_SUPPORTED :: false

onaz_secp256k1_context_create :: proc "c" () -> rawptr { return nil }
onaz_secp256k1_context_destroy :: proc "c" (_: rawptr) {}
onaz_secp256k1_context_randomize :: proc "c" (_: rawptr, _: [^]u8) -> c.int { return 0 }
onaz_secp256k1_seckey_verify :: proc "c" (_: rawptr, _: [^]u8) -> c.int { return 0 }
onaz_secp256k1_pubkey_create :: proc "c" (_: rawptr, _: [^]u8, _: [^]u8, _: c.int) -> c.int { return 0 }
onaz_secp256k1_pubkey_verify :: proc "c" (_: rawptr, _: [^]u8, _: c.size_t) -> c.int { return 0 }
onaz_secp256k1_pubkey_convert :: proc "c" (_: rawptr, _: [^]u8, _: c.size_t, _: [^]u8, _: c.int) -> c.int { return 0 }
onaz_secp256k1_pubkey_tweak_add :: proc "c" (_: rawptr, _: [^]u8, _: [^]u8, _: [^]u8) -> c.int { return 0 }
onaz_secp256k1_seckey_tweak_add :: proc "c" (_: rawptr, _: [^]u8, _: [^]u8, _: [^]u8) -> c.int { return 0 }
onaz_secp256k1_sign :: proc "c" (_: rawptr, _: [^]u8, _: [^]u8, _: [^]u8) -> c.int { return 0 }
onaz_secp256k1_verify :: proc "c" (_: rawptr, _: [^]u8, _: [^]u8, _: [^]u8, _: c.size_t) -> c.int { return 0 }
onaz_secp256k1_sign_recoverable :: proc "c" (_: rawptr, _: [^]u8, _: [^]u8, _: [^]u8, recid: ^c.int) -> c.int {
	if recid != nil {
		recid^ = 0
	}
	return 0
}
onaz_secp256k1_recover :: proc "c" (_: rawptr, _: [^]u8, _: [^]u8, _: c.int, _: [^]u8, _: c.int) -> c.int { return 0 }
onaz_secp256k1_ecdh :: proc "c" (_: rawptr, _: [^]u8, _: c.size_t, _: [^]u8, _: [^]u8) -> c.int { return 0 }
