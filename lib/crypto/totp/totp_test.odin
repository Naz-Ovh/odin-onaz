// Tests for onaz:crypto/totp: RFC 4226 and RFC 6238 vectors, boundary checks,
// constant-time verification behavior, base32 tolerance, URI round-trips, and
// zero-allocation hot paths.
#+build !freestanding
#+build !js
package totp

import "core:mem"
import "core:testing"

RFC4226_SECRET :: "12345678901234567890"

@(rodata)
RFC4226_TRUNCATED := [10]u32{
	1284755224, 1094287082, 137359152, 1726969429, 1640338314,
	868254676, 1918287922, 82162583, 673399871, 645520489,
}

@(rodata)
RFC4226_CODES := [10]string{
	"755224", "287082", "359152", "969429", "338314",
	"254676", "287922", "162583", "399871", "520489",
}

@(rodata)
RFC6238_TIMES := [6]i64{59, 1111111109, 1111111111, 1234567890, 2000000000, 20000000000}

@(rodata)
RFC6238_SHA1_CODES := [6]string{
	"94287082", "07081804", "14050471", "89005924", "69279037", "65353130",
}

@(rodata)
RFC6238_SHA256_CODES := [6]string{
	"46119246", "68084774", "67062674", "91819424", "90698825", "77737706",
}

@(rodata)
RFC6238_SHA512_CODES := [6]string{
	"90693936", "25091201", "99943326", "93441116", "38618901", "47863826",
}

SHA256_SECRET :: "12345678901234567890123456789012"
SHA512_SECRET :: "1234567890123456789012345678901234567890123456789012345678901234"
RFC4226_SECRET_B32 :: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"

bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

Vector_Case :: struct {
	algorithm: Algorithm,
	secret:    string,
	codes:     [6]string,
}

Bad_Uri_Case :: struct {
	text: string,
	err:  Error,
}

Bad_Format_Case :: struct {
	uri: Otp_Auth_Uri,
	err: Error,
}

@(test)
test_rfc4226_hotp_vectors :: proc(t: ^testing.T) {
	secret := bytes_of(RFC4226_SECRET)
	buf: [16]u8
	for counter in 0 ..< 10 {
		value, nerr := hotp_number(secret, u64(counter))
		testing.expect_value(t, nerr, Error.None)
		testing.expect_value(t, value, RFC4226_TRUNCATED[counter] % 1000000)

		code, herr := hotp_code(buf[:], secret, u64(counter))
		testing.expect_value(t, herr, Error.None)
		testing.expect_value(t, code, RFC4226_CODES[counter])

		formatted, ferr := format_code(buf[:], value, 6)
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, formatted, RFC4226_CODES[counter])

		matched, ok, verr := verify_hotp(secret, RFC4226_CODES[counter], u64(counter))
		testing.expect_value(t, verr, Error.None)
		testing.expect(t, ok)
		testing.expect_value(t, matched, u64(counter))
	}
	// Seven and eight digit outputs truncate the RFC decimal values.
	for digits: u8 = 7; digits <= 8; digits += 1 {
		mod := u32(1)
		for _ in 0 ..< digits {
			mod *= 10
		}
		secret_val, perr := hotp_number(secret, 0, .SHA1, digits)
		testing.expect_value(t, perr, Error.None)
		testing.expect_value(t, secret_val, RFC4226_TRUNCATED[0] % mod)
	}
}

@(test)
test_rfc6238_totp_vectors :: proc(t: ^testing.T) {
	vectors := [?]Vector_Case{
		{.SHA1, RFC4226_SECRET, RFC6238_SHA1_CODES},
		{.SHA256, SHA256_SECRET, RFC6238_SHA256_CODES},
		{.SHA512, SHA512_SECRET, RFC6238_SHA512_CODES},
	}
	buf: [16]u8
	for vector in vectors {
		secret := bytes_of(vector.secret)
		opts := Options{algorithm = vector.algorithm, digits = 8, period = 30}
		for i in 0 ..< len(RFC6238_TIMES) {
			code, err := totp_code(buf[:], secret, RFC6238_TIMES[i], opts)
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, code, vector.codes[i])

			number, nerr := totp_number(secret, RFC6238_TIMES[i], opts)
			testing.expect_value(t, nerr, Error.None)
			formatted, ferr := format_code(buf[:], number, 8)
			testing.expect_value(t, ferr, Error.None)
			testing.expect_value(t, formatted, vector.codes[i])

			matched, ok, verr := verify_totp(secret, vector.codes[i], RFC6238_TIMES[i], opts, 0)
			testing.expect_value(t, verr, Error.None)
			testing.expect(t, ok)
			testing.expect_value(t, matched, RFC6238_TIMES[i] / 30)
		}
	}
}

