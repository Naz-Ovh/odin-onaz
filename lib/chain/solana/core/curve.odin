// Ed25519 on-curve check used by program derived addresses.
//
// Solana accepts a PDA only when its 32-byte hash does not decompress to an
// Ed25519 point. The point decode is the same routine the standard library
// Ed25519 implementation uses (core:crypto/_edwards25519), which also rejects
// non-canonical encodings.
package solana_core

import grp "core:crypto/_edwards25519"

// pubkey_is_on_curve reports whether pubkey decompresses to a canonical
// Ed25519 curve point.
@(require_results)
pubkey_is_on_curve :: proc(pubkey: Pubkey) -> bool {
	raw := ([PUBKEY_BYTES]u8)(pubkey)
	ge: grp.Group_Element
	defer grp.ge_clear(&ge)
	return grp.ge_set_bytes(&ge, raw[:])
}

// is_on_curve is the short alias of pubkey_is_on_curve.
@(require_results)
is_on_curve :: proc(pubkey: Pubkey) -> bool {
	return pubkey_is_on_curve(pubkey)
}
