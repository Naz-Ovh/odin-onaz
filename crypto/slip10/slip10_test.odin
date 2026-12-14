// SLIP-0010 tests: official vectors 1 and 2 (see vectors_test.odin),
// the Solana and Sui accounts for the well-known test mnemonic (seed
// pinned from PBKDF2-HMAC-SHA512, empty passphrase; secrets and public
// keys computed independently with Python hashlib + cryptography),
// path parsing, and error cases.
package slip10

import "core:mem"
import "core:testing"

// Seed of "test test test test test test test test test test test junk"
// with empty passphrase (PBKDF2-HMAC-SHA512, 2048 rounds), the same
// seed pinned in crypto/bip32's Anvil test.
TEST_SEED_HEX :: "9dfc3c64c2f8bede1533b6a79f8570e5943e0b8fd1cf77107adf7b72cef42185d564a3aee24cab43f80e3c4538087d70fc824eabbad596a23c97b6ee8322ccc0"
SOLANA_PRIV := [3]string{
	"a01c67efb5cb8f62f15907a9fcf124c73d2695c8a9a31f21c05742a31ca1dc72",
	"3f25626cf245c8dd65a2b91a70e6f4c285182489fda230e2553c3752aa962b61",
	"8eabe4c79ac3a146c1bc447a64233ea70694669b997b0565039471b2939e8c5e",
}
SOLANA_PUB := [3]string{
	"0bf32b9f0db09672038fea36139b18f98a5f0149ef4ce0332e44b9a77e83c22d",
	"9245441f4a752ea6328c6d8d2d2afcb36d131db998a47ca04d6d5d8587d0b012",
	"afd3b86041f0efc7b85ca8452ef84a18e511924c9beaf756afe3ab57df10b32b",
}
SUI_PRIV := [2]string{
	"e7df08d4e94c91bff2beb8ec2a737723c0eb97f9663512984f13720a5c00cfbb",
	"90467de7bdc407511cd2267f2e65c33d066330d2e3929df9e35848155c5ef0e1",
}
SUI_PUB := [2]string{
	"1e6b2604ae257d45be4fb5bb3e9179936c6840552886895fe4434182228d610b",
	"1bf38f0b7fc49372e59816ddeb0703b489409b55fd17b448954d8ab81e629951",
}

@(private, require_results)
hex_value :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return 10 + (c - 'a'), true
	}
	if c >= 'A' && c <= 'F' {
		return 10 + (c - 'A'), true
	}
	return 0, false
}

@(private, require_results)
hex_fill :: proc(s: string, dst: []u8) -> bool {
	if len(s) != 2 * len(dst) {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_value(s[2 * i])
		lo, ok_lo := hex_value(s[2 * i + 1])
		if !ok_hi || !ok_lo {
			return false
		}
		dst[i] = (hi << 4) | lo
	}
	return true
}

@(private, require_results)
bytes_match :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_official_vectors_1_and_2 :: proc(t: ^testing.T) {
	testing.expect_value(t, len(OFFICIAL_VECTORS), 12)
	prev_fp: [4]u8
	for vec in OFFICIAL_VECTORS {
		seed: [64]u8
		n := len(vec.seed) / 2
		testing.expectf(t, hex_fill(vec.seed, seed[:n]), "bad seed hex for %s", vec.path)
		derived, err := derive_path(seed[:n], vec.path)
		testing.expectf(t, err == .None, "derive %s err=%v", vec.path, err)
		if err != .None {
			continue
		}
		want_priv: [32]u8
		testing.expect(t, hex_fill(vec.priv, want_priv[:]))
		testing.expectf(t, bytes_match(derived.secret[:], want_priv[:]), "path %s priv mismatch", vec.path)
		want_chain: [32]u8
		testing.expect(t, hex_fill(vec.chain, want_chain[:]))
		testing.expectf(t, bytes_match(derived.chain_code[:], want_chain[:]), "path %s chain mismatch", vec.path)
		want_pub: [32]u8
		testing.expect(t, hex_fill(vec.pub, want_pub[:]))
		got_pub := public_key(derived)
		testing.expectf(t, bytes_match(got_pub[:], want_pub[:]), "path %s pub mismatch", vec.path)
		slip := public_key_slip10(derived)
		testing.expect_value(t, slip[0], u8(0))
		testing.expectf(t, bytes_match(slip[1:33], want_pub[:]), "path %s slip10 pub mismatch", vec.path)
		want_fp: [4]u8
		testing.expect(t, hex_fill(vec.fp, want_fp[:]))
		if vec.path == "m" {
			prev_fp = {}
		}
		testing.expectf(t, derived.parent_fingerprint == prev_fp, "path %s parent fingerprint mismatch", vec.path)
		testing.expectf(t, fingerprint(derived) == want_fp, "path %s fingerprint mismatch", vec.path)
		testing.expectf(t, fingerprint_of_pubkey(slip) == want_fp, "path %s fingerprint_of_pubkey mismatch", vec.path)
		prev_fp = want_fp
		key_wipe(&derived)
	}
}

