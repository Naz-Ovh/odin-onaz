package evm_frame_tx

import "core:encoding/json"
import "core:testing"

VECTORS_JSON :: #load("testdata/transaction-hash-vectors.json", string)
MIXED_JSON :: #load("testdata/mixed-signatures.json", string)

@(private)
json_string :: proc(obj: json.Object, key: string) -> string {
	if v, ok := obj[key]; ok {
		if s, sok := v.(json.String); sok {
			return s
		}
	}
	return ""
}

@(private)
json_has :: proc(obj: json.Object, key: string) -> bool {
	_, ok := obj[key]
	return ok
}

@(private)
json_bool_or :: proc(obj: json.Object, key: string, fallback: bool) -> bool {
	if v, ok := obj[key]; ok {
		if b, bok := v.(json.Boolean); bok {
			return bool(b)
		}
	}
	return fallback
}

@(private)
check_common_vector :: proc(t: ^testing.T, obj: json.Object, name: string) -> (Frame_Tx, []u8, Sig_Hashes, bool) {
	raw := test_hex(json_string(obj, "rawTransaction"))
	tx: Frame_Tx
	if len(raw) == 0 {
		testing.expectf(t, false, "%s: empty rawTransaction", name)
		delete(raw)
		return tx, raw, {}, false
	}
	var_err: Error
	tx, var_err = decode(raw)
	if var_err != .None {
		testing.expectf(t, false, "%s: decode failed: %v", name, var_err)
		delete(raw)
		return tx, raw, {}, false
	}
	valid := json_bool_or(obj, "validTransaction", true)
	verr := validate(&tx)
	if valid {
		if verr != .None {
			testing.expectf(t, false, "%s: validate rejected valid tx: %v", name, verr)
		}
	} else if verr == .None {
		testing.expectf(t, false, "%s: validate accepted invalid tx", name)
	}
	size, serr := encoded_len(&tx)
	if serr != .None || size != len(raw) {
		testing.expectf(t, false, "%s: encoded_len %d err %v, raw %d", name, size, serr, len(raw))
	} else {
		buf := make([]u8, size, context.allocator)
		got, werr := encode_buf(&tx, buf)
		if werr != .None {
			testing.expectf(t, false, "%s: encode_buf failed: %v", name, werr)
		} else {
			expect_bytes(t, got, raw, name)
		}
		delete(buf)
	}
	if pre := json_string(obj, "signingPreimage"); len(pre) > 0 {
		layout, lerr := layout_tx(&tx, true)
		if lerr != .None {
			testing.expectf(t, false, "%s: elided layout failed: %v", name, lerr)
		} else {
			buf := make([]u8, layout.total, context.allocator)
			got, werr := elided_preimage_buf(&tx, buf)
			if werr != .None {
				testing.expectf(t, false, "%s: preimage failed: %v", name, werr)
			} else {
				expect_hex(t, got, pre, name)
			}
			delete(buf)
		}
	}
	hashes, herr := sig_hashes(&tx)
	if herr != .None {
		testing.expectf(t, false, "%s: sig_hashes failed: %v", name, herr)
		return tx, raw, hashes, false
	}
	if sh := json_string(obj, "sigHash"); len(sh) > 0 {
		expect_hex(t, hashes.sig_hash[:], sh, name)
	}
	if wh := json_string(obj, "wideSigHash"); len(wh) > 0 {
		expect_hex(t, hashes.wide_sig_hash[:], wh, name)
	}
	th, therr := tx_hash(&tx)
	if therr != .None {
		testing.expectf(t, false, "%s: tx_hash failed: %v", name, therr)
	} else if hx := json_string(obj, "txHash"); len(hx) > 0 {
		expect_hex(t, th[:], hx, name)
	}
	ph, pherr := payload_hash(&tx)
	if pherr != .None {
		testing.expectf(t, false, "%s: payload_hash failed: %v", name, pherr)
	} else if hx := json_string(obj, "payloadHash"); len(hx) > 0 {
		expect_hex(t, ph[:], hx, name)
	}
	return tx, raw, hashes, true
}

@(private)
check_elided_proofs :: proc(t: ^testing.T, obj: json.Object, tx: ^Frame_Tx, name: string) {
	proofs_val, has_proofs := obj["proofs"]
	if !has_proofs {
		return
	}
	proofs, ok := proofs_val.(json.Array)
	if !ok {
		testing.expectf(t, false, "%s: proofs not array", name)
		return
	}
	index := 0
	for i in 0 ..< len(tx.frames) {
		frame := &tx.frames[i]
		if frame.mode != .Proof || (flags_raw(frame.flags) & ELIDED_FLAG) != 0 {
			continue
		}
		if index >= len(proofs) {
			testing.expectf(t, false, "%s: extra proof frame %d", name, i)
			return
		}
		po, pok := proofs[index].(json.Object)
		if !pok {
			testing.expectf(t, false, "%s: proof %d not object", name, index)
			return
		}
		want_hex := json_string(po, "elidedData")
		claim_len, cerr := claim_length(frame.data)
		if cerr != .None {
			testing.expectf(t, false, "%s: claim_length: %v", name, cerr)
			return
		}
		proof_len := len(frame.data) - claim_len
		elided := make([]u8, claim_len + 4, context.allocator)
		copy(elided[:claim_len], frame.data[:claim_len])
		elided[claim_len + 0] = u8(u32(proof_len) >> 24)
		elided[claim_len + 1] = u8(u32(proof_len) >> 16)
		elided[claim_len + 2] = u8(u32(proof_len) >> 8)
		elided[claim_len + 3] = u8(proof_len)
		expect_hex(t, elided, want_hex, name)
		delete(elided)
		index += 1
	}
	if index != len(proofs) {
		testing.expectf(t, false, "%s: %d proofs expected, saw %d", name, len(proofs), index)
	}
}

