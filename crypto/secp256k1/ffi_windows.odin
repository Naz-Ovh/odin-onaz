#+build windows
package secp256k1

import "core:c"

// SECP256K1_SUPPORTED is true only where libonaz_secp256k1.lib is built
// (see build_lib.ps1 and README.md); the stub file defines it false so
// context_create reports Error.Unsupported_Platform on targets with no
// archive.
SECP256K1_SUPPORTED :: true

// MSVC library built by build_lib.ps1: same pinned libsecp256k1 v0.8.0
// sources plus c/shim.c, compiled with /O2 /MD (matching Odin's default
// CRT) by cl or clang-cl and archived with lib.exe. See README.md.
foreign import secp {"lib/libonaz_secp256k1.lib"}

// The only declarations that cross into C live here. Opaque libsecp256k1
// structs never reach Odin: every key and signature is a flat byte buffer
// converted at this boundary (see secp256k1.odin), and the shim installs
// silent callbacks so bad input returns 0 instead of aborting (c/shim.c).
foreign secp {
	onaz_secp256k1_context_create :: proc "c" () -> rawptr ---
	onaz_secp256k1_context_destroy :: proc "c" (ctx: rawptr) ---
	onaz_secp256k1_context_randomize :: proc "c" (ctx: rawptr, seed: [^]u8) -> c.int ---
	onaz_secp256k1_seckey_verify :: proc "c" (ctx: rawptr, seckey: [^]u8) -> c.int ---
	onaz_secp256k1_pubkey_create :: proc "c" (ctx: rawptr, seckey: [^]u8, out: [^]u8, compressed: c.int) -> c.int ---
	onaz_secp256k1_pubkey_verify :: proc "c" (ctx: rawptr, pub: [^]u8, pub_len: c.size_t) -> c.int ---
	onaz_secp256k1_pubkey_convert :: proc "c" (ctx: rawptr, pub: [^]u8, pub_len: c.size_t, out: [^]u8, compressed: c.int) -> c.int ---
	onaz_secp256k1_pubkey_tweak_add :: proc "c" (ctx: rawptr, pub: [^]u8, tweak: [^]u8, out: [^]u8) -> c.int ---
	onaz_secp256k1_seckey_tweak_add :: proc "c" (ctx: rawptr, seckey: [^]u8, tweak: [^]u8, out: [^]u8) -> c.int ---
	onaz_secp256k1_sign :: proc "c" (ctx: rawptr, msg_hash: [^]u8, seckey: [^]u8, out: [^]u8) -> c.int ---
	onaz_secp256k1_verify :: proc "c" (ctx: rawptr, msg_hash: [^]u8, sig: [^]u8, pub: [^]u8, pub_len: c.size_t) -> c.int ---
	onaz_secp256k1_sign_recoverable :: proc "c" (ctx: rawptr, msg_hash: [^]u8, seckey: [^]u8, out: [^]u8, recid: ^c.int) -> c.int ---
	onaz_secp256k1_recover :: proc "c" (ctx: rawptr, msg_hash: [^]u8, sig: [^]u8, recid: c.int, out: [^]u8, compressed: c.int) -> c.int ---
	onaz_secp256k1_ecdh :: proc "c" (ctx: rawptr, pub: [^]u8, pub_len: c.size_t, seckey: [^]u8, out: [^]u8) -> c.int ---
}