@(test)
test_master_tv1 :: proc(t: ^testing.T) {
	seed: [16]u8
	testing.expect(t, hex_fill("000102030405060708090a0b0c0d0e0f", seed[:]))
	master, err := master_from_seed(seed[:])
	testing.expect_value(t, err, Error.None)
	defer key_wipe(&master)
	testing.expect_value(t, master.depth, u8(0))
	testing.expect_value(t, master.child_number, u32(0))
	testing.expect(t, master.parent_fingerprint == [4]u8{})
	want_priv: [32]u8
	testing.expect(t, hex_fill("2b4be7f19ee27bbf30c667b642d5f4aa69fd169872f8fc3059c08ebae2eb19e7", want_priv[:]))
	testing.expect(t, bytes_match(master.secret[:], want_priv[:]))
	// The child records this key's fingerprint as its parent fingerprint.
	child, cerr := derive_child(master, HARDENED)
	testing.expect_value(t, cerr, Error.None)
	testing.expect(t, child.parent_fingerprint == fingerprint(master))
	testing.expect_value(t, child.depth, u8(1))
	testing.expect_value(t, child.child_number, HARDENED)
	key_wipe(&child)
}

@(test)
test_solana_accounts :: proc(t: ^testing.T) {
	seed: [64]u8
	testing.expect(t, hex_fill(TEST_SEED_HEX, seed[:]))
	for idx in 0 ..< 3 {
		secret, pub, err := solana_account(seed[:], u32(idx))
		testing.expectf(t, err == .None, "solana idx=%d err=%v", idx, err)
		want_priv: [32]u8
		testing.expect(t, hex_fill(SOLANA_PRIV[idx], want_priv[:]))
		testing.expectf(t, bytes_match(secret[:], want_priv[:]), "solana idx=%d secret mismatch", idx)
		want_pub: [32]u8
		testing.expect(t, hex_fill(SOLANA_PUB[idx], want_pub[:]))
		testing.expectf(t, bytes_match(pub[:], want_pub[:]), "solana idx=%d pub mismatch", idx)
		mem.zero_explicit(raw_data(&secret), size_of(secret))
	}
	// The shortcut equals the explicit master/path derivation, including
	// the h and H hardened suffixes.
	derived, derr := derive_path(seed[:], "m/44h/501H/0'/0'")
	testing.expect_value(t, derr, Error.None)
	secret, pub, serr := solana_account(seed[:], 0)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, bytes_match(secret[:], derived.secret[:]))
	got_pub := public_key(derived)
	testing.expect(t, bytes_match(pub[:], got_pub[:]))
	testing.expect_value(t, derived.depth, u8(4))
	testing.expect_value(t, derived.child_number, HARDENED)
	key_wipe(&derived)
	mem.zero_explicit(raw_data(&secret), size_of(secret))
}

@(test)
test_sui_accounts :: proc(t: ^testing.T) {
	seed: [64]u8
	testing.expect(t, hex_fill(TEST_SEED_HEX, seed[:]))
	for idx in 0 ..< 2 {
		secret, pub, err := sui_account(seed[:], u32(idx))
		testing.expectf(t, err == .None, "sui idx=%d err=%v", idx, err)
		want_priv: [32]u8
		testing.expect(t, hex_fill(SUI_PRIV[idx], want_priv[:]))
		testing.expectf(t, bytes_match(secret[:], want_priv[:]), "sui idx=%d secret mismatch", idx)
		want_pub: [32]u8
		testing.expect(t, hex_fill(SUI_PUB[idx], want_pub[:]))
		testing.expectf(t, bytes_match(pub[:], want_pub[:]), "sui idx=%d pub mismatch", idx)
		mem.zero_explicit(raw_data(&secret), size_of(secret))
	}
	derived, derr := derive_path(seed[:], "m/44'/784'/1'/0'/0'")
	testing.expect_value(t, derr, Error.None)
	secret, _, serr := sui_account(seed[:], 1)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, bytes_match(secret[:], derived.secret[:]))
	key_wipe(&derived)
	mem.zero_explicit(raw_data(&secret), size_of(secret))
}

