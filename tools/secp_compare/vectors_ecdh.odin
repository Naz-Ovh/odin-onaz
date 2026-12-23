package main

import "core:fmt"
import "core:os"

ECDH_VECTORS_PATH :: "lib/crypto/secp256k1/vendor/secp256k1-0.8.0/src/wycheproof/ecdh_secp256k1_test.json"

Ecdh_Test_Json :: struct {
	tc_id:   int      `json:"tcId"`,
	comment: string   `json:"comment"`,
	flags:   []string `json:"flags"`,
	public:  string   `json:"public"`,
	private: string   `json:"private"`,
	shared:  string   `json:"shared"`,
	result:  string   `json:"result"`,
}

Ecdh_Group_Json :: struct {
	type:     string          `json:"type"`,
	curve:    string          `json:"curve"`,
	encoding: string          `json:"encoding"`,
	tests:    []Ecdh_Test_Json `json:"tests"`,
}

Ecdh_File_Json :: struct {
	algorithm:   string           `json:"algorithm"`,
	test_groups: []Ecdh_Group_Json `json:"testGroups"`,
}

Ecdh_Counts :: struct {
	valid_passed:             int,
	invalid_passed:           int,
	invalid_der_rejected:     int,
	acceptable_accepted:      int,
	acceptable_rejected:      int,
	acceptable_der_rejected:  int,
	skipped_groups:           int,
	skipped_tests:            int,
	failed:                   int,
}

@(private)
ecdh_fail :: proc(d: ^Diff_State, counts: ^Ecdh_Counts, tc_id: int, parts: []Hex_Part, detail: string) {
	counts.failed += 1
	full := fmt.tprintf("tcId=%d %s", tc_id, detail)
	report_mismatch(d, "vectors_ecdh", parts, full)
}

@(private)
ecdh_skip_group :: proc(counts: ^Ecdh_Counts, group_index: int, test_count: int, reason: string) {
	counts.skipped_groups += 1
	counts.skipped_tests += test_count
	fmt.printfln("vectors ecdh: skip group=%d tests=%d reason=%s", group_index, test_count, reason)
}

@(private)
private_key_from_bytes :: proc(data: []u8) -> (key: Secret_Key, ok: bool) {
	body := data
	if len(body) == 33 && body[0] == 0 {
		body = body[1:]
	}
	if len(body) == 0 || len(body) > 32 {
		return {}, false
	}
	copy(key[32 - len(body):], body)
	return key, true
}

run_ecdh_vectors :: proc(d: ^Diff_State) -> int {
	data, read_err := os.read_entire_file(ECDH_VECTORS_PATH, context.allocator)
	if read_err != nil {
		fmt.eprintfln("vectors: cannot read %s: %v", ECDH_VECTORS_PATH, read_err)
		return 1
	}
	defer delete(data)
	root, parsed := parse_json(data)
	if !parsed {
		fmt.eprintfln("vectors: cannot parse %s", ECDH_VECTORS_PATH)
		return 1
	}
	defer json_destroy(root)
	doc, doc_ok := ecdh_doc_from_json(root)
	if !doc_ok {
		fmt.eprintfln("vectors: malformed document %s", ECDH_VECTORS_PATH)
		return 1
	}
	defer ecdh_doc_destroy(&doc)
	counts: Ecdh_Counts
	for group, gi in doc.test_groups {
		if group.type != "EcdhTest" || group.curve != "secp256k1" || group.encoding != "asn" {
			reason := fmt.tprintf("unsupported type=%s curve=%s encoding=%s", group.type, group.curve, group.encoding)
			ecdh_skip_group(&counts, gi, len(group.tests), reason)
			continue
		}
		for test in group.tests {
			pub_bytes, pub_ok := hex_decode(test.public, context.allocator)
			priv_bytes, priv_ok := hex_decode(test.private, context.allocator)
			shared_bytes, shared_ok := hex_decode(test.shared, context.allocator)
			if !pub_ok || !priv_ok || !shared_ok {
				if pub_ok {
					delete(pub_bytes)
				}
				if priv_ok {
					delete(priv_bytes)
				}
				if shared_ok {
					delete(shared_bytes)
				}
				counts.failed += 1
				fmt.eprintfln("vectors ecdh: tcId=%d malformed hex", test.tc_id)
				continue
			}
			parts := [2]Hex_Part{
				{label = "public_spki", data = pub_bytes},
				{label = "private", data = priv_bytes},
			}
			point, spki_ok := parse_spki_point(pub_bytes)
			if !spki_ok {
				switch test.result {
				case "valid":
					ecdh_fail(d, &counts, test.tc_id, parts[:], "strict DER rejected a valid public key")
				case "invalid":
					counts.invalid_der_rejected += 1
				case "acceptable":
					counts.acceptable_der_rejected += 1
				case:
					ecdh_fail(d, &counts, test.tc_id, parts[:], fmt.tprintf("unknown result=%s", test.result))
				}
				delete(pub_bytes)
				delete(priv_bytes)
				delete(shared_bytes)
				continue
			}
			key, key_ok := private_key_from_bytes(priv_bytes)
			if !key_ok {
				key = Secret_Key{}
			}
			ref_out, ref_err := ref_ecdh(&d.ref, point, key)
			cand_out, cand_err := cand_ecdh(&d.cand, point, key)
			if ref_err != cand_err || (ref_err == .None && !bytes_equal(ref_out[:], cand_out[:])) {
				detail := fmt.tprintf(
					"disagreement ref_err=%s cand_err=%s",
					error_name(ref_err),
					error_name(cand_err),
				)
				ecdh_fail(d, &counts, test.tc_id, parts[:], detail)
				delete(pub_bytes)
				delete(priv_bytes)
				delete(shared_bytes)
				continue
			}
			switch test.result {
			case "valid":
				if ref_err != .None {
					ecdh_fail(d, &counts, test.tc_id, parts[:], fmt.tprintf("expected valid, got %s", error_name(ref_err)))
				} else {
					counts.valid_passed += 1
				}
			case "invalid":
				if ref_err == .None {
					ecdh_fail(d, &counts, test.tc_id, parts[:], "expected invalid, both sides accepted")
				} else {
					counts.invalid_passed += 1
				}
			case "acceptable":
				if ref_err == .None {
					counts.acceptable_accepted += 1
				} else {
					counts.acceptable_rejected += 1
				}
			case:
				ecdh_fail(d, &counts, test.tc_id, parts[:], fmt.tprintf("unknown result=%s", test.result))
			}
			delete(pub_bytes)
			delete(priv_bytes)
			delete(shared_bytes)
		}
	}
	fmt.println("vectors ecdh: note: binding ecdh returns SHA-256 of the compressed point; vector shared x-coordinates are not compared")
	fmt.printfln(
		"vectors ecdh: valid_passed=%d invalid_passed=%d invalid_der_rejected=%d acceptable_accepted=%d acceptable_rejected=%d acceptable_der_rejected=%d skipped_groups=%d skipped_tests=%d failed=%d",
		counts.valid_passed,
		counts.invalid_passed,
		counts.invalid_der_rejected,
		counts.acceptable_accepted,
		counts.acceptable_rejected,
		counts.acceptable_der_rejected,
		counts.skipped_groups,
		counts.skipped_tests,
		counts.failed,
	)
	return 1 if counts.failed > 0 else 0
}