@(test)
test_totp_boundaries_and_options :: proc(t: ^testing.T) {
	secret := bytes_of(RFC4226_SECRET)
	buf: [16]u8
	buf0: [16]u8
	buf29: [16]u8
	buf30: [16]u8
	buf_zero: [16]u8
	buf_default: [16]u8

	// Step boundaries: 29 and 30 seconds differ by one counter step.
	code0, e0 := totp_code(buf0[:], secret, 0)
	code29, e29 := totp_code(buf29[:], secret, 29)
	code30, e30 := totp_code(buf30[:], secret, 30)
	testing.expect_value(t, e0, Error.None)
	testing.expect_value(t, e29, Error.None)
	testing.expect_value(t, e30, Error.None)
	testing.expect_value(t, code0, "755224")
	testing.expect_value(t, code29, "755224")
	testing.expect_value(t, code30, "287082")

	// Zero-valued Options fields mean defaults.
	zero_opts := Options{}
	code_zero, ez := totp_code(buf_zero[:], secret, 59, zero_opts)
	testing.expect_value(t, ez, Error.None)
	testing.expect_value(t, code_zero, "287082")
	default_code, ed := totp_code(buf_default[:], secret, 59, DEFAULT_OPTIONS)
	testing.expect_value(t, ed, Error.None)
	testing.expect_value(t, code_zero, default_code)

	// Custom period and 7 digits.
	opts7 := Options{algorithm = .SHA1, digits = 7, period = 60}
	custom, ec := totp_code(buf[:], secret, 150, opts7)
	testing.expect_value(t, ec, Error.None)
	expected_num, en := hotp_number(secret, 2, .SHA1, 7)
	testing.expect_value(t, en, Error.None)
	expected_code, efc := format_code(buf[:], expected_num, 7)
	testing.expect_value(t, efc, Error.None)
	testing.expect_value(t, custom, expected_code)

	// SHA256/SHA512 with default 6 digits truncate the RFC 8-digit value.
	opts256 := Options{algorithm = .SHA256}
	code256, e256 := totp_code(buf[:], bytes_of(SHA256_SECRET), 59, opts256)
	testing.expect_value(t, e256, Error.None)
	testing.expect_value(t, code256, "119246")

	// Negative timestamps are rejected on every TOTP entry point.
	_, neg_num_err := totp_number(secret, -1)
	testing.expect_value(t, neg_num_err, Error.Invalid_Period)
	_, neg_code_err := totp_code(buf[:], secret, -1)
	testing.expect_value(t, neg_code_err, Error.Invalid_Period)
	_, _, neg_verify_err := verify_totp(secret, "755224", -1)
	testing.expect_value(t, neg_verify_err, Error.Invalid_Period)
	_, _, neg_verify_min_err := verify_totp(secret, "755224", min(i64))
	testing.expect_value(t, neg_verify_min_err, Error.Invalid_Period)

	// Invalid digits, empty secrets, small buffers and invalid code values.
	_, e_digits5 := totp_number(secret, 0, Options{digits = 5, period = 30})
	testing.expect_value(t, e_digits5, Error.Invalid_Digits)
	_, e_digits9 := totp_number(secret, 0, Options{digits = 9, period = 30})
	testing.expect_value(t, e_digits9, Error.Invalid_Digits)
	_, e_hotp_digits0 := hotp_number(secret, 0, .SHA1, 0)
	testing.expect_value(t, e_hotp_digits0, Error.Invalid_Digits)
	_, e_hotp_digits9 := hotp_number(secret, 0, .SHA1, 9)
	testing.expect_value(t, e_hotp_digits9, Error.Invalid_Digits)
	_, e_empty := totp_number(nil, 0)
	testing.expect_value(t, e_empty, Error.Invalid_Secret)
	_, e_empty_hotp := hotp_number(nil, 0)
	testing.expect_value(t, e_empty_hotp, Error.Invalid_Secret)
	_, e_invalid_alg := hotp_number(secret, 0, transmute(Algorithm)u8(99), 6)
	testing.expect_value(t, e_invalid_alg, Error.Invalid_Secret)
	small: [5]u8
	_, e_small := totp_code(small[:], secret, 0)
	testing.expect_value(t, e_small, Error.Buffer_Too_Small)
	_, e_small_hotp := hotp_code(small[:], secret, 0)
	testing.expect_value(t, e_small_hotp, Error.Buffer_Too_Small)
	_, e_small_fmt := format_code(small[:], 1234)
	testing.expect_value(t, e_small_fmt, Error.Buffer_Too_Small)
	_, e_big_code := format_code(buf[:], 1000000, 6)
	testing.expect_value(t, e_big_code, Error.Invalid_Code)
	_, e_fmt_digits := format_code(buf[:], 1234, 5)
	testing.expect_value(t, e_fmt_digits, Error.Invalid_Digits)
}

