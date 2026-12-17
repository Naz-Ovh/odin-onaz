// BIP-32 tests: official vectors 1-5 (see vectors_test.odin), path
// parsing, public derivation, the Anvil EVM accounts (seed pinned from
// the well-known test mnemonic via PBKDF2-HMAC-SHA512, empty passphrase),
// and error cases. Addresses are checked with onaz:chain/evm/types.
package bip32

import secp "onaz:crypto/secp256k1"
import ripemd160 "onaz:crypto/ripemd160"

import evm_types "onaz:chain/evm/types"

import "core:mem"
import "core:testing"

ANVIL_SEED_HEX :: "9dfc3c64c2f8bede1533b6a79f8570e5943e0b8fd1cf77107adf7b72cef42185d564a3aee24cab43f80e3c4538087d70fc824eabbad596a23c97b6ee8322ccc0"
ANVIL_SECRET_0 :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
ANVIL_SECRET_1 :: "59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"
ANVIL_SECRET_2 :: "5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a"
ANVIL_ADDR_0 :: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"
ANVIL_ADDR_1 :: "0x70997970C51812dc3A010C7d01b50e0d17dc79C8"
ANVIL_ADDR_2 :: "0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC"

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

@(private, require_results)
test_ctx :: proc(t: ^testing.T) -> (secp.Context, bool) {
	ctx, err := secp.context_create(false)
	if err != .None {
		testing.expectf(t, false, "context_create failed: %v", err)
		return {}, false
	}
	return ctx, true
}

@(test)
test_official_vectors_1_to_4 :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp.context_destroy(&ctx)
	for vec in OFFICIAL_VECTORS {
		seed: [64]u8
		n := len(vec.seed) / 2
		testing.expectf(t, hex_fill(vec.seed, seed[:n]), "bad seed hex for %s", vec.path)
		master, merr := master_from_seed(&ctx, seed[:n])
		testing.expectf(t, merr == .None, "master %s err=%v", vec.path, merr)
		derived, derr := derive_path(&ctx, master, vec.path)
		if master.is_private {
			key_wipe(&master)
		}
		testing.expectf(t, derr == .None, "derive %s err=%v", vec.path, derr)
		if derr != .None {
			continue
		}
		got_prv := to_string(derived)
		testing.expectf(t, got_prv == vec.xprv, "path %s xprv got %s want %s", vec.path, got_prv, vec.xprv)
		delete(got_prv)
		pub, nerr := neuter(&ctx, derived)
		testing.expectf(t, nerr == .None, "neuter %s err=%v", vec.path, nerr)
		got_pub := to_string(pub)
		testing.expectf(t, got_pub == vec.xpub, "path %s xpub got %s want %s", vec.path, got_pub, vec.xpub)
		delete(got_pub)
		// String round trips reproduce the same serialization.
		back_prv, berr := from_string(&ctx, vec.xprv)
		testing.expectf(t, berr == .None, "from_string xprv %s err=%v", vec.path, berr)
		testing.expectf(t, serialize(back_prv) == serialize(derived), "xprv roundtrip %s", vec.path)
		if back_prv.is_private {
			key_wipe(&back_prv)
		}
		back_pub, perr := from_string(&ctx, vec.xpub)
		testing.expectf(t, perr == .None, "from_string xpub %s err=%v", vec.path, perr)
		testing.expectf(t, serialize(back_pub) == serialize(pub), "xpub roundtrip %s", vec.path)
		// Binary round trip.
		ser := serialize(derived)
		bin_back, bin_err := deserialize(&ctx, ser)
		testing.expectf(t, bin_err == .None, "deserialize %s err=%v", vec.path, bin_err)
		testing.expectf(t, serialize(bin_back) == ser, "binary roundtrip %s", vec.path)
		if bin_back.is_private {
			key_wipe(&bin_back)
		}
		if derived.is_private {
			key_wipe(&derived)
		}
	}
	testing.expect_value(t, len(OFFICIAL_VECTORS), 17)
}

@(test)
test_master_and_fingerprint_tv1 :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp.context_destroy(&ctx)
	seed: [16]u8
	testing.expect(t, hex_fill("000102030405060708090a0b0c0d0e0f", seed[:]))
	master, err := master_from_seed(&ctx, seed[:])
	testing.expect_value(t, err, Error.None)
	defer key_wipe(&master)
	secret := secret_of(master)
	want_secret: [32]u8
	testing.expect(t, hex_fill("e8f32e723decf4051aefac8e2c93c9c5b214313817cdb01a1494b917c8436b35", want_secret[:]))
	testing.expect(t, bytes_match(secret[:], want_secret[:]))
	want_cc: [32]u8
	testing.expect(t, hex_fill("873dff81c02f525623fd1fe5167eac3a55a049de3d314bb42ee227ffed37d508", want_cc[:]))
	testing.expect(t, bytes_match(master.chain_code[:], want_cc[:]))
	fp, ferr := fingerprint(&ctx, master)
	testing.expect_value(t, ferr, Error.None)
	want_fp: [4]u8
	testing.expect(t, hex_fill("3442193e", want_fp[:]))
	testing.expect(t, bytes_match(fp[:], want_fp[:]))
	testing.expect_value(t, master.depth, 0)
	testing.expect_value(t, master.child_number, 0)
	testing.expect(t, master.is_private)
}

