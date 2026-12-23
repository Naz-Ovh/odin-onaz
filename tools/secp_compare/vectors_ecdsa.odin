package main

import "core:crypto/sha2"
import "core:fmt"
import "core:os"

ECDSA_VECTORS_PATH :: "lib/crypto/secp256k1/vendor/secp256k1-0.8.0/src/wycheproof/ecdsa_secp256k1_sha256_bitcoin_test.json"

Ecdsa_Key_Json :: struct {
	curve:        string `json:"curve"`,
	uncompressed: string `json:"uncompressed"`,
}

Ecdsa_Test_Json :: struct {
	tc_id:   int      `json:"tcId"`,
	comment: string   `json:"comment"`,
	flags:   []string `json:"flags"`,
	msg:     string   `json:"msg"`,
	sig:     string   `json:"sig"`,
	result:  string   `json:"result"`,
}

Ecdsa_Group_Json :: struct {
	type:      string            `json:"type"`,
	public_key: Ecdsa_Key_Json   `json:"publicKey"`,
	sha:       string            `json:"sha"`,
	tests:     []Ecdsa_Test_Json `json:"tests"`,
}

Ecdsa_File_Json :: struct {
	algorithm:  string             `json:"algorithm"`,
	test_groups: []Ecdsa_Group_Json `json:"testGroups"`,
}

Ecdsa_Counts :: struct {
	valid_passed:           int,
	invalid_passed:         int,
	der_rejected_invalid:   int,
	high_s_valid_rejected:  int,
	acceptable_accepted:    int,
	acceptable_rejected:    int,
	skipped_groups:         int,
	skipped_tests:          int,
	failed:                 int,
}

signature_s_part :: proc(sig: Signature) -> [32]u8 {
	local := sig
	return slice_32(local[32:])
}

@(private)
ecdsa_fail :: proc(d: ^Diff_State, counts: ^Ecdsa_Counts, tc_id: int, parts: []Hex_Part, detail: string) {
	counts.failed += 1
	full := fmt.tprintf("tcId=%d %s", tc_id, detail)
	report_mismatch(d, "vectors_ecdsa_verify", parts, full)
}

@(private)
ecdsa_skip_group :: proc(counts: ^Ecdsa_Counts, group_index: int, test_count: int, reason: string) {
	counts.skipped_groups += 1
	counts.skipped_tests += test_count
	fmt.printfln("vectors ecdsa: skip group=%d tests=%d reason=%s", group_index, test_count, reason)
}

