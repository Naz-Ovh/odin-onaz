// SSH key support: OpenSSH public and private key files (RFC 4253 key
// blobs, PROTOCOL.key with none/AES-CTR/AES-GCM/ChaCha20-Poly1305 +
// bcrypt_pbkdf), Ed25519/ECDSA/RSA SHA-2 signatures, SHA-256
// fingerprints, and known_hosts lines including hashed hostnames.
package ssh

import "core:crypto"
import "core:crypto/ecdsa"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:crypto/rsa"
import "core:crypto/sha2"
import "core:encoding/base64"

// Key_Type is the key algorithm family of a Public_Key or Private_Key.
Key_Type :: enum u8 {
	Ed25519,
	ECDSA_P256,
	ECDSA_P384,
	RSA,
}

// Signature algorithm names accepted by sign and verify.
SIG_ALG_ED25519 :: "ssh-ed25519"
SIG_ALG_ECDSA_P256 :: "ecdsa-sha2-nistp256"
SIG_ALG_ECDSA_P384 :: "ecdsa-sha2-nistp384"
SIG_ALG_RSA_SHA2_256 :: "rsa-sha2-256"
SIG_ALG_RSA_SHA2_512 :: "rsa-sha2-512"

// MAX_PUBLIC_KEY_BLOB bounds an SSH wire public key blob for this package.
MAX_PUBLIC_KEY_BLOB :: 2048

// Public_Key holds one validated public key; its zero value is invalid.
Public_Key :: struct {
	kind:  Key_Type,
	valid: bool,
	ed:    ed25519.Public_Key,
	ec:    ecdsa.Public_Key,
	rsa:   rsa.Public_Key,
}

// Private_Key holds one validated private key; its zero value is invalid.
Private_Key :: struct {
	kind:  Key_Type,
	valid: bool,
	ed:    ed25519.Private_Key,
	ec:    ecdsa.Private_Key,
	rsa:   rsa.Private_Key,
}

// private_key_destroy zeroes all key material and resets priv to its zero value.
private_key_destroy :: proc(priv: ^Private_Key) {
	if priv == nil {
		return
	}
	crypto.zero_explicit(priv, size_of(Private_Key))
}

// public_key_destroy zeroes pub and resets it to its zero value.
public_key_destroy :: proc(pub: ^Public_Key) {
	if pub == nil {
		return
	}
	crypto.zero_explicit(pub, size_of(Public_Key))
}

// private_key_public extracts the public half of priv into a fresh Public_Key.
@(require_results)
private_key_public :: proc(priv: ^Private_Key) -> (Public_Key, Error) {
	pub: Public_Key = {}
	if priv == nil || !priv.valid {
		return pub, .Invalid_Key
	}
	pub.kind = priv.kind
	switch priv.kind {
	case .Ed25519:
		ed25519.public_key_set_priv(&pub.ed, &priv.ed)
	case .ECDSA_P256, .ECDSA_P384:
		ecdsa.public_key_set_priv(&pub.ec, &priv.ec)
	case .RSA:
		rsa.public_key_set_priv(&pub.rsa, &priv.rsa)
	}
	pub.valid = true
	return pub, .None
}

// public_key_equal compares two valid public keys through their wire blobs.
@(require_results)
public_key_equal :: proc(a, b: ^Public_Key) -> bool {
	abuf: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	bbuf: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	an, aerr := public_key_serialize(a, abuf[:])
	if aerr != .None {
		return false
	}
	bn, berr := public_key_serialize(b, bbuf[:])
	if berr != .None || an != bn {
		return false
	}
	return crypto.compare_constant_time(abuf[:an], bbuf[:bn]) == 1
}

