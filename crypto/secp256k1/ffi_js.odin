#+build js
package secp256k1

import "core:c"

// SECP256K1_SUPPORTED is true here; a wasm32 object is built by
// `sh crypto/secp256k1/build_lib.sh wasm` (see README.md) and linked into the
// Odin js_wasm32 module through the foreign import below. The stub file
// defines it false on targets with no library.
SECP256K1_SUPPORTED :: true

// Relocatable wasm32 object built from the pinned libsecp256k1 v0.8.0
// sources, c/shim.c and c/wasm_runtime.c. Odin links `.wasm.o` files passed
// to `foreign import` directly into js_wasm32 output (as in
// vendor/stb/vorbis/stb_vorbis_wasm.odin).
foreign import secp {"lib/libonaz_secp256k1.wasm.o"}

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
