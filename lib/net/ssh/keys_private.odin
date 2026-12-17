// OpenSSH PROTOCOL.key private key parser (encrypted and unencrypted),
// split from keys.odin to keep both files under the size cap.
package ssh

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/chacha20"
import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/poly1305"
import "core:crypto/rsa"
import "core:encoding/base64"
import "core:math/big"
import "onaz:crypto/bcrypt_pbkdf"

@(private)
Private_Key_Cipher :: enum u8 {
	None,
	AES128_CTR,
	AES256_CTR,
	AES128_GCM,
	AES256_GCM,
	ChaCha20_Poly1305,
}

@(private)
Key_Cipher_Params :: struct {
	key_len:   int,
	iv_len:    int,
	block_len: int,
	auth_len:  int,
}

@(private, require_results)
key_cipher_params :: proc(name: string) -> (kind: Private_Key_Cipher, p: Key_Cipher_Params, ok: bool) {
	switch name {
	case "none":
		return .None, Key_Cipher_Params{0, 0, 8, 0}, true
	case "aes128-ctr":
		return .AES128_CTR, Key_Cipher_Params{16, 16, 16, 0}, true
	case "aes256-ctr":
		return .AES256_CTR, Key_Cipher_Params{32, 16, 16, 0}, true
	case "aes128-gcm@openssh.com":
		return .AES128_GCM, Key_Cipher_Params{16, 12, 16, 16}, true
	case "aes256-gcm@openssh.com":
		return .AES256_GCM, Key_Cipher_Params{32, 12, 16, 16}, true
	case "chacha20-poly1305@openssh.com":
		return .ChaCha20_Poly1305, Key_Cipher_Params{64, 0, 8, 16}, true
	}
	return .None, Key_Cipher_Params{}, false
}

@(private, require_results)
find_sub_bytes :: proc(hay, needle: []u8) -> int {
	if len(needle) == 0 {
		return 0
	}
	if len(needle) > len(hay) {
		return -1
	}
	for i in 0 ..= len(hay) - len(needle) {
		matched := true
		for j in 0 ..< len(needle) {
			if hay[i + j] != needle[j] {
				matched = false
				break
			}
		}
		if matched {
			return i
		}
	}
	return -1
}