@(test)
test_parse_path :: proc(t: ^testing.T) {
	out: [8]u32
	n, err := parse_path("m", out[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 0)
	n, err = parse_path("m/44'/501'/0'/0'", out[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 4)
	testing.expect_value(t, out[0], 44 | HARDENED)
	testing.expect_value(t, out[1], 501 | HARDENED)
	testing.expect_value(t, out[2], HARDENED)
	testing.expect_value(t, out[3], HARDENED)
	n2, err2 := parse_path("m/44h/501H/0'/0'", out[:])
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, n2, 4)
	testing.expect(t, out[0] == 44 | HARDENED && out[1] == 501 | HARDENED)
	n3, err3 := parse_path("m/2147483647'", out[:])
	testing.expect_value(t, err3, Error.None)
	testing.expect_value(t, n3, 1)
	testing.expect_value(t, out[0], 0xFFFF_FFFF)
	small: [1]u32
	ns, serr := parse_path("m/0'/1'", small[:])
	testing.expect_value(t, serr, Error.Buffer_Too_Small)
	testing.expect_value(t, ns, 1)
	bad := [12]string{"", "M/0", "m/", "m//0", "m/-1", "m/2147483648", "m/0''", "m/0x", "m/ 0", "x/0", "mm", "m0"}
	for b in bad {
		_, berr := parse_path(b, out[:])
		testing.expectf(t, berr == .Invalid_Path, "parse_path(%q) err=%v want Invalid_Path", b, berr)
	}
}

@(test)
test_errors :: proc(t: ^testing.T) {
	seed15: [15]u8
	_, err := master_from_seed(seed15[:])
	testing.expect_value(t, err, Error.Invalid_Seed_Length)
	seed65: [65]u8
	_, err65 := master_from_seed(seed65[:])
	testing.expect_value(t, err65, Error.Invalid_Seed_Length)
	_, err0 := master_from_seed({})
	testing.expect_value(t, err0, Error.Invalid_Seed_Length)
	_, err_s := derive_path(seed15[:], "m/44'/501'/0'/0'")
	testing.expect_value(t, err_s, Error.Invalid_Seed_Length)
	_, _, err_a := solana_account(seed15[:], 0)
	testing.expect_value(t, err_a, Error.Invalid_Seed_Length)
	_, _, err_i := solana_account(seed15[:], 0x8000_0000)
	testing.expect_value(t, err_i, Error.Invalid_Index)
	_, _, err_i2 := sui_account(seed15[:], 0x8000_0000)
	testing.expect_value(t, err_i2, Error.Invalid_Index)
	seed: [16]u8
	testing.expect(t, hex_fill("000102030405060708090a0b0c0d0e0f", seed[:]))
	master, merr := master_from_seed(seed[:])
	testing.expect_value(t, merr, Error.None)
	defer key_wipe(&master)
	// Non-hardened derivation is refused everywhere.
	_, nh := derive_child(master, 0)
	testing.expect_value(t, nh, Error.Not_Hardened)
	_, nh2 := derive_path(seed[:], "m/44'/501'/0'/0")
	testing.expect_value(t, nh2, Error.Not_Hardened)
	_, nh3 := derive_path(seed[:], "m/44")
	testing.expect_value(t, nh3, Error.Not_Hardened)
	// Bad paths.
	_, bp := derive_path(seed[:], "m//44'")
	testing.expect_value(t, bp, Error.Invalid_Path)
	_, bp2 := derive_path(seed[:], "x/44'")
	testing.expect_value(t, bp2, Error.Invalid_Path)
	_, bp3 := derive_path(seed[:], "")
	testing.expect_value(t, bp3, Error.Invalid_Path)
	// "m" alone is the master key.
	same, serr := derive_path(seed[:], "m")
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, bytes_match(same.secret[:], master.secret[:]))
	testing.expect(t, bytes_match(same.chain_code[:], master.chain_code[:]))
	key_wipe(&same)
	// Depth 255 cannot derive further.
	deep := master
	deep.depth = 255
	_, deep_err := derive_child(deep, HARDENED)
	testing.expect_value(t, deep_err, Error.Depth_Overflow)
}

@(test)
test_derive_child_matches_path :: proc(t: ^testing.T) {
	seed: [16]u8
	testing.expect(t, hex_fill("000102030405060708090a0b0c0d0e0f", seed[:]))
	master, merr := master_from_seed(seed[:])
	testing.expect_value(t, merr, Error.None)
	defer key_wipe(&master)
	child, cerr := derive_child(master, HARDENED)
	testing.expect_value(t, cerr, Error.None)
	via_path, perr := derive_path(seed[:], "m/0'")
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, bytes_match(child.secret[:], via_path.secret[:]))
	testing.expect(t, bytes_match(child.chain_code[:], via_path.chain_code[:]))
	testing.expect(t, public_key(child) == public_key(via_path))
	key_wipe(&child)
	key_wipe(&via_path)
}

@(test)
test_key_wipe :: proc(t: ^testing.T) {
	seed: [16]u8
	master, err := master_from_seed(seed[:])
	testing.expect_value(t, err, Error.None)
	key_wipe(&master)
	zero: Key
	testing.expect(t, master == zero)
}