@(test)
test_verify_totp_skew_window :: proc(t: ^testing.T) {
	secret := bytes_of(RFC4226_SECRET)
	opts := DEFAULT_OPTIONS
	now: i64 = 1234567890
	current := now / 30
	buf: [16]u8

	for delta in -2 ..= 2 {
		step := current + i64(delta)
		code, err := hotp_code(buf[:], secret, u64(step))
		testing.expect_value(t, err, Error.None)

		matched, ok, verr := verify_totp(secret, code, now, opts, 2)
		testing.expect_value(t, verr, Error.None)
		testing.expect(t, ok)
		testing.expect_value(t, matched, step)

		matched1, ok1, verr1 := verify_totp(secret, code, now, opts, 1)
		testing.expect_value(t, verr1, Error.None)
		if delta == 0 || delta == -1 || delta == 1 {
			testing.expect(t, ok1)
			testing.expect_value(t, matched1, step)
		} else {
			testing.expect(t, !ok1)
			testing.expect_value(t, matched1, 0)
		}
	}

	// Outside the window is rejected without error.
	code_far, e_far := hotp_code(buf[:], secret, u64(current + 3))
	testing.expect_value(t, e_far, Error.None)
	matched_far, ok_far, verr_far := verify_totp(secret, code_far, now, opts, 2)
	testing.expect_value(t, verr_far, Error.None)
	testing.expect(t, !ok_far)
	testing.expect_value(t, matched_far, 0)

	// Code length, non-digit and malformed input errors.
	_, ok_len, err_len := verify_totp(secret, "12345", now)
	testing.expect(t, !ok_len)
	testing.expect_value(t, err_len, Error.Invalid_Code)
	_, ok_char, err_char := verify_totp(secret, "12345a", now)
	testing.expect(t, !ok_char)
	testing.expect_value(t, err_char, Error.Invalid_Code)
	_, ok_empty, err_empty := verify_totp(secret, "", now)
	testing.expect(t, !ok_empty)
	testing.expect_value(t, err_empty, Error.Invalid_Code)
	_, ok_mismatch, err_mismatch := verify_totp(secret, "000000", now)
	testing.expect(t, !ok_mismatch)
	testing.expect_value(t, err_mismatch, Error.None)

	// Invalid options and secret propagate errors.
	_, _, err_digits := verify_totp(secret, "123456", now, Options{digits = 4})
	testing.expect_value(t, err_digits, Error.Invalid_Digits)
	_, _, err_secret := verify_totp(nil, "123456", now)
	testing.expect_value(t, err_secret, Error.Invalid_Secret)

	// Epoch boundary with negative candidate steps clamped out of the window.
	epoch_step1, e_epoch := hotp_code(buf[:], secret, 1)
	testing.expect_value(t, e_epoch, Error.None)
	matched_epoch, ok_epoch, verr_epoch := verify_totp(secret, epoch_step1, 0, opts, 1)
	testing.expect_value(t, verr_epoch, Error.None)
	testing.expect(t, ok_epoch)
	testing.expect_value(t, matched_epoch, 1)
	// Step 0 does not match when verifying at step 1 with zero skew.
	step0_code, e_step0 := hotp_code(buf[:], secret, 0)
	testing.expect_value(t, e_step0, Error.None)
	_, ok_epoch0, verr_epoch0 := verify_totp(secret, step0_code, 30, opts, 0)
	testing.expect(t, !ok_epoch0)
	testing.expect_value(t, verr_epoch0, Error.None)
}