@(private)
check_resolved_claims :: proc(t: ^testing.T, obj: json.Object, tx: ^Frame_Tx, hashes: Sig_Hashes, name: string) {
	claims_val, has_claims := obj["resolvedClaims"]
	if !has_claims {
		return
	}
	claims, ok := claims_val.(json.Array)
	if !ok {
		testing.expectf(t, false, "%s: resolvedClaims not array", name)
		return
	}
	index := 0
	for i in 0 ..< len(tx.frames) {
		frame := &tx.frames[i]
		if frame.mode != .Proof {
			continue
		}
		if index >= len(claims) {
			testing.expectf(t, false, "%s: extra resolved claim", name)
			return
		}
		want_hex, sok := claims[index].(json.String)
		if !sok {
			testing.expectf(t, false, "%s: claim %d not string", name, index)
			return
		}
		got, rerr := claim_resolve(frame.data, hashes.wide_sig_hash)
		if rerr != .None {
			testing.expectf(t, false, "%s: claim_resolve: %v", name, rerr)
			return
		}
		expect_hex(t, got, want_hex, name)
		delete(got)
		index += 1
	}
	if index != len(claims) {
		testing.expectf(t, false, "%s: %d claims expected, saw %d", name, len(claims), index)
	}
}

@(test)
test_eip8141_hash_vectors :: proc(t: ^testing.T) {
	root, jerr := json.parse_string(VECTORS_JSON, .JSON, true, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "parse vectors: %v", jerr)
		return
	}
	defer json.destroy_value(root, context.allocator)
	arr, ok := root.(json.Array)
	if !ok {
		testing.expect(t, false, "vectors root not array")
		return
	}
	testing.expect_value(t, len(arr), 13)
	for entry in arr {
		obj, ook := entry.(json.Object)
		if !ook {
			testing.expect(t, false, "vector not object")
			continue
		}
		name := json_string(obj, "name")
		tx, raw, hashes, ok2 := check_common_vector(t, obj, name)
		if ok2 {
			check_elided_proofs(t, obj, &tx, name)
			check_resolved_claims(t, obj, &tx, hashes, name)
		}
		destroy(&tx)
		delete(raw)
	}
}

@(test)
test_eip8141_mixed_signatures :: proc(t: ^testing.T) {
	root, jerr := json.parse_string(MIXED_JSON, .JSON, true, context.allocator)
	if jerr != nil {
		testing.expectf(t, false, "parse mixed: %v", jerr)
		return
	}
	defer json.destroy_value(root, context.allocator)
	obj, ok := root.(json.Object)
	if !ok {
		testing.expect(t, false, "mixed root not object")
		return
	}
	tx, raw, hashes, ok2 := check_common_vector(t, obj, "mixed-signatures")
	if !ok2 {
		return
	}
	defer destroy(&tx)
	defer delete(raw)
	check_resolved_claims(t, obj, &tx, hashes, "mixed-signatures")
	testing.expect_value(t, validate(&tx), Error.None)
	if len(tx.frames) < 2 {
		testing.expect(t, false, "mixed needs two proof frames")
		return
	}
	secp_frame := &tx.frames[0]
	testing.expect_value(t, secp_frame.mode, Frame_Mode.Proof)
	target, has_target := secp_frame.target.?
	testing.expect(t, has_target && target == SECP256K1_VERIFIER)
	testing.expect_value(t, claim_length(secp_frame.data) or_else 0, 66)
	if secp256k1_supported_for_test() {
		ctx, cerr := test_secp_context()
		defer test_secp_destroy(&ctx)
		if cerr == .None {
			verified, verr := verify_secp256k1_frame(&ctx, secp_frame.data, hashes.wide_sig_hash)
			testing.expect_value(t, verr, Error.None)
			testing.expect_value(t, verified, true)
			input: [131]u8
			claim_len := 66
			_, rerr := claim_resolve_buf(secp_frame.data, hashes.wide_sig_hash, input[:claim_len])
			testing.expect_value(t, rerr, Error.None)
			copy(input[claim_len:], secp_frame.data[claim_len:131])
			testing.expect_value(t, verify_secp256k1(&ctx, input[:]), true)
			bad := input
			bad[66] = 2
			testing.expect_value(t, verify_secp256k1(&ctx, bad[:]), false)
			bad2 := input
			bad2[70] ~= 1
			testing.expect_value(t, verify_secp256k1(&ctx, bad2[:]), false)
		}
	}
	if len(tx.frames) > 1 {
		lean_frame := &tx.frames[1]
		ltarget, lhas := lean_frame.target.?
		testing.expect(t, lhas && ltarget == LEANSPHINCS_VERIFIER)
		testing.expect_value(t, len(lean_frame.data), 2 + LEANSPHINCS_KEY_LEN + LEANSPHINCS_MSG_LEN + LEANSPHINCS_SIGNATURE_LEN)
	}
}
