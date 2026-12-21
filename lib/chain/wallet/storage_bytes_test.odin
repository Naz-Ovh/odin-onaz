package wallet

import "core:mem"
import "core:testing"
import vault "onaz:crypto/vault"

// Pre-change native wallet_save reference: 436-byte OWAL container produced
// by wallet_import_mnemonic(TEST_PHRASE, "", TEST_PASSWORD, LIGHT_KDF) with
// Evm/Solana/Hedera_Ed25519 accounts "main"/"sol"/"hed" and Hedera id
// "0.0.1234", then locked. Do not regenerate; tests keep old-file compatibility.
OLD_WALLET_FIXTURE_HEX ::
	"4f57414c0100df000000030000000000000000040000006d61696e2a0000003078663339466436653531616164383846" +
	"36463463653661423838323732373963666646623932323636010000000003000000736f6c2b0000006f655966364b41" +
	"4a6b4c59684275523843694763364c34443458746665707238356675446741396b713936030000000003000000686564" +
	"400000003437346239373262326532336434633163393562343033376461613766346137356666623063373130313430" +
	"336462626430633634326338383839373831396401000000030000000008000000302e302e31323334af39802624fc8c" +
	"1243740a784ae7798490c52ec18239748c3cdf8f589c464d4c4f4e5a5601200000000100000001000000fa0a62ac8e77" +
	"613680a752eab70510b1012c87dd40102e49fc3382c8ed1a79b55ad589e0684267118ffbf56024c9381b6735277a0b16" +
	"e6d0647fac0ae931c9af7917a5ef88bdd711f25eaf2f4f1e44e246da411cba6a5c21905d13819d49dc42a0e19951a499" +
	"774974ed1f0015c4422e4602d254107937e29799262be9b2207d716fa2a51aef84dc27d1b7aa64cd3b088ab36bae4861" +
	"34c65258"

@(private)
storage_hex_nibble :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10, true
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10, true
	}
	return 0, false
}

@(private, require_results)
storage_hex_decode :: proc(hex: string, allocator := context.allocator) -> ([]u8, bool) {
	if len(hex) == 0 || len(hex) % 2 != 0 {
		return nil, false
	}
	out, aerr := make([]u8, len(hex) / 2, allocator)
	if aerr != nil {
		return nil, false
	}
	for i in 0 ..< len(out) {
		hi, hi_ok := storage_hex_nibble(hex[2 * i])
		lo, lo_ok := storage_hex_nibble(hex[2 * i + 1])
		if !hi_ok || !lo_ok {
			delete(out, allocator)
			return nil, false
		}
		out[i] = (hi << 4) | lo
	}
	return out, true
}

@(private)
storage_expect_same_bytes :: proc(t: ^testing.T, got, want: []u8) {
	testing.expect_value(t, len(got), len(want))
	if len(got) != len(want) {
		return
	}
	for i in 0 ..< len(got) {
		if got[i] != want[i] {
			testing.expectf(t, false, "byte %d differs: %d != %d", i, got[i], want[i])
			return
		}
	}
	testing.expect(t, true)
}

@(private)
storage_expect_fixture_wallet :: proc(t: ^testing.T, w: ^Wallet) {
	testing.expect(t, !wallet_unlocked(w))
	accounts := account_list(w)
	testing.expect_value(t, len(accounts), 3)
	if len(accounts) != 3 {
		return
	}
	testing.expect_value(t, accounts[0].chain, Chain.Evm)
	testing.expect_value(t, accounts[0].label, "main")
	testing.expect_value(t, accounts[0].address_string, EVM_ADDR_0)
	testing.expect_value(t, accounts[1].chain, Chain.Solana)
	testing.expect_value(t, accounts[1].label, "sol")
	testing.expect_value(t, accounts[1].address_string, SOLANA_ADDR_0)
	testing.expect_value(t, accounts[2].chain, Chain.Hedera_Ed25519)
	testing.expect_value(t, accounts[2].label, "hed")
	testing.expect_value(t, accounts[2].address_string, HEDERA_ED_ADDR_0)
	id, has_id := hedera_id_get(w, Account_Handle(2))
	testing.expect(t, has_id && id == "0.0.1234")
	mapped, merr := account_address(w, Account_Handle(2))
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, mapped, "0.0.1234")
	msg := transmute([]u8)string("locked")
	_, locked_err := sign_message(w, 0, msg)
	testing.expect_value(t, locked_err, .Locked)
}

