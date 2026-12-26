package onaz_tls

import "core:crypto"
import "core:crypto/ecdh"
import "core:crypto/mlkem"
import "core:testing"

x25519mlkem768_vector_seed_hex :: "0102030405060708090a0b0c0d0e0f10" +
	"1112131415161718191a1b1c1d1e1f20" +
	"2122232425262728292a2b2c2d2e2f30" +
	"3132333435363738393a3b3c3d3e3f40"

x25519mlkem768_vector_scalar_hex :: "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf" +
	"b0b1b2b3b4b5b6b7b8b9babbbcbdbebf"

// Server share and secret from OpenSSL 4.0.3 encapsulation to the fixed seed above.
x25519mlkem768_vector_server_hex :: "cce42217c1c164a8a876275b2377ee0c9e46a3f76bcf730c208e6638012f746ded0800a2d5d13f99d9daeeca37ae7a37" +
	"dcf74f5e64a69dd8bd3b152b360e76753c308a9715c82af60c453fa742078706264b7d7b8652e443c4333531a4db7f11" +
	"1932d8a7537e344dd1867917ac78604c23568cabf22c94304c61ffed3e5cdbc10ddfa8d1fddaa73da36e5fa572c93c67" +
	"7341f43414304234da765948a4172bd72f8ae476365feba6d6cb3661c725b6593d6db1f3ce511ce4dc1173eab605551e" +
	"9bd65a29fcf08e17829a10c8867bca02ccba96a1cf5eecacd93542c40f6c0b52a09bdd5bddb00c1ca90c3938f405c194" +
	"e75ba0595bc0c706b3d49e85b4edd00ccd13836498ec53374715e6a33b6ee96837ee455dd8e870b7f9ef190daf6ff38c" +
	"01b501fc9c21a41653805c8d0b730b4b784bd1f7b78dcc1208b00b6992c9716427290ba7d0f7184fedf6064d4578d7cd" +
	"b49161d16755851308794a005e20e2865296ca632b931690fde1501137112448f3faf58e36b6f68136a3c52820fa737a" +
	"8e032ec0f87c5d067b2c4aad49359d2ebb5e095096a6740775f52d811b79cb56df51358f66a9f85bccd50066a42c2a8b" +
	"7503158215657e3524d038357649fd01804baeb2f9118bad63a087f54282b8f00bcfd823571476f2119066e4a216de96" +
	"81e198c2b6141211e2b317888e0dd48f171e5a66cd456c44ffb81734e8337a51c2994e92d39e1d40dd9326af493c8f2a" +
	"64a776cdf6ffd37c5da4bbae033443dc22b8c5b53573538e1a6237c6bb7f582dd4abc2223cce954149a6feb11d9a284d" +
	"4d2471a13289bb5a54e367766f4f646422e35fe8f839e0afd3a5eba9e3250d899151dd7228a841e6beb971ccc29a4530" +
	"19b2311d2ca4d6443cff68e7448eaf7e2f78715821072e1eaebadaee53f4fd2c54559eb031e1a167d6166eb9e3456f63" +
	"d9107f6c98b0585fbba48f4894fdfed819cbdd74cd55eb341f70695de238e0e2291eb6d558eb923ea95f4056058a8efb" +
	"5cde97a12af98ede87baeb6c80ae7ac3133a43f97f8b11b6ec33bdd10e47d4961241dc360e68acf520b1b844ac1020c8" +
	"63b455d1715c8a86874020048784f4e788fd0e206f54951de655b21230568d4ae168ecd8d13b3d520ded1428f7579689" +
	"54c54a10555dcb45cf6c4d431164a092d63da4ddb6cd9f59b05f447926de3b77b662f3e3b241085d726866a25aa41aa4" +
	"5e98788f0eda2654fc494549c507e2fe2604266e61b01584aa6df51d9067a9a043ceabb58378a07e14ef328e1860e999" +
	"fd82270dd0332a77516425591d5165a8986b3bac033ea8ce8f5f150254b7f2e3c23b8d09b5fb6525783711fcc9f9ee8b" +
	"163ad925133d43791a44fc02334521ab9c441c0cd405100449368d6d4b87515ba22e1785a72983e2461643d2ebe3ad4a" +
	"7b5a901b15f7e65640ff6a49a3721de76238fe0a0dc8742426b9c5f3333af3c3883c77accac3d0bea05b44de18a2934a" +
	"65953bdffdf8841627cc092a8eaf9ff280f3efb51844766c277383ee9fce9584a6adb3bbd4df0aef5c4d7c08384258e9" +
	"88a2047388c4dd7f11ceeaec8e5c300a"

x25519mlkem768_vector_secret_hex :: "c86f9c97e52b2ee0c98bd4220b4712ed4e2c5d4ab2191d7c5cca709b05a0f6099ece74342c428612774e9ff3a1f0934b" +
	"cc94747a48a086200bbab560ecc54842"