@(test)
test_verify_hotp_lookahead_and_errors :: proc(t: ^testing.T) {
	secret := bytes_of(RFC4226_SECRET)
	matched, ok, err := verify_hotp(secret, RFC4226_CODES[5], 3, .SHA1, 6, 2)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, ok)
	testing.expect_value(t, matched, u64(5))
	_, ok_short, err_short := verify_hotp(secret, RFC4226_CODES[5], 3, .SHA1, 6, 1)
	testing.expect(t, !ok_short)
	testing.expect_value(t, err_short, Error.None)
	_, ok_bad_len, err_bad_len := verify_hotp(secret, "12345", 0)
	testing.expect(t, !ok_bad_len)
	testing.expect_value(t, err_bad_len, Error.Invalid_Code)
	_, ok_bad_char, err_bad_char := verify_hotp(secret, "12345x", 0)
	testing.expect(t, !ok_bad_char)
	testing.expect_value(t, err_bad_char, Error.Invalid_Code)
	_, _, err_empty := verify_hotp(nil, "755224", 0)
	testing.expect_value(t, err_empty, Error.Invalid_Secret)
	_, _, err_digits := verify_hotp(secret, "755224", 0, .SHA1, 5)
	testing.expect_value(t, err_digits, Error.Invalid_Digits)

	// Counter overflow must not wrap onto counter 0.
	_, ok_wrap, err_wrap := verify_hotp(secret, RFC4226_CODES[0], max(u64), .SHA1, 6, 1)
	testing.expect(t, !ok_wrap)
	testing.expect_value(t, err_wrap, Error.None)

	buf: [16]u8
	max_code, e_max := hotp_code(buf[:], secret, max(u64))
	testing.expect_value(t, e_max, Error.None)
	max_matched, ok_max, err_max := verify_hotp(secret, max_code, max(u64), .SHA1, 6, 1)
	testing.expect_value(t, err_max, Error.None)
	testing.expect(t, ok_max)
	testing.expect_value(t, max_matched, max(u64))
}

@(test)
test_base32_encoding_and_tolerance :: proc(t: ^testing.T) {
	known := [?]struct {
		raw:     string,
		encoded: string,
	}{
		{"", ""},
		{"f", "MY"},
		{"fo", "MZXQ"},
		{"foo", "MZXW6"},
		{"foob", "MZXW6YQ"},
		{"fooba", "MZXW6YTB"},
		{"foobar", "MZXW6YTBOI"},
	}
	out: [64]u8
	dec: [64]u8
	for item in known {
		encoded, eerr := encode_base32_secret(bytes_of(item.raw), out[:])
		testing.expect_value(t, eerr, Error.None)
		testing.expect_value(t, encoded, item.encoded)

		n, derr := decode_base32_secret(item.encoded, dec[:])
		testing.expect_value(t, derr, Error.None)
		testing.expect_value(t, n, len(item.raw))
		testing.expect_value(t, string(dec[:n]), item.raw)
	}

	// Tolerant forms: lowercase, spaces, hyphens, optional padding.
	tolerant := [?]string{
		"mzxw6",
		"MZXW6===",
		"mz xw 6",
		"MZ-XW-6",
		" mz-xW-6 = = = ",
	}
	for text in tolerant {
		n, err := decode_base32_secret(text, dec[:])
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, n, 3)
		testing.expect_value(t, string(dec[:n]), "foo")
	}

	// RFC 4226 secret decodes from its standard base32 and tolerant variants.
	want := "12345678901234567890"
	variants := [?]string{
		RFC4226_SECRET_B32,
		"gezdgnbvgy3tqojqgezdgnbvgy3tqojq",
		"GEZD GNBV-GY3T QOJQ GEZD-GNBV-GY3T-QOJQ",
	}
	for text in variants {
		n, err := decode_base32_secret(text, dec[:])
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, n, len(want))
		testing.expect_value(t, string(dec[:n]), want)
	}

	// Strict rejections: invalid characters, bad padding and bad lengths.
	invalid := [?]string{
		"MZXW1",
		"MZXW0",
		"MZXW8",
		"MZXW9",
		"MZXW6!",
		"MZXW6=",
		"MZXW6====",
		"=MZXW6===",
		"MZXW6==A",
		"M",
		"MZX",
		"MZXW6Y",
	}
	for text in invalid {
		_, err := decode_base32_secret(text, dec[:])
		testing.expect_value(t, err, Error.Invalid_Secret)
	}

	small: [2]u8
	_, err_small_dec := decode_base32_secret("MZXW6", small[:])
	testing.expect_value(t, err_small_dec, Error.Buffer_Too_Small)
	small_enc: [2]u8
	_, err_small_enc := encode_base32_secret(bytes_of("foo"), small_enc[:])
	testing.expect_value(t, err_small_enc, Error.Buffer_Too_Small)
}