// public_key_serialize writes the SSH wire public key blob into out.
// Pass out == nil to query the required size.
@(require_results)
public_key_serialize :: proc(pub: ^Public_Key, out: []u8) -> (n: int, err: Error) {
	if pub == nil || !pub.valid {
		return 0, .Invalid_Key
	}
	buf: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	w: Wire_Writer
	writer_init(&w, buf[:])
	switch pub.kind {
	case .Ed25519:
		writer_string_str(&w, SIG_ALG_ED25519) or_return
		key: [ed25519.PUBLIC_KEY_SIZE]u8 = {}
		ed25519.public_key_bytes(&pub.ed, key[:])
		writer_string(&w, key[:]) or_return
	case .ECDSA_P256, .ECDSA_P384:
		curve, alg: string
		if pub.kind == .ECDSA_P256 {
			curve, alg = "nistp256", SIG_ALG_ECDSA_P256
		} else {
			curve, alg = "nistp384", SIG_ALG_ECDSA_P384
		}
		writer_string_str(&w, alg) or_return
		writer_string_str(&w, curve) or_return
		q: [97]u8 = {}
		q_len := ecdsa.key_size(&pub.ec)
		if q_len <= 0 || q_len > len(q) {
			return 0, .Invalid_Key
		}
		ecdsa.public_key_bytes(&pub.ec, q[:q_len])
		writer_string(&w, q[:q_len]) or_return
	case .RSA:
		writer_string_str(&w, "ssh-rsa") or_return
		e_bytes: [4]u8 = {}
		e := rsa.public_key_e(&pub.rsa)
		e_bytes[0] = u8(e >> 24)
		e_bytes[1] = u8(e >> 16)
		e_bytes[2] = u8(e >> 8)
		e_bytes[3] = u8(e)
		writer_mpint(&w, e_bytes[:]) or_return
		n_buf: [rsa.MODULUS_MAX_SIZE / 8]u8 = {}
		n_len := rsa.public_key_n(&pub.rsa, n_buf[:])
		if n_len <= 0 || n_len > len(n_buf) {
			return 0, .Invalid_Key
		}
		writer_mpint(&w, n_buf[:n_len]) or_return
	}
	n = writer_len(&w)
	if out == nil {
		return n, .None
	}
	if len(out) < n {
		return n, .Output_Too_Small
	}
	copy(out[:n], buf[:n])
	return n, .None
}

// public_key_from_blob parses an SSH wire public key blob.
@(require_results)
public_key_from_blob :: proc(blob: []u8) -> (Public_Key, Error) {
	pub: Public_Key = {}
	r: Wire_Reader
	reader_init(&r, blob)
	kt, kerr := reader_string(&r)
	if kerr != .None {
		return pub, .Invalid_Key
	}
	if string(kt) == SIG_ALG_ED25519 {
		key, err := reader_string(&r)
		if err != .None || len(key) != ed25519.PUBLIC_KEY_SIZE {
			return pub, .Invalid_Key
		}
		if !ed25519.public_key_set_bytes(&pub.ed, key) {
			return pub, .Invalid_Key
		}
		pub.kind = .Ed25519
	} else if string(kt) == SIG_ALG_ECDSA_P256 || string(kt) == SIG_ALG_ECDSA_P384 {
		curve: string
		cv := ecdsa.Curve.SECP256R1
		kind := Key_Type.ECDSA_P256
		if string(kt) == SIG_ALG_ECDSA_P256 {
			curve, cv, kind = "nistp256", .SECP256R1, .ECDSA_P256
		} else {
			curve, cv, kind = "nistp384", .SECP384R1, .ECDSA_P384
		}
		curve_s, cerr := reader_string(&r)
		if cerr != .None || string(curve_s) != curve {
			return pub, .Invalid_Key
		}
		q, qerr := reader_string(&r)
		if qerr != .None || !ecdsa.public_key_set_bytes(&pub.ec, cv, q) {
			return pub, .Invalid_Key
		}
		pub.kind = kind
	} else if string(kt) == "ssh-rsa" {
		e, eerr := reader_mpint(&r)
		if eerr != .None || len(e) == 0 || len(e) > 4 {
			return pub, .Invalid_Key
		}
		n, nerr := reader_mpint(&r)
		if nerr != .None || len(n) == 0 {
			return pub, .Invalid_Key
		}
		if !rsa.public_key_set_bytes(&pub.rsa, n, e) {
			return pub, .Invalid_Key
		}
		pub.kind = .RSA
	} else {
		return pub, .Unsupported_Algorithm
	}
	if reader_expect_end(&r) != .None {
		return pub, .Invalid_Key
	}
	pub.valid = true
	return pub, .None
}

// parse_openssh_public_key parses an authorized_keys or .pub line.
@(require_results)
parse_openssh_public_key :: proc(line: string, allocator := context.allocator) -> (Public_Key, Error) {
	_ = allocator
	pub: Public_Key = {}
	alg, b64, ok := find_public_key_tokens(line)
	if !ok || alg == "" {
		return pub, .Invalid_Key
	}
	if !is_known_key_alg(alg) {
		return pub, .Unsupported_Algorithm
	}
	blob: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	blob_len, derr := base64.decoded_len(b64)
	if derr != .None || blob_len <= 0 || blob_len > len(blob) {
		return pub, .Invalid_Key
	}
	decoded, decerr := base64.decode_into_buf(blob[:], b64, base64.DEC_TABLE, {.Strict})
	if decerr != nil || len(decoded) != blob_len {
		return pub, .Invalid_Key
	}
	parsed, perr := public_key_from_blob(decoded)
	if perr != .None {
		return Public_Key{}, perr
	}
	if string(alg) != key_type_name(parsed.kind) {
		return Public_Key{}, .Invalid_Key
	}
	return parsed, .None
}

