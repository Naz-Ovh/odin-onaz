// RFC 4226 HOTP and RFC 6238 TOTP codes with constant-time verification.
// All code generation and verification paths run on the stack with zero heap
// allocations.
package totp

import "core:crypto"
import "core:crypto/hash"
import "core:crypto/hmac"

// Algorithm selects the HMAC hash used for the OTP.
Algorithm :: enum u8 {
	SHA1,
	SHA256,
	SHA512,
}

// Error is the result code of every fallible operation. None is zero.
Error :: enum u8 {
	None,
	Invalid_Secret,
	Invalid_Digits,
	Invalid_Period,
	Invalid_Code,
	Invalid_Uri,
	Buffer_Too_Small,
	Out_Of_Memory,
}

// Options configures TOTP generation. Zero digits defaults to 6 and zero period
// defaults to 30.
Options :: struct {
	algorithm: Algorithm,
	digits:    u8,
	period:    u64,
}

// DEFAULT_OPTIONS matches the RFC 6238 defaults.
DEFAULT_OPTIONS :: Options {
	algorithm = .SHA1,
	digits    = 6,
	period    = 30,
}

// MIN_DIGITS and MAX_DIGITS bound the supported OTP length.
MIN_DIGITS :: 6
MAX_DIGITS :: 8

// POW10 holds decimal powers for the supported digit counts.
@(rodata)
POW10 := [9]u32{1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000}

@(private, require_results)
hash_algorithm_for :: proc(algorithm: Algorithm) -> hash.Algorithm {
	switch algorithm {
	case .SHA1:
		return .Insecure_SHA1
	case .SHA256:
		return .SHA256
	case .SHA512:
		return .SHA512
	}
	return .Invalid
}

@(private, require_results)
validate_digits :: proc(digits: u8) -> Error {
	if digits < MIN_DIGITS || digits > MAX_DIGITS {
		return .Invalid_Digits
	}
	return .None
}

@(private, require_results)
normalize_options :: proc(opts: Options) -> (Options, Error) {
	out := opts
	if out.digits == 0 {
		out.digits = 6
	}
	if err := validate_digits(out.digits); err != .None {
		return {}, err
	}
	if out.period == 0 {
		out.period = 30
	}
	if hash_algorithm_for(out.algorithm) == .Invalid {
		return {}, .Invalid_Secret
	}
	return out, .None
}

// hotp_truncate_unchecked computes HOTP after the caller validated its inputs.
@(private, require_results)
hotp_truncate_unchecked :: proc(secret: []u8, counter: u64, algorithm: Algorithm, digits: u8) -> u32 {
	alg := hash_algorithm_for(algorithm)
	msg: [8]u8
	for i in 0 ..< 8 {
		msg[7 - i] = u8(counter >> uint(i * 8))
	}
	digest: [hash.MAX_DIGEST_SIZE]u8
	defer crypto.zero_explicit(&digest, size_of(digest))
	digest_len := hash.DIGEST_SIZES[alg]
	hmac.sum(alg, digest[:digest_len], msg[:], secret)

	offset := int(digest[digest_len - 1] & 0x0f)
	truncated := (u32(digest[offset]) & 0x7f) << 24 |
		u32(digest[offset + 1]) << 16 |
		u32(digest[offset + 2]) << 8 |
		u32(digest[offset + 3])
	return truncated % POW10[digits]
}

// format_code_into_unchecked writes zero-padded ASCII digits after validation.
@(private, require_results)
format_code_into_unchecked :: proc(buf: []u8, code: u32, digits: u8) -> []u8 {
	n := int(digits)
	value := code
	for i := n - 1; i >= 0; i -= 1 {
		buf[i] = u8('0') + u8(value % 10)
		value /= 10
	}
	return buf[:n]
}

// hotp_number returns the RFC 4226 truncated HOTP value.
@(require_results)
hotp_number :: proc(secret: []u8, counter: u64, algorithm := Algorithm.SHA1, digits: u8 = 6) -> (u32, Error) {
	if len(secret) == 0 {
		return 0, .Invalid_Secret
	}
	if err := validate_digits(digits); err != .None {
		return 0, err
	}
	if hash_algorithm_for(algorithm) == .Invalid {
		return 0, .Invalid_Secret
	}
	return hotp_truncate_unchecked(secret, counter, algorithm, digits), .None
}

// totp_number returns the RFC 6238 truncated TOTP value for unix_time.
@(require_results)
totp_number :: proc(secret: []u8, unix_time: i64, opts := DEFAULT_OPTIONS) -> (u32, Error) {
	norm, nerr := normalize_options(opts)
	if nerr != .None {
		return 0, nerr
	}
	if len(secret) == 0 {
		return 0, .Invalid_Secret
	}
	if unix_time < 0 {
		return 0, .Invalid_Period
	}
	step := u64(unix_time) / norm.period
	return hotp_truncate_unchecked(secret, step, norm.algorithm, norm.digits), .None
}

// format_code writes code as zero-padded ASCII digits into buf.
@(require_results)
format_code :: proc(buf: []u8, code: u32, digits: u8 = 6) -> (string, Error) {
	if err := validate_digits(digits); err != .None {
		return "", err
	}
	if code >= POW10[digits] {
		return "", .Invalid_Code
	}
	if len(buf) < int(digits) {
		return "", .Buffer_Too_Small
	}
	return string(format_code_into_unchecked(buf, code, digits)), .None
}