run_ecdsa_vectors :: proc(d: ^Diff_State) -> int {
	data, read_err := os.read_entire_file(ECDSA_VECTORS_PATH, context.allocator)
	if read_err != nil {
		fmt.eprintfln("vectors: cannot read %s: %v", ECDSA_VECTORS_PATH, read_err)
		return 1
	}
	defer delete(data)
	root, parsed := parse_json(data)
	if !parsed {
		fmt.eprintfln("vectors: cannot parse %s", ECDSA_VECTORS_PATH)
		return 1
	}
	defer json_destroy(root)
	doc, doc_ok := ecdsa_doc_from_json(root)
	if !doc_ok {
		fmt.eprintfln("vectors: malformed document %s", ECDSA_VECTORS_PATH)
		return 1
	}
	defer ecdsa_doc_destroy(&doc)
	counts: Ecdsa_Counts
	for group, gi in doc.test_groups {
		if group.type != "EcdsaBitcoinVerify" || group.sha != "SHA-256" || group.public_key.curve != "secp256k1" {
			reason := fmt.tprintf("unsupported type=%s sha=%s curve=%s", group.type, group.sha, group.public_key.curve)
			ecdsa_skip_group(&counts, gi, len(group.tests), reason)
			continue
		}
		pub_bytes, pub_hex_ok := hex_decode(group.public_key.uncompressed, context.allocator)
		if !pub_hex_ok || len(pub_bytes) != 65 {
			if pub_hex_ok {
				delete(pub_bytes)
			}
			ecdsa_skip_group(&counts, gi, len(group.tests), "bad public key hex/length")
			continue
		}
		ref_pub_ok := ref_public_key_verify(&d.ref, pub_bytes)
		cand_pub_ok := cand_public_key_verify(&d.cand, pub_bytes)
		if ref_pub_ok != cand_pub_ok {
			pub_parts := [1]Hex_Part{{label = "pub", data = pub_bytes}}
			ecdsa_fail(d, &counts, 0, pub_parts[:], fmt.tprintf("group=%d public key verify disagreement", gi))
			delete(pub_bytes)
			continue
		}
		if !ref_pub_ok {
			delete(pub_bytes)
			ecdsa_skip_group(&counts, gi, len(group.tests), "public key rejected by both sides")
			continue
		}
		for test in group.tests {
			msg_bytes, msg_ok := hex_decode(test.msg, context.allocator)
			sig_bytes, sig_hex_ok := hex_decode(test.sig, context.allocator)
			if !msg_ok || !sig_hex_ok {
				if msg_ok {
					delete(msg_bytes)
				}
				if sig_hex_ok {
					delete(sig_bytes)
				}
				counts.failed += 1
				fmt.eprintfln("vectors ecdsa: tcId=%d malformed hex", test.tc_id)
				continue
			}
			parts := [3]Hex_Part{
				{label = "pub", data = pub_bytes},
				{label = "msg", data = msg_bytes},
				{label = "sig_der", data = sig_bytes},
			}
			hash_bytes: [32]u8
			hash_ctx: sha2.Context_256
			sha2.init_256(&hash_ctx)
			sha2.update(&hash_ctx, msg_bytes)
			sha2.final(&hash_ctx, hash_bytes[:])
			sig, der_ok := parse_der_signature(sig_bytes)
			if !der_ok {
				switch test.result {
				case "invalid":
					counts.der_rejected_invalid += 1
				case "valid":
					ecdsa_fail(d, &counts, test.tc_id, parts[:], "strict DER rejected a valid vector")
				case "acceptable":
					counts.acceptable_rejected += 1
				case:
					ecdsa_fail(d, &counts, test.tc_id, parts[:], fmt.tprintf("unknown result=%s", test.result))
				}
				delete(msg_bytes)
				delete(sig_bytes)
				continue
			}
			ref_ok := ref_verify(&d.ref, hash_bytes, sig, pub_bytes)
			cand_ok := cand_verify(&d.cand, hash_bytes, sig, pub_bytes)
			if ref_ok != cand_ok {
				ecdsa_fail(d, &counts, test.tc_id, parts[:], fmt.tprintf("verify disagreement ref=%v cand=%v", ref_ok, cand_ok))
				delete(msg_bytes)
				delete(sig_bytes)
				continue
			}
			high_s := is_high_s(signature_s_part(sig))
			switch test.result {
			case "valid":
				if ref_ok {
					counts.valid_passed += 1
				} else if high_s {
					counts.high_s_valid_rejected += 1
				} else {
					ecdsa_fail(d, &counts, test.tc_id, parts[:], "expected valid but both rejected")
				}
			case "invalid":
				if !ref_ok {
					counts.invalid_passed += 1
				} else {
					ecdsa_fail(d, &counts, test.tc_id, parts[:], "expected invalid but both accepted")
				}
			case "acceptable":
				if ref_ok {
					counts.acceptable_accepted += 1
				} else {
					counts.acceptable_rejected += 1
				}
			case:
				ecdsa_fail(d, &counts, test.tc_id, parts[:], fmt.tprintf("unknown result=%s", test.result))
			}
			delete(msg_bytes)
			delete(sig_bytes)
		}
		delete(pub_bytes)
	}
	fmt.printfln(
		"vectors ecdsa: valid_passed=%d invalid_passed=%d der_rejected_invalid=%d high_s_valid_rejected=%d acceptable_accepted=%d acceptable_rejected=%d skipped_groups=%d skipped_tests=%d failed=%d",
		counts.valid_passed,
		counts.invalid_passed,
		counts.der_rejected_invalid,
		counts.high_s_valid_rejected,
		counts.acceptable_accepted,
		counts.acceptable_rejected,
		counts.skipped_groups,
		counts.skipped_tests,
		counts.failed,
	)
	return 1 if counts.failed > 0 else 0
}