@(private)
state_bytes :: proc(state: ^X25519MLKEM768_State) -> []u8 {
	return ([^]u8)(state)[:size_of(X25519MLKEM768_State)]
}

@(private)
all_zero :: proc(b: []u8) -> bool {
	for v in b {
		if v != 0 {
			return false
		}
	}
	return true
}

@(private)
expect_zero :: proc(t: ^testing.T, b: []u8, msg: string) {
	testing.expect(t, all_zero(b), msg)
}

// test_make_server builds a valid server share and the matching secret.
@(private)
test_make_server :: proc(t: ^testing.T, state: ^X25519MLKEM768_State, server_share, expected: []u8) -> bool {
	client_share: [X25519MLKEM768_CLIENT_SHARE_SIZE]u8 = {}
	if err := x25519mlkem768_client_share(state, client_share[:]); err != .None {
		testing.expectf(t, false, "client share: %v", err)
		return false
	}
	mlkem_secret: [32]u8 = {}
	defer crypto.zero_explicit(&mlkem_secret, size_of(mlkem_secret))
	if !mlkem.encaps_ek_raw_bytes(
		.ML_KEM_768,
		client_share[:X25519MLKEM768_MLKEM_EK_SIZE],
		mlkem_secret[:],
		server_share[:X25519MLKEM768_MLKEM_CT_SIZE],
	) {
		testing.expect(t, false, "ml-kem encapsulation")
		return false
	}
	srv_priv: ecdh.Private_Key = {}
	defer ecdh.private_key_clear(&srv_priv)
	if !ecdh.private_key_generate(&srv_priv, .X25519) {
		testing.expect(t, false, "server x25519 key")
		return false
	}
	ecdh.private_key_public_bytes(&srv_priv, server_share[X25519MLKEM768_MLKEM_CT_SIZE:])
	peer: ecdh.Public_Key = {}
	if !ecdh.public_key_set_bytes(&peer, .X25519, client_share[X25519MLKEM768_MLKEM_EK_SIZE:]) {
		testing.expect(t, false, "client x25519 public")
		return false
	}
	x_secret: [32]u8 = {}
	defer crypto.zero_explicit(&x_secret, size_of(x_secret))
	if !ecdh.ecdh(&srv_priv, &peer, x_secret[:]) {
		testing.expect(t, false, "server x25519 ecdh")
		return false
	}
	copy(expected[:32], mlkem_secret[:])
	copy(expected[32:], x_secret[:])
	return true
}

@(test)
test_x25519mlkem768_both_sides_agree :: proc(t: ^testing.T) {
	state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&state)
	server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
	expected: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	if !test_make_server(t, &state, server_share[:], expected[:]) {
		return
	}
	got: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	defer crypto.zero_explicit(&got, size_of(got))
	if err := x25519mlkem768_shared_secret(&state, server_share[:], got[:]); err != .None {
		testing.expectf(t, false, "shared secret: %v", err)
		return
	}
	testing.expect_value(t, got, expected)
}

@(test)
test_x25519mlkem768_openssl_vector :: proc(t: ^testing.T) {
	seed := decode_hex(t, x25519mlkem768_vector_seed_hex)
	defer delete(seed)
	scalar := decode_hex(t, x25519mlkem768_vector_scalar_hex)
	defer delete(scalar)
	server_share := decode_hex(t, x25519mlkem768_vector_server_hex)
	defer delete(server_share)
	testing.expect_value(t, len(seed), 64)
	testing.expect_value(t, len(scalar), 32)
	testing.expect_value(t, len(server_share), X25519MLKEM768_SERVER_SHARE_SIZE)
	state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&state)
	testing.expect(t, mlkem.decapsulation_key_set_bytes(&state.mlkem_dk, .ML_KEM_768, seed), "set seed")
	testing.expect(t, ecdh.private_key_set_bytes(&state.x25519_priv, .X25519, scalar), "set scalar")
	got: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	defer crypto.zero_explicit(&got, size_of(got))
	if err := x25519mlkem768_shared_secret(&state, server_share, got[:]); err != .None {
		testing.expectf(t, false, "shared secret: %v", err)
		return
	}
	expect_hex(t, got[:], x25519mlkem768_vector_secret_hex, "openssl shared secret")
}