@(private)
find_public_key_tokens :: proc(line: string) -> (alg, b64: string, ok: bool) {
	pos := 0
	for {
		if !skip_hspace(line, &pos) || pos >= len(line) || line[pos] == '#' || line[pos] == '\n' || line[pos] == '\r' {
			break
		}
		tok_start := pos
		in_quote, escaped := false, false
		for pos < len(line) {
			c := line[pos]
			if escaped {
				escaped = false
				pos += 1
				continue
			}
			if c == '\\' {
				escaped = true
				pos += 1
				continue
			}
			if c == '"' {
				in_quote = !in_quote
				pos += 1
				continue
			}
			if !in_quote && (c == ' ' || c == '\t') {
				break
			}
			pos += 1
		}
		tok := line[tok_start:pos]
		if is_known_key_alg(tok) || looks_like_key_alg(tok) {
			if !skip_hspace(line, &pos) || pos >= len(line) {
				return tok, "", true
			}
			bstart := pos
			for pos < len(line) && line[pos] != ' ' && line[pos] != '\t' && line[pos] != '\n' && line[pos] != '\r' {
				pos += 1
			}
			return tok, line[bstart:pos], true
		}
	}
	return "", "", false
}

@(private)
looks_like_key_alg :: proc(tok: string) -> bool {
	return len(tok) >= 7 && (tok[:4] == "ssh-" || tok[:6] == "ecdsa-" || tok[:3] == "sk-")
}

@(private)
skip_hspace :: proc(s: string, pos: ^int) -> bool {
	for pos^ < len(s) && (s[pos^] == ' ' || s[pos^] == '\t') {
		pos^ += 1
	}
	return pos^ < len(s)
}

@(private)
is_known_key_alg :: proc(alg: string) -> bool {
	return alg == SIG_ALG_ED25519 || alg == SIG_ALG_ECDSA_P256 ||
		alg == SIG_ALG_ECDSA_P384 || alg == "ssh-rsa"
}

@(private)
key_type_name :: proc(kind: Key_Type) -> string {
	switch kind {
	case .Ed25519:
		return SIG_ALG_ED25519
	case .ECDSA_P256:
		return SIG_ALG_ECDSA_P256
	case .ECDSA_P384:
		return SIG_ALG_ECDSA_P384
	case .RSA:
		return "ssh-rsa"
	}
	return ""
}

// sign writes a complete SSH signature blob (algorithm string plus
// signature string) over msg into out using priv and algorithm.
@(require_results)
sign :: proc(priv: ^Private_Key, algorithm: string, msg: []u8, out: []u8) -> (n: int, err: Error) {
	if priv == nil || !priv.valid {
		return 0, .Invalid_Key
	}
	inner_buf: [1024]u8 = {}
	iw: Wire_Writer
	writer_init(&iw, inner_buf[:])
	switch priv.kind {
	case .Ed25519:
		if algorithm != SIG_ALG_ED25519 {
			return 0, .Unsupported_Algorithm
		}
		sig: [ed25519.SIGNATURE_SIZE]u8 = {}
		ed25519.sign(&priv.ed, msg, sig[:])
		writer_bytes(&iw, sig[:]) or_return
	case .ECDSA_P256, .ECDSA_P384:
		alg: string
		hash_alg: hash.Algorithm
		sc_size: int
		if priv.kind == .ECDSA_P256 {
			alg, hash_alg, sc_size = SIG_ALG_ECDSA_P256, .SHA256, 32
		} else {
			alg, hash_alg, sc_size = SIG_ALG_ECDSA_P384, .SHA384, 48
		}
		if algorithm != alg {
			return 0, .Unsupported_Algorithm
		}
		raw: [96]u8 = {}
		if !ecdsa.sign_raw(&priv.ec, hash_alg, msg, raw[:2 * sc_size]) {
			return 0, .Invalid_Key
		}
		writer_mpint(&iw, raw[:sc_size]) or_return
		writer_mpint(&iw, raw[sc_size:2 * sc_size]) or_return
	case .RSA:
		hash_alg: hash.Algorithm
		switch algorithm {
		case SIG_ALG_RSA_SHA2_256:
			hash_alg = .SHA256
		case SIG_ALG_RSA_SHA2_512:
			hash_alg = .SHA512
		case:
			return 0, .Unsupported_Algorithm
		}
		sig_len := rsa.private_key_size(&priv.rsa)
		if sig_len <= 0 || sig_len > 512 {
			return 0, .Invalid_Key
		}
		if !rsa.sign_pkcs1(&priv.rsa, hash_alg, msg, inner_buf[:sig_len], false) {
			return 0, .Invalid_Key
		}
		outer: Wire_Writer
		writer_init(&outer, out)
		writer_string_str(&outer, algorithm) or_return
		writer_string(&outer, inner_buf[:sig_len]) or_return
		return writer_len(&outer), .None
	}
	outer: Wire_Writer
	writer_init(&outer, out)
	writer_string_str(&outer, algorithm) or_return
	writer_string(&outer, inner_buf[:writer_len(&iw)]) or_return
	return writer_len(&outer), .None
}