@(test)
test_uri_parse_format_roundtrip :: proc(t: ^testing.T) {
	secret_buf: [32]u8
	n, derr := decode_base32_secret(RFC4226_SECRET_B32, secret_buf[:])
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, n, len(RFC4226_SECRET))

	original := Otp_Auth_Uri{
		kind      = .TOTP,
		issuer    = "Acme & Co: 100% café",
		account   = "alice+tag@example.com / ?&#=",
		secret    = secret_buf[:n],
		algorithm = .SHA512,
		digits    = 8,
		period    = 60,
	}
	formatted, ferr := format_uri(original)
	testing.expect_value(t, ferr, Error.None)
	testing.expect(t, len(formatted) > 0)
	testing.expect(t, index_byte(formatted, ' ') < 0)

	parsed, perr := parse_uri(formatted)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, parsed.kind, Uri_Kind.TOTP)
	testing.expect_value(t, parsed.issuer, original.issuer)
	testing.expect_value(t, parsed.account, original.account)
	testing.expect_value(t, parsed.algorithm, original.algorithm)
	testing.expect_value(t, parsed.digits, original.digits)
	testing.expect_value(t, parsed.period, original.period)
	testing.expect(t, len(parsed.secret) == n)
	if len(parsed.secret) == n {
		for i in 0 ..< n {
			testing.expect_value(t, parsed.secret[i], original.secret[i])
		}
	}
	uri_destroy(&parsed)
	delete(formatted)

	// HOTP round-trip with empty issuer and a colon inside the account.
	hotp_original := Otp_Auth_Uri{
		kind      = .HOTP,
		issuer    = "",
		account   = "bob:bob / 100%",
		secret    = secret_buf[:n],
		algorithm = .SHA256,
		digits    = 6,
		counter   = 42,
	}
	hotp_text, herr := format_uri(hotp_original)
	testing.expect_value(t, herr, Error.None)
	hotp_parsed, hperr := parse_uri(hotp_text)
	testing.expect_value(t, hperr, Error.None)
	testing.expect_value(t, hotp_parsed.kind, Uri_Kind.HOTP)
	testing.expect_value(t, hotp_parsed.issuer, "")
	testing.expect_value(t, hotp_parsed.account, hotp_original.account)
	testing.expect_value(t, hotp_parsed.algorithm, Algorithm.SHA256)
	testing.expect_value(t, hotp_parsed.digits, u8(6))
	testing.expect_value(t, hotp_parsed.counter, u64(42))
	uri_destroy(&hotp_parsed)
	delete(hotp_text)
}