@(private, require_results)
bytes_equal :: proc(a, b: []u8) -> bool {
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
decode_openssh_pem :: proc(pem_data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	begin := "-----BEGIN OPENSSH PRIVATE KEY-----"
	end := "-----END OPENSSH PRIVATE KEY-----"
	bi := find_sub_bytes(pem_data, transmute([]u8)begin)
	if bi < 0 {
		return nil, .Invalid_Key
	}
	start := bi + len(begin)
	ei := find_sub_bytes(pem_data[start:], transmute([]u8)end)
	if ei < 0 {
		return nil, .Invalid_Key
	}
	region := pem_data[start:start + ei]
	clean, aerr := make([]u8, len(region), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(clean, allocator)
	n := 0
	for c in region {
		if c == '\n' || c == '\r' || c == ' ' || c == '\t' {
			continue
		}
		clean[n] = c
		n += 1
	}
	clean = clean[:n]
	decoded_len, derr := base64.decoded_len(transmute(string)clean, base64.DEC_TABLE, {.Strict})
	if derr != .None || decoded_len <= 0 {
		return nil, .Invalid_Key
	}
	out, oerr := make([]u8, decoded_len, allocator)
	if oerr != nil {
		return nil, .Out_Of_Memory
	}
	decoded, decerr := base64.decode_into_buf(out, transmute(string)clean, base64.DEC_TABLE, {.Strict})
	if decerr != nil || len(decoded) != decoded_len {
		delete(out, allocator)
		return nil, .Invalid_Key
	}
	return out, .None
}

// parse_openssh_private_key parses an OpenSSH PROTOCOL.key private key.
@(require_results)
parse_openssh_private_key :: proc(
	pem_data: []u8,
	passphrase: []u8 = nil,
	allocator := context.allocator,
) -> (Private_Key, Error) {
	priv: Private_Key = {}
	decoded, derr := decode_openssh_pem(pem_data, allocator)
	if derr != .None {
		return priv, derr
	}
	defer {
		crypto.zero_explicit(raw_data(decoded), len(decoded))
		delete(decoded, allocator)
	}
	env, eerr := parse_key_envelope(decoded)
	if eerr != .None {
		return priv, eerr
	}
	outer, plain, serr := decrypt_private_section(env, passphrase)
	if serr != .None {
		return priv, serr
	}
	parsed, perr := parse_decrypted_private_section(plain, allocator)
	if perr != .None {
		return priv, perr
	}
	derived, derr3 := private_key_public(&parsed)
	if derr3 != .None || !public_key_equal(&outer, &derived) {
		public_key_destroy(&derived)
		private_key_destroy(&parsed)
		return priv, .Invalid_Key
	}
	public_key_destroy(&derived)
	return parsed, .None
}

@(private)
Private_Envelope :: struct {
	cipher_kind: Private_Key_Cipher,
	params:      Key_Cipher_Params,
	kdf_name:    []u8,
	kdf_opts:    []u8,
	pub_blob:    []u8,
	enc_data:    []u8,
	enc_len:     int,
}

@(private, require_results)
parse_key_envelope :: proc(decoded: []u8) -> (env: Private_Envelope, err: Error) {
	r: Wire_Reader
	reader_init(&r, decoded)
	magic := "openssh-key-v1\x00"
	mb, merr := reader_take(&r, len(magic))
	if merr != .None || !bytes_equal(mb, transmute([]u8)magic) {
		return env, .Invalid_Key
	}
	cipher_s, cerr := reader_string(&r)
	kdf_s, kerr := reader_string(&r)
	kdf_opts, koerr := reader_string(&r)
	if cerr != .None || kerr != .None || koerr != .None {
		return env, .Invalid_Key
	}
	nkeys, nerr := reader_u32(&r)
	if nerr != .None || nkeys != 1 {
		return env, .Invalid_Key
	}
	pub_blob, pberr := reader_string(&r)
	if pberr != .None {
		return env, .Invalid_Key
	}
	enc_len_u32, elerr := reader_u32(&r)
	if elerr != .None {
		return env, .Invalid_Key
	}
	cipher_kind, params, cok := key_cipher_params(string(cipher_s))
	if !cok {
		return env, .Unsupported_Algorithm
	}
	enc_len := int(enc_len_u32)
	if enc_len <= 0 || enc_len % params.block_len != 0 {
		return env, .Invalid_Key
	}
	rem := reader_remaining(&r)
	if enc_len > rem || rem != enc_len + params.auth_len {
		return env, .Invalid_Key
	}
	enc_data, eerr := reader_take(&r, enc_len + params.auth_len)
	if eerr != .None {
		return env, .Invalid_Key
	}
	env = Private_Envelope{
		cipher_kind = cipher_kind,
		params      = params,
		kdf_name    = kdf_s,
		kdf_opts    = kdf_opts,
		pub_blob    = pub_blob,
		enc_data    = enc_data,
		enc_len     = enc_len,
	}
	return env, .None
}

@(private, require_results)
derive_private_key_material :: proc(env: Private_Envelope, passphrase: []u8, key_mat: []u8) -> Error {
	if env.cipher_kind == .None {
		if string(env.kdf_name) != "none" {
			return .Invalid_Key
		}
		return .None
	}
	if string(env.kdf_name) != "bcrypt" {
		return .Unsupported_Algorithm
	}
	if len(passphrase) == 0 {
		return .Wrong_Passphrase
	}
	kr: Wire_Reader
	reader_init(&kr, env.kdf_opts)
	salt, serr := reader_string(&kr)
	rounds, rerr := reader_u32(&kr)
	if serr != .None || rerr != .None || reader_expect_end(&kr) != .None {
		return .Invalid_Key
	}
	if len(salt) == 0 || rounds == 0 || rounds > (1 << 20) {
		return .Invalid_Key
	}
	total := env.params.key_len + env.params.iv_len
	if total <= 0 || total > len(key_mat) {
		return .Invalid_Key
	}
	berr := bcrypt_pbkdf.derive_into(key_mat[:total], passphrase, salt, rounds)
	if berr != .None {
		return .Wrong_Passphrase if berr == .Empty_Passphrase else .Invalid_Key
	}
	return .None
}

@(private, require_results)
decrypt_private_section :: proc(env: Private_Envelope, passphrase: []u8) -> (outer: Public_Key, plain: []u8, err: Error) {
	pub, oerr := public_key_from_blob(env.pub_blob)
	if oerr != .None {
		return outer, nil, oerr
	}
	outer = pub
	key_mat: [128]u8 = {}
	defer crypto.zero_explicit(&key_mat, size_of(key_mat))
	if kerr := derive_private_key_material(env, passphrase, key_mat[:]); kerr != .None {
		return outer, nil, kerr
	}
	plain = env.enc_data[:env.enc_len]
	tag := env.enc_data[env.enc_len:]
	if derr := decrypt_key_section(env.cipher_kind, env.params, key_mat[:], plain, tag); derr != .None {
		return outer, nil, derr
	}
	return outer, plain, .None
}

@(private, require_results)
parse_decrypted_private_section :: proc(plain: []u8, allocator := context.allocator) -> (Private_Key, Error) {
	pr: Wire_Reader
	reader_init(&pr, plain)
	c1, ce1 := reader_u32(&pr)
	c2, ce2 := reader_u32(&pr)
	if ce1 != .None || ce2 != .None {
		return Private_Key{}, .Invalid_Key
	}
	if c1 != c2 {
		return Private_Key{}, .Wrong_Passphrase
	}
	keytype, kt_err := reader_string(&pr)
	if kt_err != .None {
		return Private_Key{}, .Invalid_Key
	}
	parsed, ferr := parse_private_fields(&pr, string(keytype), allocator)
	if ferr != .None {
		private_key_destroy(&parsed)
		return Private_Key{}, ferr
	}
	_, cmt_err := reader_string(&pr)
	if cmt_err != .None {
		private_key_destroy(&parsed)
		return Private_Key{}, .Invalid_Key
	}
	expected: u8 = 1
	for reader_remaining(&pr) > 0 {
		b, berr := reader_u8(&pr)
		if berr != .None || b != expected {
			private_key_destroy(&parsed)
			return Private_Key{}, .Invalid_Key
		}
		expected += 1
	}
	return parsed, .None
}

@(private, require_results)
decrypt_key_section :: proc(
	kind: Private_Key_Cipher,
	params: Key_Cipher_Params,
	key_mat: []u8,
	plain: []u8,
	tag: []u8,
) -> Error {
	switch kind {
	case .None:
		return .None
	case .AES128_CTR, .AES256_CTR:
		ctx: aes.Context_CTR = {}
		aes.init_ctr(&ctx, key_mat[:params.key_len], key_mat[params.key_len:params.key_len + params.iv_len])
		defer aes.reset_ctr(&ctx)
		aes.xor_bytes_ctr(&ctx, plain, plain)
		return .None
	case .AES128_GCM, .AES256_GCM:
		if len(tag) != aes.GCM_TAG_SIZE {
			return .Invalid_Key
		}
		ctx: aes.Context_GCM = {}
		aes.init_gcm(&ctx, key_mat[:params.key_len])
		defer aes.reset_gcm(&ctx)
		iv := key_mat[params.key_len:params.key_len + params.iv_len]
		if !aes.open_gcm(&ctx, plain, iv, nil, plain, tag) {
			return .Wrong_Passphrase
		}
		return .None
	case .ChaCha20_Poly1305:
		if len(tag) != poly1305.TAG_SIZE || len(key_mat) < 64 {
			return .Invalid_Key
		}
		nonce: [12]u8 = {}
		ctx: chacha20.Context = {}
		defer chacha20.reset(&ctx)
		chacha20.init(&ctx, key_mat[:32], nonce[:])
		chacha20.seek(&ctx, 0)
		poly_key: [32]u8 = {}
		defer crypto.zero_explicit(&poly_key, size_of(poly_key))
		chacha20.keystream_bytes(&ctx, poly_key[:])
		if !poly1305.verify(tag, plain, poly_key[:]) {
			return .Wrong_Passphrase
		}
		chacha20.seek(&ctx, 1)
		chacha20.xor_bytes(&ctx, plain, plain)
		return .None
	}
	return .Invalid_Key
}

@(private, require_results)
parse_private_fields :: proc(r: ^Wire_Reader, keytype: string, allocator := context.allocator) -> (Private_Key, Error) {
	switch keytype {
	case SIG_ALG_ED25519:
		return parse_private_ed25519(r)
	case SIG_ALG_ECDSA_P256, SIG_ALG_ECDSA_P384:
		return parse_private_ecdsa(r, keytype)
	case "ssh-rsa":
		return parse_private_rsa(r, allocator)
	case:
		return Private_Key{}, .Unsupported_Algorithm
	}
}

@(private, require_results)
parse_private_ed25519 :: proc(r: ^Wire_Reader) -> (Private_Key, Error) {
	p: Private_Key = {}
	pub_s, pub_err := reader_string(r)
	priv_s, priv_err := reader_string(r)
	if pub_err != .None || priv_err != .None || len(pub_s) != ed25519.PUBLIC_KEY_SIZE ||
		len(priv_s) != ed25519.PRIVATE_KEY_SIZE * 2 {
		return p, .Invalid_Key
	}
	if crypto.compare_constant_time(pub_s, priv_s[32:]) != 1 {
		return p, .Invalid_Key
	}
	if !ed25519.private_key_set_bytes(&p.ed, priv_s[:ed25519.PRIVATE_KEY_SIZE]) {
		return p, .Invalid_Key
	}
	check: [ed25519.PUBLIC_KEY_SIZE]u8 = {}
	ed25519.private_key_public_bytes(&p.ed, check[:])
	if crypto.compare_constant_time(check[:], pub_s) != 1 {
		ed25519.private_key_clear(&p.ed)
		return p, .Invalid_Key
	}
	p.kind = .Ed25519
	p.valid = true
	return p, .None
}

@(private, require_results)
parse_private_ecdsa :: proc(r: ^Wire_Reader, keytype: string) -> (Private_Key, Error) {
	p: Private_Key = {}
	expected_curve: string
	cv: ecdsa.Curve
	kind: Key_Type
	sc_size: int
	if keytype == SIG_ALG_ECDSA_P256 {
		expected_curve, cv, kind, sc_size = "nistp256", .SECP256R1, .ECDSA_P256, 32
	} else {
		expected_curve, cv, kind, sc_size = "nistp384", .SECP384R1, .ECDSA_P384, 48
	}
	curve_s, cerr := reader_string(r)
	q_s, qerr := reader_string(r)
	d_mag, derr := reader_mpint(r)
	if cerr != .None || qerr != .None || derr != .None || string(curve_s) != expected_curve || len(d_mag) == 0 {
		return p, .Invalid_Key
	}
	scalar: [48]u8 = {}
	if !mpint_fixed(d_mag, scalar[:sc_size]) {
		return p, .Invalid_Key
	}
	if !ecdsa.private_key_set_bytes(&p.ec, cv, scalar[:sc_size]) {
		return p, .Invalid_Key
	}
	tmp: ecdsa.Public_Key = {}
	ecdsa.public_key_set_priv(&tmp, &p.ec)
	q_len := ecdsa.key_size(&tmp)
	q_check: [97]u8 = {}
	if q_len <= 0 || q_len > len(q_check) || len(q_s) != q_len {
		ecdsa.private_key_clear(&p.ec)
		return p, .Invalid_Key
	}
	ecdsa.public_key_bytes(&tmp, q_check[:q_len])
	if crypto.compare_constant_time(q_check[:q_len], q_s) != 1 {
		ecdsa.private_key_clear(&p.ec)
		return p, .Invalid_Key
	}
	p.kind = kind
	p.valid = true
	return p, .None
}

@(private, require_results)
parse_private_rsa :: proc(r: ^Wire_Reader, allocator := context.allocator) -> (Private_Key, Error) {
	p: Private_Key = {}
	n_mag, nerr := reader_mpint(r)
	e_mag, eerr := reader_mpint(r)
	d_mag, derr := reader_mpint(r)
	iq_mag, ierr := reader_mpint(r)
	p_mag, perr := reader_mpint(r)
	q_mag, qerr := reader_mpint(r)
	if nerr != .None || eerr != .None || derr != .None || ierr != .None || perr != .None || qerr != .None {
		return p, .Invalid_Key
	}
	if len(n_mag) == 0 || len(e_mag) == 0 || len(d_mag) == 0 || len(iq_mag) == 0 ||
		len(p_mag) == 0 || len(q_mag) == 0 {
		return p, .Invalid_Key
	}
	dp_buf: [rsa.FACTOR_MAX_SIZE / 8]u8 = {}
	dq_buf: [rsa.FACTOR_MAX_SIZE / 8]u8 = {}
	defer crypto.zero_explicit(&dp_buf, size_of(dp_buf))
	defer crypto.zero_explicit(&dq_buf, size_of(dq_buf))
	dp_len, dp_err := mod_minus_one(dp_buf[:], d_mag, p_mag, allocator)
	if dp_err != .None {
		return p, dp_err
	}
	dq_len, dq_err := mod_minus_one(dq_buf[:], d_mag, q_mag, allocator)
	if dq_err != .None {
		return p, dq_err
	}
	ok := rsa.private_key_set_bytes(
		&p.rsa, n_mag, e_mag, d_mag, p_mag, q_mag, dp_buf[:dp_len], dq_buf[:dq_len], iq_mag,
	)
	if !ok {
		return p, .Invalid_Key
	}
	p.kind = .RSA
	p.valid = true
	return p, .None
}

@(private, require_results)
mod_minus_one :: proc(out: []u8, d_mag, p_mag: []u8, allocator := context.allocator) -> (n: int, err: Error) {
	if len(d_mag) == 0 || len(p_mag) == 0 || (len(p_mag) == 1 && p_mag[0] <= 1) {
		return 0, .Invalid_Key
	}
	di, pi, pm1, rem: big.Int
	defer big.destroy(&di, &pi, &pm1, &rem)
	if berr := big.int_from_bytes_big(&di, d_mag, false, allocator); berr != .None {
		return 0, .Out_Of_Memory if berr == .Out_Of_Memory else .Invalid_Key
	}
	if berr := big.int_from_bytes_big(&pi, p_mag, false, allocator); berr != .None {
		return 0, .Out_Of_Memory if berr == .Out_Of_Memory else .Invalid_Key
	}
	if berr := big.sub(&pm1, &pi, 1, allocator); berr != .None {
		return 0, .Out_Of_Memory if berr == .Out_Of_Memory else .Invalid_Key
	}
	if berr := big.mod(&rem, &di, &pm1, allocator); berr != .None {
		return 0, .Out_Of_Memory if berr == .Out_Of_Memory else .Invalid_Key
	}
	size, serr := big.int_to_bytes_size(&rem, false)
	if serr != .None || size <= 0 || size > len(out) {
		return 0, .Invalid_Key
	}
	if berr := big.int_to_bytes_big(&rem, out[:size], false); berr != .None {
		return 0, .Invalid_Key
	}
	return size, .None
}