// verify checks a complete SSH signature blob against pub, algorithm and msg.
// It returns false with Bad_Signature when the signature does not verify.
@(require_results)
verify :: proc(pub: ^Public_Key, algorithm: string, msg: []u8, sig_blob: []u8) -> (ok: bool, err: Error) {
	if pub == nil || !pub.valid {
		return false, .Invalid_Key
	}
	r: Wire_Reader
	reader_init(&r, sig_blob)
	alg, aerr := reader_string(&r)
	if aerr != .None || string(alg) != algorithm {
		return false, .Bad_Signature
	}
	inner, ierr := reader_string(&r)
	if ierr != .None || reader_expect_end(&r) != .None {
		return false, .Bad_Signature
	}
	switch pub.kind {
	case .Ed25519:
		if algorithm != SIG_ALG_ED25519 || len(inner) != ed25519.SIGNATURE_SIZE {
			return false, .Bad_Signature
		}
		ok = ed25519.verify(&pub.ed, msg, inner)
		if ok {
			return true, .None
		}
		return false, .Bad_Signature
	case .ECDSA_P256, .ECDSA_P384:
		alg_expected: string
		hash_alg: hash.Algorithm
		sc_size: int
		if pub.kind == .ECDSA_P256 {
			alg_expected, hash_alg, sc_size = SIG_ALG_ECDSA_P256, .SHA256, 32
		} else {
			alg_expected, hash_alg, sc_size = SIG_ALG_ECDSA_P384, .SHA384, 48
		}
		if algorithm != alg_expected {
			return false, .Bad_Signature
		}
		sr: Wire_Reader
		reader_init(&sr, inner)
		r_mag, rerr := reader_mpint(&sr)
		s_mag, serr := reader_mpint(&sr)
		if rerr != .None || serr != .None || reader_expect_end(&sr) != .None {
			return false, .Bad_Signature
		}
		raw: [96]u8 = {}
		if !mpint_fixed(r_mag, raw[:sc_size]) || !mpint_fixed(s_mag, raw[sc_size:2 * sc_size]) {
			return false, .Bad_Signature
		}
		ok = ecdsa.verify_raw(&pub.ec, hash_alg, msg, raw[:2 * sc_size])
		if ok {
			return true, .None
		}
		return false, .Bad_Signature
	case .RSA:
		hash_alg: hash.Algorithm
		switch algorithm {
		case SIG_ALG_RSA_SHA2_256:
			hash_alg = .SHA256
		case SIG_ALG_RSA_SHA2_512:
			hash_alg = .SHA512
		case:
			return false, .Bad_Signature
		}
		if len(inner) != rsa.public_key_size(&pub.rsa) {
			return false, .Bad_Signature
		}
		ok = rsa.verify_pkcs1(&pub.rsa, hash_alg, msg, inner, false)
		if ok {
			return true, .None
		}
		return false, .Bad_Signature
	}
	return false, .Invalid_Key
}

@(private)
mpint_fixed :: proc(mag: []u8, dst: []u8) -> bool {
	for &b in dst {
		b = 0
	}
	if len(mag) > len(dst) {
		return false
	}
	copy(dst[len(dst) - len(mag):], mag)
	return true
}

// fingerprint_sha256 writes "SHA256:<base64>" (unpadded) into out and
// returns it as a string borrowed from out.
@(require_results)
fingerprint_sha256 :: proc(pub: ^Public_Key, out: []u8) -> (string, Error) {
	blob: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	blob_len, serr := public_key_serialize(pub, blob[:])
	if serr != .None {
		return "", serr
	}
	digest: [sha2.DIGEST_SIZE_256]u8 = {}
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, blob[:blob_len])
	sha2.final(&ctx, digest[:])
	enc_buf: [64]u8 = {}
	enc, eerr := base64.encode_into_buf(enc_buf[:], digest[:], base64.ENC_TABLE, {.No_Padding})
	if eerr != nil {
		return "", .Invalid_Argument
	}
	prefix := "SHA256:"
	total := len(prefix) + len(enc)
	if len(out) < total {
		return "", .Output_Too_Small
	}
	copy(out[:len(prefix)], transmute([]u8)prefix)
	copy(out[len(prefix):total], enc)
	return transmute(string)out[:total], .None
}