@(test)
test_x25519mlkem768_wrong_lengths :: proc(t: ^testing.T) {
	// Client share output length must be exactly 1216 bytes.
	for n in ([2]int{1215, 1217}) {
		state: X25519MLKEM768_State = {}
		full: [X25519MLKEM768_CLIENT_SHARE_SIZE]u8 = {}
		if err := x25519mlkem768_client_share(&state, full[:]); err != .None {
			testing.expectf(t, false, "client share setup: %v", err)
			continue
		}
		bad_out: [1217]u8 = {}
		err := x25519mlkem768_client_share(&state, bad_out[:n])
		testing.expect(t, err != .None, "client share wrong output length must fail")
		expect_zero(t, state_bytes(&state), "state cleared on client share length error")
	}

	// Server share length must be exactly 1120 bytes.
	share_buf: [1220]u8 = {}
	for n in ([4]int{0, 1119, 1121, 1220}) {
		state: X25519MLKEM768_State = {}
		server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
		expected: [X25519MLKEM768_SECRET_SIZE]u8 = {}
		if !test_make_server(t, &state, server_share[:], expected[:]) {
			continue
		}
		copy(share_buf[:], server_share[:])
		got: [X25519MLKEM768_SECRET_SIZE]u8 = {}
		for &v in got {
			v = 0xAA
		}
		err := x25519mlkem768_shared_secret(&state, share_buf[:n], got[:])
		testing.expect(t, err != .None, "server share wrong length must fail")
		expect_zero(t, got[:], "secret cleared on server share length error")
	}

	// Shared secret output length must be exactly 64 bytes.
	for n in ([2]int{63, 65}) {
		state: X25519MLKEM768_State = {}
		server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
		expected: [X25519MLKEM768_SECRET_SIZE]u8 = {}
		if !test_make_server(t, &state, server_share[:], expected[:]) {
			continue
		}
		bad_out: [65]u8 = {}
		for &v in bad_out {
			v = 0xAA
		}
		err := x25519mlkem768_shared_secret(&state, server_share[:], bad_out[:n])
		testing.expect(t, err != .None, "secret wrong output length must fail")
		expect_zero(t, bad_out[:n], "output cleared on secret length error")
		expect_zero(t, state_bytes(&state), "state cleared on secret length error")
	}
}

@(test)
test_x25519mlkem768_rejects_bad_inputs :: proc(t: ^testing.T) {
	// An all-zero X25519 share must fail without writing a partial secret.
	state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&state)
	server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
	expected: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	if test_make_server(t, &state, server_share[:], expected[:]) {
		for i in X25519MLKEM768_MLKEM_CT_SIZE ..< X25519MLKEM768_SERVER_SHARE_SIZE {
			server_share[i] = 0
		}
		got: [X25519MLKEM768_SECRET_SIZE]u8 = {}
		for &v in got {
			v = 0xAA
		}
		err := x25519mlkem768_shared_secret(&state, server_share[:], got[:])
		testing.expect(t, err != .None, "all-zero x25519 share must fail")
		expect_zero(t, got[:], "secret cleared on all-zero x25519")
		expect_zero(t, state_bytes(&state), "state cleared on all-zero x25519")
	}

	// An uninitialized state is an error, not a panic.
	empty: X25519MLKEM768_State = {}
	zero_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
	got: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	for &v in got {
		v = 0xAA
	}
	err := x25519mlkem768_shared_secret(&empty, zero_share[:], got[:])
	testing.expect(t, err != .None, "uninitialized state must fail")
	expect_zero(t, got[:], "secret cleared on invalid state")
}

@(test)
test_x25519mlkem768_flipped_ciphertext :: proc(t: ^testing.T) {
	state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&state)
	server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
	expected: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	if !test_make_server(t, &state, server_share[:], expected[:]) {
		return
	}
	secret1: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	defer crypto.zero_explicit(&secret1, size_of(secret1))
	if err := x25519mlkem768_shared_secret(&state, server_share[:], secret1[:]); err != .None {
		testing.expectf(t, false, "first shared secret: %v", err)
		return
	}
	testing.expect_value(t, secret1, expected)
	server_share[0] ~= 0x01
	secret2: [X25519MLKEM768_SECRET_SIZE]u8 = {}
	defer crypto.zero_explicit(&secret2, size_of(secret2))
	if err := x25519mlkem768_shared_secret(&state, server_share[:], secret2[:]); err != .None {
		testing.expectf(t, false, "second shared secret: %v", err)
		return
	}
	testing.expect(t, secret2 != secret1, "flipped ciphertext must give a different secret")
}

@(test)
test_x25519mlkem768_clear_zeroes_state :: proc(t: ^testing.T) {
	state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&state)
	client_share: [X25519MLKEM768_CLIENT_SHARE_SIZE]u8 = {}
	if err := x25519mlkem768_client_share(&state, client_share[:]); err != .None {
		testing.expectf(t, false, "client share: %v", err)
		return
	}
	testing.expect(t, !all_zero(state_bytes(&state)), "state holds key material before clear")
	x25519mlkem768_clear(&state)
	expect_zero(t, state_bytes(&state), "state must be zero after clear")
	x25519mlkem768_clear(nil)
}