@(test)
test_wallet_bytes_pre_change_fixture_compat :: proc(t: ^testing.T) {
	fixture, ok := storage_hex_decode(OLD_WALLET_FIXTURE_HEX)
	testing.expect(t, ok)
	defer delete(fixture, context.allocator)
	testing.expect_value(t, len(fixture), 436)

	loaded, err := wallet_from_bytes(fixture, context.allocator)
	testing.expect_value(t, err, Error.None)
	defer wallet_destroy(&loaded)
	storage_expect_fixture_wallet(t, &loaded)

	// Encoding the old fixture is byte-identical before and after unlock.
	encoded, eerr := wallet_to_bytes(&loaded, context.allocator)
	testing.expect_value(t, eerr, Error.None)
	if eerr == Error.None {
		storage_expect_same_bytes(t, encoded, fixture)
		delete(encoded, context.allocator)
	}
	testing.expect_value(t, wallet_unlock(&loaded, "wrong password"), .Invalid_Password)
	testing.expect_value(t, wallet_unlock(&loaded, TEST_PASSWORD), Error.None)
	testing.expect(t, wallet_unlocked(&loaded))
	sig, serr := sign_message(&loaded, 0, transmute([]u8)string("fixture unlock"))
	testing.expect_value(t, serr, Error.None)
	message_signature_destroy(&sig)
	encoded2, eerr2 := wallet_to_bytes(&loaded, context.allocator)
	testing.expect_value(t, eerr2, Error.None)
	if eerr2 == Error.None {
		storage_expect_same_bytes(t, encoded2, fixture)
		delete(encoded2, context.allocator)
	}

	// Decoding borrows input only: zeroing bytes does not affect the wallet.
	borrowed, bok := storage_hex_decode(OLD_WALLET_FIXTURE_HEX)
	testing.expect(t, bok)
	defer delete(borrowed, context.allocator)
	loaded2, err2 := wallet_from_bytes(borrowed, context.allocator)
	testing.expect_value(t, err2, Error.None)
	defer wallet_destroy(&loaded2)
	for i in 0 ..< len(borrowed) {
		borrowed[i] = 0
	}
	testing.expect_value(t, wallet_unlock(&loaded2, TEST_PASSWORD), Error.None)
	sig2, serr2 := sign_message(&loaded2, 0, transmute([]u8)string("borrowed input"))
	testing.expect_value(t, serr2, Error.None)
	message_signature_destroy(&sig2)
}