// totp_code generates a TOTP code into buf with zero heap allocations.
@(require_results)
totp_code :: proc(buf: []u8, secret: []u8, unix_time: i64, opts := DEFAULT_OPTIONS) -> (string, Error) {
	norm, nerr := normalize_options(opts)
	if nerr != .None {
		return "", nerr
	}
	if len(secret) == 0 {
		return "", .Invalid_Secret
	}
	if unix_time < 0 {
		return "", .Invalid_Period
	}
	if len(buf) < int(norm.digits) {
		return "", .Buffer_Too_Small
	}
	step := u64(unix_time) / norm.period
	value := hotp_truncate_unchecked(secret, step, norm.algorithm, norm.digits)
	return string(format_code_into_unchecked(buf, value, norm.digits)), .None
}

// hotp_code generates an HOTP code into buf with zero heap allocations.
@(require_results)
hotp_code :: proc(
	buf: []u8,
	secret: []u8,
	counter: u64,
	algorithm := Algorithm.SHA1,
	digits: u8 = 6,
) -> (string, Error) {
	if len(secret) == 0 {
		return "", .Invalid_Secret
	}
	if err := validate_digits(digits); err != .None {
		return "", err
	}
	if hash_algorithm_for(algorithm) == .Invalid {
		return "", .Invalid_Secret
	}
	if len(buf) < int(digits) {
		return "", .Buffer_Too_Small
	}
	value := hotp_truncate_unchecked(secret, counter, algorithm, digits)
	return string(format_code_into_unchecked(buf, value, digits)), .None
}

// validate_code_string checks exact length and ASCII digit shape without an
// early exit on invalid characters.
@(private, require_results)
validate_code_string :: proc(code: string, digits: u8) -> Error {
	bad := 0
	for i in 0 ..< len(code) {
		c := code[i]
		if c < '0' || c > '9' {
			bad = 1
		}
	}
	if len(code) != int(digits) || bad != 0 {
		return .Invalid_Code
	}
	return .None
}

// code_matches_unchecked formats candidate digits and compares in constant time.
@(private, require_results)
code_matches_unchecked :: proc(
	secret: []u8,
	code: string,
	counter: u64,
	algorithm: Algorithm,
	digits: u8,
) -> int {
	value := hotp_truncate_unchecked(secret, counter, algorithm, digits)
	buf: [MAX_DIGITS]u8
	formatted := format_code_into_unchecked(buf[:], value, digits)
	return crypto.compare_constant_time(transmute([]u8)code, formatted)
}

// verify_totp checks code across the full -skew ..= +skew window without early
// exit and returns the matched time step. Negative times return Invalid_Period.
@(require_results)
verify_totp :: proc(
	secret: []u8,
	code: string,
	unix_time: i64,
	opts := DEFAULT_OPTIONS,
	skew: u64 = 1,
) -> (matched_step: i64, ok: bool, err: Error) {
	norm, nerr := normalize_options(opts)
	if nerr != .None {
		return 0, false, nerr
	}
	if len(secret) == 0 {
		return 0, false, .Invalid_Secret
	}
	if unix_time < 0 {
		return 0, false, .Invalid_Period
	}
	if cerr := validate_code_string(code, norm.digits); cerr != .None {
		return 0, false, cerr
	}

	current := u64(unix_time) / norm.period
	max_step := u64(max(i64))
	matched_u: u64 = 0
	found: u64 = 0

	// Backward half of the window including delta 0.
	offset: u64 = 0
	for {
		if offset <= current {
			candidate := current - offset
			m := u64(code_matches_unchecked(secret, code, candidate, norm.algorithm, norm.digits))
			mask := u64(0) - m
			matched_u = (matched_u & ~mask) | (candidate & mask)
			found |= m
		} else {
			_ = code_matches_unchecked(secret, code, 0, norm.algorithm, norm.digits)
		}
		if offset == skew {
			break
		}
		offset += 1
	}

	// Forward half of the window excluding delta 0.
	if skew > 0 {
		offset = 1
		for {
			if offset <= max_step - current {
				candidate := current + offset
				m := u64(code_matches_unchecked(secret, code, candidate, norm.algorithm, norm.digits))
				mask := u64(0) - m
				matched_u = (matched_u & ~mask) | (candidate & mask)
				found |= m
			} else {
				_ = code_matches_unchecked(secret, code, 0, norm.algorithm, norm.digits)
			}
			if offset == skew {
				break
			}
			offset += 1
		}
	}

	if found == 0 {
		return 0, false, .None
	}
	return i64(matched_u), true, .None
}

// verify_hotp checks code across counter ..= counter+lookahead without early
// exit and returns the matched counter.
@(require_results)
verify_hotp :: proc(
	secret: []u8,
	code: string,
	counter: u64,
	algorithm := Algorithm.SHA1,
	digits: u8 = 6,
	lookahead: u64 = 0,
) -> (matched_counter: u64, ok: bool, err: Error) {
	if len(secret) == 0 {
		return 0, false, .Invalid_Secret
	}
	if derr := validate_digits(digits); derr != .None {
		return 0, false, derr
	}
	if hash_algorithm_for(algorithm) == .Invalid {
		return 0, false, .Invalid_Secret
	}
	if cerr := validate_code_string(code, digits); cerr != .None {
		return 0, false, cerr
	}

	matched: u64 = 0
	found: u64 = 0
	offset: u64 = 0
	for {
		valid := offset <= max(u64) - counter
		candidate := counter + offset
		m := u64(code_matches_unchecked(secret, code, candidate, algorithm, digits))
		if !valid {
			m = 0
		}
		mask := u64(0) - m
		matched = (matched & ~mask) | (candidate & mask)
		found |= m
		if offset == lookahead {
			break
		}
		offset += 1
	}

	if found == 0 {
		return 0, false, .None
	}
	return matched, true, .None
}