@(test)
test_tv5_invalid_serializations :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp.context_destroy(&ctx)
	testing.expect_value(t, len(TV5_INVALID), 16)
	for s, i in TV5_INVALID {
		got, err := from_string(&ctx, s)
		testing.expectf(t, err != .None, "TV5[%d] must be rejected: got err None key=%v", i, got.is_private)
		if i == len(TV5_INVALID) - 1 {
			testing.expectf(t, err == .Invalid_Checksum, "TV5 last must be Invalid_Checksum, got %v", err)
		}
	}
}

@(test)
test_anvil_evm_accounts :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp.context_destroy(&ctx)
	seed: [64]u8
	testing.expect(t, hex_fill(ANVIL_SEED_HEX, seed[:]))
	secrets := [3]string{ANVIL_SECRET_0, ANVIL_SECRET_1, ANVIL_SECRET_2}
	addrs := [3]string{ANVIL_ADDR_0, ANVIL_ADDR_1, ANVIL_ADDR_2}
	for idx in 0 ..< 3 {
		secret, err := evm_account_key(&ctx, seed[:], u32(idx))
		testing.expectf(t, err == .None, "anvil idx=%d err=%v", idx, err)
		want: [32]u8
		testing.expect(t, hex_fill(secrets[idx], want[:]))
		testing.expectf(t, bytes_match(secret[:], want[:]), "anvil idx=%d secret mismatch", idx)
		pub65, perr := secp.public_key_create_uncompressed(&ctx, secret)
		testing.expect_value(t, perr, secp.Error.None)
		addr, aerr := evm_types.address_from_pubkey65(pub65)
		testing.expect_value(t, aerr, evm_types.Error.None)
		want_addr, werr := evm_types.address_from_hex(addrs[idx])
		testing.expect_value(t, werr, evm_types.Error.None)
		testing.expectf(t, addr == want_addr, "anvil idx=%d address mismatch", idx)
		mem.zero_explicit(raw_data(&secret), size_of(secret))
	}
	// The high-level shortcut equals the explicit master/path derivation.
	master, merr := master_from_seed(&ctx, seed[:])
	testing.expect_value(t, merr, Error.None)
	derived, derr := derive_path(&ctx, master, "m/44'/60'/0'/0/0")
	key_wipe(&master)
	testing.expect_value(t, derr, Error.None)
	via_path := secret_of(derived)
	key_wipe(&derived)
	via_short, serr := evm_account_key(&ctx, seed[:], 0)
	testing.expect_value(t, serr, Error.None)
	defer mem.zero_explicit(raw_data(&via_short), size_of(via_short))
	testing.expect(t, bytes_match(via_path[:], via_short[:]))
}