@(test)
test_wallet_bytes_encode_caller_buffer_and_allocations :: proc(t: ^testing.T) {
	fixture, ok := storage_hex_decode(OLD_WALLET_FIXTURE_HEX)
	testing.expect(t, ok)
	defer delete(fixture, context.allocator)
	w, err := wallet_from_bytes(fixture, context.allocator)
	testing.expect_value(t, err, Error.None)
	defer wallet_destroy(&w)
	size, size_err := wallet_bytes_size(&w)
	testing.expect_value(t, size_err, Error.None)
	testing.expect_value(t, size, len(fixture))

	// Caller-owned buffer: zero heap, only required prefix written, tail kept.
	dst := make([]u8, size + 32, context.allocator)
	defer delete(dst, context.allocator)
	for i in 0 ..< len(dst) {
		dst[i] = 0xa5
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	prev_alloc := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	encoded_len, enc_err := wallet_bytes_encode(&w, dst)
	context.allocator = prev_alloc
	testing.expect_value(t, enc_err, Error.None)
	testing.expect_value(t, encoded_len, size)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	mem.tracking_allocator_destroy(&track)
	storage_expect_same_bytes(t, dst[:size], fixture)
	for i in size ..< len(dst) {
		if dst[i] != 0xa5 {
			testing.expectf(t, false, "tail byte %d modified: %d", i, dst[i])
			break
		}
	}

	// Short buffer rejects before writing anything.
	short := make([]u8, size - 1, context.allocator)
	defer delete(short, context.allocator)
	for i in 0 ..< len(short) {
		short[i] = 0x5c
	}
	short_len, short_err := wallet_bytes_encode(&w, short)
	testing.expect_value(t, short_len, 0)
	testing.expect_value(t, short_err, .Invalid_Payload)
	for i in 0 ..< len(short) {
		if short[i] != 0x5c {
			testing.expectf(t, false, "short buffer byte %d modified: %d", i, short[i])
			break
		}
	}

	// Owned encode performs exactly one output allocation.
	mem.tracking_allocator_init(&track, context.allocator)
	owned, oerr := wallet_to_bytes(&w, mem.tracking_allocator(&track))
	testing.expect_value(t, oerr, Error.None)
	if oerr == Error.None {
		testing.expect_value(t, track.total_allocation_count, i64(1))
		testing.expect_value(t, len(track.allocation_map), 1)
		storage_expect_same_bytes(t, owned, fixture)
		delete(owned, mem.tracking_allocator(&track))
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	mem.tracking_allocator_destroy(&track)

	// Overlapping input/output is rejected before any write.
	backing: [1024]u8
	for i in 0 ..< len(backing) {
		backing[i] = 0x7e
	}
	overlap_wallet := Wallet{secret_blob = backing[:512]}
	overlap_size, overlap_size_err := wallet_bytes_size(&overlap_wallet)
	testing.expect_value(t, overlap_size_err, Error.None)
	testing.expect_value(t, overlap_size, 594)
	overlap_len, overlap_err := wallet_bytes_encode(&overlap_wallet, backing[:594])
	testing.expect_value(t, overlap_len, 0)
	testing.expect_value(t, overlap_err, .Invalid_Payload)
	for i in 0 ..< len(backing) {
		if backing[i] != 0x7e {
			testing.expectf(t, false, "overlap backing byte %d modified: %d", i, backing[i])
			break
		}
	}
}

@(test)
test_wallet_bytes_new_wallet_locked_unlocked_roundtrip :: proc(t: ^testing.T) {
	w, ierr := wallet_import_mnemonic(TEST_PHRASE, "", TEST_PASSWORD, context.allocator, LIGHT_KDF)
	testing.expect_value(t, ierr, Error.None)
	defer wallet_destroy(&w)
	_, aerr := account_add(&w, .Evm, 0, "main")
	testing.expect_value(t, aerr, Error.None)
	wallet_lock(&w)
	bytes, berr := wallet_to_bytes(&w, context.allocator)
	testing.expect_value(t, berr, Error.None)
	defer delete(bytes, context.allocator)

	loaded, lerr := wallet_from_bytes(bytes, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer wallet_destroy(&loaded)
	testing.expect(t, !wallet_unlocked(&loaded))
	accounts := account_list(&loaded)
	testing.expect_value(t, len(accounts), 1)
	if len(accounts) == 1 {
		testing.expect_value(t, accounts[0].label, "main")
		testing.expect_value(t, accounts[0].address_string, EVM_ADDR_0)
	}
	_, locked_err := sign_message(&loaded, 0, transmute([]u8)string("no"))
	testing.expect_value(t, locked_err, .Locked)
	testing.expect_value(t, wallet_unlock(&loaded, TEST_PASSWORD), Error.None)
	sig, serr := sign_message(&loaded, 0, transmute([]u8)string("yes"))
	testing.expect_value(t, serr, Error.None)
	message_signature_destroy(&sig)
	reencoded, rerr := wallet_to_bytes(&loaded, context.allocator)
	testing.expect_value(t, rerr, Error.None)
	if rerr == Error.None {
		storage_expect_same_bytes(t, reencoded, bytes)
		delete(reencoded, context.allocator)
	}
}

@(test)
test_wallet_bytes_native_file_parity :: proc(t: ^testing.T) {
	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)
	fixture, ok := storage_hex_decode(OLD_WALLET_FIXTURE_HEX)
	testing.expect(t, ok)
	defer delete(fixture, context.allocator)

	testing.expect_value(t, vault.save_file(path, fixture), vault.Error.None)
	loaded, lerr := wallet_load(path, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer wallet_destroy(&loaded)
	storage_expect_fixture_wallet(t, &loaded)
	testing.expect_value(t, wallet_unlock(&loaded, TEST_PASSWORD), Error.None)

	testing.expect_value(t, wallet_save(&loaded, path), Error.None)
	saved, serr := vault.load_file(path, context.allocator)
	testing.expect_value(t, serr, vault.Error.None)
	defer delete(saved, context.allocator)
	storage_expect_same_bytes(t, saved, fixture)

	testing.expect_value(t, wallet_save(nil, path), Error.Invalid_Account)
}
