// High-level transfer + sign, then the same transaction built and
// read back through the low-level procs. The Ed25519 seed is the
// public Hedera SDK test vector (hedera-sdk-rust-client crypto
// tests), not a real wallet key. No network or files are used.
package main

import "core:fmt"
import "core:mem"
import hedera "onaz:chain/hedera/core"

print_hex :: proc(label: string, data: []u8) {
	fmt.printf("%s: ", label)
	for b in data {
		fmt.printf("%02x", b)
	}
	fmt.println()
}

main :: proc() {
	seed: hedera.Ed25519_Public_Key
	seed_hex := "db484b828e64b2d8f12ce3c0a0e93a0b8cce7af1bb8f39c97732394482538e10"
	for i in 0 ..< 32 {
		hi := seed_hex[2 * i]
		lo := seed_hex[2 * i + 1]
		nib := proc(c: u8) -> u8 {
			if c >= '0' && c <= '9' {
				return c - '0'
			}
			return c - 'a' + 10
		}
		seed[i] = (nib(hi) << 4) | nib(lo)
	}
	key := hedera.key_from_ed25519_seed(seed)
	defer hedera.key_wipe(&key)

	from := hedera.Account_Id{num = 1234}
	to := hedera.Account_Id{num = 5678}
	node := hedera.Account_Id{num = 3}
	valid_start := hedera.Timestamp{seconds = 1700000000}

	// High level: one call per step.
	body, berr := hedera.transfer_hbar(from, to, 1000, node, valid_start, 100000, "hi")
	if berr != .None {
		fmt.printfln("transfer_hbar failed: %v", berr)
		return
	}
	defer hedera.transaction_body_destroy(&body)
	body_bytes, werr := hedera.body_to_bytes(body)
	if werr != .None {
		fmt.printfln("body_to_bytes failed: %v", werr)
		return
	}
	defer delete(body_bytes)
	keys := []hedera.Key{key}
	stx, serr := hedera.sign_body(body_bytes, keys)
	if serr != .None {
		fmt.printfln("sign_body failed: %v", serr)
		return
	}
	defer hedera.signed_transaction_destroy(&stx)
	raw, rerr := hedera.transaction_to_bytes(stx)
	if rerr != .None {
		fmt.printfln("transaction_to_bytes failed: %v", rerr)
		return
	}
	defer delete(raw)
	print_hex("body", body_bytes)
	print_hex("tx  ", raw)
	fmt.printfln("verifies: %v hash: %x", hedera.transaction_verify(raw), hedera.transaction_hash(raw))

	// Low level: the same body from a hand-built literal (borrowed
	// fields; never destroyed), encoded with the same proc.
	low_body := hedera.Transaction_Body{
		transaction_id = hedera.Transaction_Id{
			account = from,
			valid_start = valid_start,
		},
		has_transaction_id = true,
		node_account_id = node,
		has_node_account_id = true,
		transaction_fee = 100000,
		valid_duration = hedera.Duration{seconds = hedera.DEFAULT_VALID_DURATION_SECONDS},
		has_valid_duration = true,
		memo = "hi",
		crypto_transfer = hedera.Crypto_Transfer_Body{
			has_transfers = true,
			transfers = hedera.Transfer_List{
				account_amounts = []hedera.Account_Amount{
					{account_id = from, amount = -1000},
					{account_id = to, amount = 1000},
				},
			},
		},
		has_crypto_transfer = true,
	}
	low_bytes, lerr := hedera.body_to_bytes(low_body)
	if lerr != .None {
		fmt.printfln("low body_to_bytes failed: %v", lerr)
		return
	}
	defer delete(low_bytes)
	fmt.printfln("low==high body bytes: %v", string(low_bytes) == string(body_bytes))

	// Low level: decode the outer transaction step by step.
	tx, terr := hedera.transaction_from_bytes(raw)
	if terr != .None {
		fmt.printfln("transaction_from_bytes failed: %v", terr)
		return
	}
	defer hedera.transaction_destroy(&tx)
	inner, ierr := hedera.signed_transaction_from_bytes(tx.signed_transaction_bytes)
	if ierr != .None {
		fmt.printfln("signed_transaction_from_bytes failed: %v", ierr)
		return
	}
	defer hedera.signed_transaction_destroy(&inner)
	decoded, derr := hedera.transaction_body_from_bytes(inner.body_bytes)
	if derr != .None {
		fmt.printfln("transaction_body_from_bytes failed: %v", derr)
		return
	}
	defer hedera.transaction_body_destroy(&decoded)
	amounts := decoded.crypto_transfer.transfers.account_amounts
	fmt.printfln(
		"decoded: fee=%d memo=%s amounts=%d,%d verifies=%v",
		decoded.transaction_fee, decoded.memo, amounts[0].amount, amounts[1].amount,
		hedera.signed_transaction_verify(inner),
	)

	// Account ID with HIP-15 checksum (mainnet ledger 0x00).
	formatted, ferr := hedera.account_id_format_with_checksum(from, hedera.MAINNET_LEDGER_ID)
	if ferr == .None {
		defer delete(formatted)
		fmt.printfln("from account: %s", formatted)
	}
	mem.zero_explicit(rawptr(&seed), size_of(seed))
}