@(test)
test_uri_parse_defaults_and_errors :: proc(t: ^testing.T) {
	uri_min := "otpauth://totp/Example:alice@google.com?secret=" + RFC4226_SECRET_B32
	parsed, err := parse_uri(uri_min)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, parsed.kind, Uri_Kind.TOTP)
	testing.expect_value(t, parsed.issuer, "Example")
	testing.expect_value(t, parsed.account, "alice@google.com")
	testing.expect_value(t, parsed.algorithm, Algorithm.SHA1)
	testing.expect_value(t, parsed.digits, u8(6))
	testing.expect_value(t, parsed.period, u64(30))
	testing.expect_value(t, parsed.counter, u64(0))
	uri_destroy(&parsed)

	uri_query := "otpauth://totp/?secret=" + RFC4226_SECRET_B32 +
		"&issuer=My%20Issuer&digits=8&period=60&algorithm=sha256"
	qparsed, qerr := parse_uri(uri_query)
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, qparsed.issuer, "My Issuer")
	testing.expect_value(t, qparsed.account, "")
	testing.expect_value(t, qparsed.algorithm, Algorithm.SHA256)
	testing.expect_value(t, qparsed.digits, u8(8))
	testing.expect_value(t, qparsed.period, u64(60))
	uri_destroy(&qparsed)

	uri_plus := "otpauth://totp/A+B?secret=" + RFC4226_SECRET_B32 + "&issuer=A+B"
	pparsed, perr := parse_uri(uri_plus)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, pparsed.account, "A+B")
	testing.expect_value(t, pparsed.issuer, "A B")
	uri_destroy(&pparsed)

	uri_hotp := "otpauth://hotp/Example:alice?secret=" + RFC4226_SECRET_B32 + "&counter=7"
	hparsed, herr := parse_uri(uri_hotp)
	testing.expect_value(t, herr, Error.None)
	testing.expect_value(t, hparsed.kind, Uri_Kind.HOTP)
	testing.expect_value(t, hparsed.counter, u64(7))
	uri_destroy(&hparsed)

	prefix :: "otpauth://totp/alice?secret="
	bad_uris := [?]Bad_Uri_Case{
		{"https://totp/alice?secret=" + RFC4226_SECRET_B32, .Invalid_Uri},
		{"otpauth://steam/alice?secret=" + RFC4226_SECRET_B32, .Invalid_Uri},
		{"otpauth://totp?secret=" + RFC4226_SECRET_B32, .Invalid_Uri},
		{"otpauth://totp/alice", .Invalid_Uri},
		{prefix, .Invalid_Secret},
		{prefix + "MZXW1", .Invalid_Secret},
		{prefix + RFC4226_SECRET_B32 + "&algorithm=MD5", .Invalid_Uri},
		{prefix + RFC4226_SECRET_B32 + "&digits=5", .Invalid_Digits},
		{prefix + RFC4226_SECRET_B32 + "&digits=x", .Invalid_Digits},
		{prefix + RFC4226_SECRET_B32 + "&period=0", .Invalid_Period},
		{prefix + RFC4226_SECRET_B32 + "&period=x", .Invalid_Period},
		{prefix + RFC4226_SECRET_B32 + "&secret=AAAA", .Invalid_Uri},
		{prefix + RFC4226_SECRET_B32 + "&bad", .Invalid_Uri},
		{"otpauth://totp/Example:alice%E?secret=" + RFC4226_SECRET_B32 + "&issuer=Example", .Invalid_Uri},
		{"otpauth://hotp/alice?secret=" + RFC4226_SECRET_B32, .Invalid_Uri},
	}
	for item in bad_uris {
		_, berr := parse_uri(item.text)
		testing.expect_value(t, berr, item.err)
	}

	// A label without an issuer prefix takes the issuer from the query.
	query_only := "otpauth://totp/alice?secret=" + RFC4226_SECRET_B32 + "&issuer=Other"
	qo_parsed, qo_err := parse_uri(query_only)
	testing.expect_value(t, qo_err, Error.None)
	testing.expect_value(t, qo_parsed.issuer, "Other")
	testing.expect_value(t, qo_parsed.account, "alice")
	uri_destroy(&qo_parsed)

	// Label issuer and query issuer mismatch is rejected.
	mismatch := "otpauth://totp/One:alice?secret=" + RFC4226_SECRET_B32 + "&issuer=Two"
	_, merr := parse_uri(mismatch)
	testing.expect_value(t, merr, Error.Invalid_Uri)

	// format_uri validation errors.
	secret := bytes_of(RFC4226_SECRET)
	bad_formats := [?]Bad_Format_Case{
		{Otp_Auth_Uri{kind = .TOTP, digits = 6, period = 30}, .Invalid_Secret},
		{Otp_Auth_Uri{kind = .TOTP, secret = secret, digits = 5, period = 30}, .Invalid_Digits},
		{Otp_Auth_Uri{kind = .TOTP, secret = secret, digits = 6, period = 0}, .Invalid_Period},
		{Otp_Auth_Uri{kind = .TOTP, secret = secret, digits = 6, period = 30, algorithm = transmute(Algorithm)u8(99)}, .Invalid_Uri},
	}
	for item in bad_formats {
		_, ferr := format_uri(item.uri)
		testing.expect_value(t, ferr, item.err)
	}

	// uri_destroy is nil-safe and idempotent.
	uri_destroy(nil)
	empty_uri: Otp_Auth_Uri
	uri_destroy(&empty_uri)
	uri_destroy(&empty_uri)
	testing.expect_value(t, empty_uri.kind, Uri_Kind.TOTP)
}