@(test)
test_parse_path :: proc(t: ^testing.T) {
	out: [8]u32
	n, err := parse_path("m", out[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 0)
	n, err = parse_path("m/44'/60'/0'/0/0", out[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 5)
	testing.expect_value(t, out[0], 44 | HARDENED)
	testing.expect_value(t, out[1], 60 | HARDENED)
	testing.expect_value(t, out[2], HARDENED)
	testing.expect_value(t, out[3], 0)
	testing.expect_value(t, out[4], 0)
	// h and H suffixes are the same hardened marker.
	n2, err2 := parse_path("m/44h/60H/0'/0/0", out[:])
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, n2, 5)
	testing.expect_value(t, out[0], 44 | HARDENED)
	testing.expect_value(t, out[1], 60 | HARDENED)
	n3, err3 := parse_path("m/2147483647'", out[:])
	testing.expect_value(t, err3, Error.None)
	testing.expect_value(t, n3, 1)
	testing.expect_value(t, out[0], 0xFFFF_FFFF)
	small: [1]u32
	ns, serr := parse_path("m/0/1", small[:])
	testing.expect_value(t, serr, Error.Buffer_Too_Small)
	testing.expect_value(t, ns, 1)
	bad := [12]string{"", "M/0", "m/", "m//0", "m/-1", "m/2147483648", "m/0''", "m/0x", "m/ 0", "x/0", "mm", "m0"}
	for b in bad {
		_, berr := parse_path(b, out[:])
		testing.expectf(t, berr == .Invalid_Path, "parse_path(%q) err=%v want Invalid_Path", b, berr)
	}
}

@(test)
test_derive_child_and_public_derivation :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp.context_destroy(&ctx)
	seed: [16]u8
	testing.expect(t, hex_fill("000102030405060708090a0b0c0d0e0f", seed[:]))
	master, merr := master_from_seed(&ctx, seed[:])
	testing.expect_value(t, merr, Error.None)
	defer key_wipe(&master)
	child_priv, err := derive_child(&ctx, master, HARDENED)
	testing.expect_value(t, err, Error.None)
	master_pub, nerr := neuter(&ctx, master)
	testing.expect_value(t, nerr, Error.None)
	// Hardened from public is refused.
	denied, derr := derive_child(&ctx, master_pub, HARDENED)
	_ = denied
	testing.expect_value(t, derr, Error.Hardened_From_Public)
	// Non-hardened public derivation matches the neutered private child.
	child_pub_priv, perr := derive_child(&ctx, child_priv, 7)
	testing.expect_value(t, perr, Error.None)
	// Non-hardened derivation from the public master works and matches
	// the neutered private child at the same index.
	child_pub, cerr := derive_child(&ctx, master_pub, 0)
	testing.expect_value(t, cerr, Error.None)
	m0_priv, m0err := derive_child(&ctx, master, 0)
	testing.expect_value(t, m0err, Error.None)
	m0_neutered, mnerr := neuter(&ctx, m0_priv)
	testing.expect_value(t, mnerr, Error.None)
	testing.expect(t, serialize(child_pub) == serialize(m0_neutered))
	if m0_priv.is_private {
		key_wipe(&m0_priv)
	}
	// m/0' then /7 : derive public child of neutered m/0' at 7.
	neutered_child, nnerr := neuter(&ctx, child_priv)
	testing.expect_value(t, nnerr, Error.None)
	via_pub, verr := derive_child(&ctx, neutered_child, 7)
	testing.expect_value(t, verr, Error.None)
	want_neutered, werr := neuter(&ctx, child_pub_priv)
	testing.expect_value(t, werr, Error.None)
	testing.expect(t, serialize(via_pub) == serialize(want_neutered))
	if child_priv.is_private {
		key_wipe(&child_priv)
	}
	if child_pub_priv.is_private {
		key_wipe(&child_pub_priv)
	}
	// Depth 255 cannot derive further.
	deep := master
	deep.depth = 255
	_, deep_err := derive_child(&ctx, deep, 0)
	testing.expect_value(t, deep_err, Error.Depth_Overflow)
}

@(test)
test_seed_lengths_and_derive_path_errors :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp.context_destroy(&ctx)
	seed15: [15]u8
	_, err := master_from_seed(&ctx, seed15[:])
	testing.expect_value(t, err, Error.Invalid_Seed_Length)
	seed65: [65]u8
	_, err65 := master_from_seed(&ctx, seed65[:])
	testing.expect_value(t, err65, Error.Invalid_Seed_Length)
	_, err0 := master_from_seed(&ctx, {})
	testing.expect_value(t, err0, Error.Invalid_Seed_Length)
	seed16: [16]u8
	master, merr := master_from_seed(&ctx, seed16[:])
	testing.expect_value(t, merr, Error.None)
	defer key_wipe(&master)
	_, berr := derive_path(&ctx, master, "m//0")
	testing.expect_value(t, berr, Error.Invalid_Path)
	pub, nerr := neuter(&ctx, master)
	testing.expect_value(t, nerr, Error.None)
	_, herr := derive_path(&ctx, pub, "m/44'")
	testing.expect_value(t, herr, Error.Hardened_From_Public)
	// "m" alone is the identity derivation.
	same, serr := derive_path(&ctx, master, "m")
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, serialize(same) == serialize(master))
}

@(test)
test_ripemd160_vectors :: proc(t: ^testing.T) {
	cases := [5]struct {
		msg:  string,
		want: string,
	}{
		{"", "9c1185a5c5e9fc54612808977ee8f548b2258d31"},
		{"a", "0bdc9d2d256b3ee9daae347be6f4dc835a467ffe"},
		{"abc", "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc"},
		{"message digest", "5d0689ef49d2fae572b881b123a85ffa21595f36"},
		{"abcdefghijklmnopqrstuvwxyz", "f71c27109c692c1b56bbdceb5b9d2865b3708dbc"},
	}
	for c in cases {
		got := ripemd160.hash(transmute([]u8)c.msg)
		want: [20]u8
		testing.expect(t, hex_fill(c.want, want[:]))
		testing.expectf(t, bytes_match(got[:], want[:]), "ripemd160(%q) mismatch", c.msg)
	}
}

@(test)
test_key_wipe :: proc(t: ^testing.T) {
	ctx, ok := test_ctx(t)
	if !ok {
		return
	}
	defer secp.context_destroy(&ctx)
	seed: [16]u8
	master, err := master_from_seed(&ctx, seed[:])
	testing.expect_value(t, err, Error.None)
	key_wipe(&master)
	zero: Extended_Key
	testing.expect(t, master == zero)
}