@(test)
test_hot_paths_zero_allocations :: proc(t: ^testing.T) {
	secret := bytes_of(SHA512_SECRET)
	opts := Options{algorithm = .SHA512, digits = 8, period = 30}
	buf: [16]u8
	decoded: [128]u8
	encoded_b32: [256]u8
	valid_code, e_code := totp_code(buf[:], secret, 59, opts)
	testing.expect_value(t, e_code, Error.None)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	for _ in 0 ..< 16 {
		hnum, herr := hotp_number(secret, 12345, .SHA512, 8)
		testing.expect_value(t, herr, Error.None)
		_ = hnum
		tnum, terr := totp_number(secret, 1234567890, opts)
		testing.expect_value(t, terr, Error.None)
		_ = tnum
		fstr, ferr := format_code(buf[:], 12345678, 8)
		testing.expect_value(t, ferr, Error.None)
		_ = fstr
		hstr, hcerr := hotp_code(buf[:], secret, 7, .SHA512, 8)
		testing.expect_value(t, hcerr, Error.None)
		_ = hstr
		tstr, tcerr := totp_code(buf[:], secret, 59, opts)
		testing.expect_value(t, tcerr, Error.None)
		_ = tstr
		_, ok, verr := verify_totp(secret, valid_code, 59, opts, 2)
		testing.expect(t, ok)
		testing.expect_value(t, verr, Error.None)
		_, ok_bad, err_bad := verify_totp(secret, "00000000", 59, opts, 2)
		testing.expect(t, !ok_bad)
		testing.expect_value(t, err_bad, Error.None)
		_, _, err_shape := verify_totp(secret, "abcdefgh", 59, opts, 2)
		testing.expect_value(t, err_shape, Error.Invalid_Code)
		hmatched, hok, hverr := verify_hotp(secret, "00000000", 0, .SHA512, 8, 3)
		testing.expect(t, !hok)
		testing.expect_value(t, hmatched, u64(0))
		testing.expect_value(t, hverr, Error.None)
		enc, eerr := encode_base32_secret(secret, encoded_b32[:])
		testing.expect_value(t, eerr, Error.None)
		dn, derr := decode_base32_secret(enc, decoded[:])
		testing.expect_value(t, derr, Error.None)
		testing.expect_value(t, dn, len(secret))
		dtxt, ertxt := decode_base32_secret("gezd gnbv-gy3t qojq gezd-gnbv-gy3t-qojq", decoded[:])
		testing.expect_value(t, ertxt, Error.None)
		testing.expect_value(t, dtxt, len(RFC4226_SECRET))
	}

	context.allocator = old
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_uri_allocations_and_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	secret := bytes_of(RFC4226_SECRET)
	u := Otp_Auth_Uri{
		kind      = .TOTP,
		issuer    = "Leak Check & Co",
		account   = "user+1@example.com",
		secret    = secret,
		algorithm = .SHA256,
		digits    = 7,
		period    = 45,
	}
	text, ferr := format_uri(u, alloc)
	testing.expect_value(t, ferr, Error.None)
	parsed, perr := parse_uri(text, alloc)
	testing.expect_value(t, perr, Error.None)
	delete(text, alloc)
	uri_destroy(&parsed, alloc)
	uri_destroy(&parsed, alloc)

	// Failed parses, including one that allocates before the issuer conflict,
	// must not leak.
	failures := [?]string{
		"otpauth://totp/One:alice?secret=" + RFC4226_SECRET_B32 + "&issuer=Two",
		"otpauth://totp/One:alice?secret=" + RFC4226_SECRET_B32 + "&issuer=One&digits=9",
		"otpauth://totp/One:alice?secret=MZXW1",
		"otpauth://totp/One:alice%E?secret=" + RFC4226_SECRET_B32,
	}
	for text_fail in failures {
		_, ferr_parse := parse_uri(text_fail, alloc)
		testing.expect(t, ferr_parse != Error.None)
	}

	testing.expect(t, track.total_allocation_count > 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.total_free_count, track.total_allocation_count)
}
