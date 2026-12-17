// SCRAM-SHA-256/SCRAM-SHA-256-PLUS and legacy MD5/cleartext auth helpers.
package postgres

import "core:crypto"
import "core:crypto/hmac"
import "core:crypto/legacy/md5"
import "core:crypto/pbkdf2"
import "core:crypto/sha2"
import "core:encoding/base64"

@(private)
SCRAM_MAX_NONCE :: 128
@(private)
SCRAM_MAX_FIRST :: 1024
@(private)
SCRAM_MAX_FINAL :: 1024
@(private)
SCRAM_MAX_GS2 :: 512
@(private)
SCRAM_MAX_CBIND_B64 :: 512
@(private)
SCRAM_MAX_ITERATIONS :: u32(16_777_216)

// Scram_First_Input configures the SCRAM client-first-message.
Scram_First_Input :: struct {
	user:         string,
	nonce:        string,
	plus:         bool,
	cb_supported: bool,
	cb_type:      string,
	cb_data:      []byte,
}

// Scram_Client keeps per-connection SCRAM state; zero value is reset.
Scram_Client :: struct {
	plus:                 bool,
	gs2_len:              int,
	client_first:         [SCRAM_MAX_FIRST]u8,
	client_first_len:     int,
	client_nonce:         [SCRAM_MAX_NONCE]u8,
	client_nonce_len:     int,
	cbind_b64:            [SCRAM_MAX_CBIND_B64]u8,
	cbind_b64_len:        int,
	expected_server_sig:  [32]u8,
	sig_ready:            bool,
}

// scram_reset wipes SCRAM state and key material.
scram_reset :: proc(s: ^Scram_Client) {
	if s == nil {
		return
	}
	crypto.zero_explicit(s, size_of(Scram_Client))
}

// scram_client_first builds the SCRAM client-first-message and saves state.
@(require_results)
scram_client_first :: proc(s: ^Scram_Client, out: []byte, input: Scram_First_Input) -> (n: int, err: Error) {
	if s == nil {
		return 0, .Invalid_Argument
	}
	if len(input.nonce) == 0 || len(input.nonce) > SCRAM_MAX_NONCE {
		return 0, .Invalid_Argument
	}
	for b in transmute([]byte)input.nonce {
		if b == ',' || b == 0 {
			return 0, .Invalid_Argument
		}
	}
	if input.plus {
		if len(input.cb_type) == 0 || len(input.cb_data) == 0 {
			return 0, .Invalid_Argument
		}
	}
	cbind_input: [SCRAM_MAX_GS2]u8
	clen := 0
	if input.plus {
		for b in transmute([]byte)input.cb_type {
			if b == ',' || b == 0 {
				return 0, .Invalid_Argument
			}
		}
		if !_scram_append(cbind_input[:], &clen, transmute([]byte)string("p=")) ||
		   !_scram_append(cbind_input[:], &clen, transmute([]byte)input.cb_type) ||
		   !_scram_append(cbind_input[:], &clen, transmute([]byte)string(",,")) ||
		   !_scram_append(cbind_input[:], &clen, input.cb_data) {
			return 0, .Invalid_Argument
		}
	} else if input.cb_supported {
		if !_scram_append(cbind_input[:], &clen, transmute([]byte)string("y,,")) {
			return 0, .Invalid_Argument
		}
	} else {
		if !_scram_append(cbind_input[:], &clen, transmute([]byte)string("n,,")) {
			return 0, .Invalid_Argument
		}
	}
	gs2_len := 3
	if input.plus {
		gs2_len = 2 + len(input.cb_type) + 2
	}
	cbind_b64_buf: [SCRAM_MAX_CBIND_B64]u8
	encoded, berr := base64.encode_into_buf(cbind_b64_buf[:], cbind_input[:clen])
	if berr != nil {
		return 0, .Output_Too_Small
	}
	if len(encoded) > SCRAM_MAX_CBIND_B64 {
		return 0, .Output_Too_Small
	}
	first_buf: [SCRAM_MAX_FIRST]u8
	first_len := 0
	if !_scram_append(first_buf[:], &first_len, cbind_input[:gs2_len]) ||
	   !_scram_append(first_buf[:], &first_len, transmute([]byte)string("n=")) {
		return 0, .Invalid_Argument
	}
	for b in transmute([]byte)input.user {
		if b == 0 {
			return 0, .Invalid_Argument
		}
		if b == ',' {
			if !_scram_append(first_buf[:], &first_len, transmute([]byte)string("=2C")) {
				return 0, .Invalid_Argument
			}
		} else if b == '=' {
			if !_scram_append(first_buf[:], &first_len, transmute([]byte)string("=3D")) {
				return 0, .Invalid_Argument
			}
		} else {
			if first_len >= len(first_buf) {
				return 0, .Invalid_Argument
			}
			first_buf[first_len] = b
			first_len += 1
		}
	}
	if !_scram_append(first_buf[:], &first_len, transmute([]byte)string(",r=")) ||
	   !_scram_append(first_buf[:], &first_len, transmute([]byte)input.nonce) {
		return 0, .Invalid_Argument
	}
	if len(out) < first_len {
		return 0, .Output_Too_Small
	}
	copy(out[:first_len], first_buf[:first_len])
	if first_len > len(s.client_first) || len(encoded) > len(s.cbind_b64) || len(input.nonce) > len(s.client_nonce) {
		return 0, .Invalid_Argument
	}
	copy(s.client_first[:], first_buf[:first_len])
	s.client_first_len = first_len
	copy(s.client_nonce[:], transmute([]byte)input.nonce)
	s.client_nonce_len = len(input.nonce)
	copy(s.cbind_b64[:], encoded)
	s.cbind_b64_len = len(encoded)
	s.gs2_len = gs2_len
	s.plus = input.plus
	s.sig_ready = false
	return first_len, .None
}

// scram_client_final validates server-first and builds client-final.
@(require_results)
scram_client_final :: proc(
	s: ^Scram_Client,
	out: []byte,
	password: string,
	server_first: string,
) -> (n: int, err: Error) {
	if s == nil {
		return 0, .Invalid_Argument
	}
	if s.client_first_len <= s.gs2_len || len(server_first) > SCRAM_MAX_FIRST {
		return 0, .Protocol_Error
	}
	sf_nonce, salt_b64, iters, pok := _scram_parse_server_first(server_first)
	if !pok {
		return 0, .Protocol_Error
	}
	if len(sf_nonce) < s.client_nonce_len ||
	   string(sf_nonce[:s.client_nonce_len]) != string(s.client_nonce[:s.client_nonce_len]) {
		return 0, .Auth_Failed
	}
	salt_buf: [256]u8
	salt_dec, derr := base64.decode_into_buf(salt_buf[:], salt_b64, options = {.Strict})
	if derr != nil || len(salt_dec) == 0 {
		return 0, .Protocol_Error
	}
	final_no_proof: [SCRAM_MAX_FINAL]u8
	fn := 0
	if !_scram_append(final_no_proof[:], &fn, transmute([]byte)string("c=")) ||
	   !_scram_append(final_no_proof[:], &fn, s.cbind_b64[:s.cbind_b64_len]) ||
	   !_scram_append(final_no_proof[:], &fn, transmute([]byte)string(",r=")) ||
	   !_scram_append(final_no_proof[:], &fn, transmute([]byte)sf_nonce) {
		return 0, .Protocol_Error
	}
	salted: [32]u8
	client_key: [32]u8
	stored_key: [32]u8
	client_sig: [32]u8
	server_key: [32]u8
	proof: [32]u8
	expected_sig: [32]u8
	defer crypto.zero_explicit(&salted, size_of(salted))
	defer crypto.zero_explicit(&client_key, size_of(client_key))
	defer crypto.zero_explicit(&client_sig, size_of(client_sig))
	defer crypto.zero_explicit(&server_key, size_of(server_key))
	defer crypto.zero_explicit(&proof, size_of(proof))
	pbkdf2.derive(.SHA256, transmute([]byte)password, salt_dec, iters, salted[:])
	hmac.sum(.SHA256, client_key[:], transmute([]byte)string("Client Key"), salted[:])
	sha_ctx: sha2.Context_256
	sha2.init_256(&sha_ctx)
	sha2.update(&sha_ctx, client_key[:])
	sha2.final(&sha_ctx, stored_key[:])
	_sram_hmac_auth(&client_sig, stored_key[:], s, server_first, final_no_proof[:fn])
	for i in 0 ..< 32 {
		proof[i] = client_key[i] ~ client_sig[i]
	}
	hmac.sum(.SHA256, server_key[:], transmute([]byte)string("Server Key"), salted[:])
	_sram_hmac_auth(&expected_sig, server_key[:], s, server_first, final_no_proof[:fn])
	proof_b64_buf: [64]u8
	proof_enc, perr := base64.encode_into_buf(proof_b64_buf[:], proof[:])
	if perr != nil {
		return 0, .Output_Too_Small
	}
	final_buf: [SCRAM_MAX_FINAL]u8
	flen := 0
	if !_scram_append(final_buf[:], &flen, final_no_proof[:fn]) ||
	   !_scram_append(final_buf[:], &flen, transmute([]byte)string(",p=")) ||
	   !_scram_append(final_buf[:], &flen, proof_enc) {
		return 0, .Output_Too_Small
	}
	if len(out) < flen {
		return 0, .Output_Too_Small
	}
	copy(out[:flen], final_buf[:flen])
	s.expected_server_sig = expected_sig
	s.sig_ready = true
	return flen, .None
}

// scram_verify_server_final checks the server-final signature or error.
@(require_results)
scram_verify_server_final :: proc(s: ^Scram_Client, server_final: string) -> (ok: bool, err: Error) {
	if s == nil || !s.sig_ready {
		return false, .Invalid_State
	}
	if len(server_final) == 0 || len(server_final) > 512 {
		return false, .Protocol_Error
	}
	pos := 0
	have_v := false
	sig_buf: [64]u8
	sig_dec: []byte
	for pos < len(server_final) {
		if pos + 1 >= len(server_final) || server_final[pos + 1] != '=' {
			return false, .Protocol_Error
		}
		key := server_final[pos]
		pos += 2
		start := pos
		for pos < len(server_final) && server_final[pos] != ',' {
			pos += 1
		}
		val := server_final[start:pos]
		if pos < len(server_final) {
			pos += 1
		}
		switch key {
		case 'e':
			return false, .Auth_Failed
		case 'v':
			if have_v {
				return false, .Protocol_Error
			}
			decoded, derr := base64.decode_into_buf(sig_buf[:], val, options = {.Strict})
			if derr != nil {
				return false, .Protocol_Error
			}
			sig_dec = decoded
			have_v = true
		}
	}
	if !have_v || len(sig_dec) != 32 {
		return false, .Protocol_Error
	}
	if crypto.compare_constant_time(sig_dec, s.expected_server_sig[:]) != 1 {
		return false, .Auth_Failed
	}
	return true, .None
}

// md5_password_response writes the PostgreSQL "md5..." password string.
@(require_results)
md5_password_response :: proc(out: []byte, user, password: string, salt: [4]u8) -> (n: int, err: Error) {
	if len(out) < 35 {
		return 0, .Output_Too_Small
	}
	inner: [16]u8
	outer: [16]u8
	inner_hex: [32]u8
	outer_hex: [32]u8
	defer crypto.zero_explicit(&inner, size_of(inner))
	defer crypto.zero_explicit(&outer, size_of(outer))
	ctx: md5.Context
	md5.init(&ctx)
	md5.update(&ctx, transmute([]byte)password)
	md5.update(&ctx, transmute([]byte)user)
	md5.final(&ctx, inner[:])
	for b, i in inner {
		_scram_hex_put_lower(inner_hex[i * 2:], b)
	}
	md5.init(&ctx)
	md5.update(&ctx, inner_hex[:])
	salt_copy := salt
	md5.update(&ctx, salt_copy[:])
	md5.final(&ctx, outer[:])
	for b, i in outer {
		_scram_hex_put_lower(outer_hex[i * 2:], b)
	}
	copy(out[0:3], "md5")
	copy(out[3:35], outer_hex[:])
	return 35, .None
}

@(private)
_sram_hmac_auth :: proc(
	dst: ^[32]u8,
	key: []byte,
	s: ^Scram_Client,
	server_first: string,
	final_no_proof: []byte,
) {
	ctx: hmac.Context
	hmac.init(&ctx, .SHA256, key)
	hmac.update(&ctx, s.client_first[s.gs2_len:s.client_first_len])
	hmac.update(&ctx, transmute([]byte)string(","))
	hmac.update(&ctx, transmute([]byte)server_first)
	hmac.update(&ctx, transmute([]byte)string(","))
	hmac.update(&ctx, final_no_proof)
	hmac.final(&ctx, dst[:])
}

@(private)
_scram_parse_server_first :: proc(sf: string) -> (nonce, salt: string, iters: u32, ok: bool) {
	have_r, have_s, have_i := false, false, false
	pos := 0
	for pos < len(sf) {
		if pos + 1 >= len(sf) || sf[pos + 1] != '=' {
			return "", "", 0, false
		}
		key := sf[pos]
		pos += 2
		start := pos
		for pos < len(sf) && sf[pos] != ',' {
			pos += 1
		}
		val := sf[start:pos]
		if pos < len(sf) {
			pos += 1
		}
		if len(val) == 0 {
			return "", "", 0, false
		}
		switch key {
		case 'r':
			if have_r {
				return "", "", 0, false
			}
			nonce = val
			have_r = true
		case 's':
			if have_s {
				return "", "", 0, false
			}
			salt = val
			have_s = true
		case 'i':
			if have_i || len(val) > 9 {
				return "", "", 0, false
			}
			v := u64(0)
			for b in transmute([]byte)val {
				if b < '0' || b > '9' {
					return "", "", 0, false
				}
				v = v * 10 + u64(b - '0')
				if v > u64(SCRAM_MAX_ITERATIONS) {
					return "", "", 0, false
				}
			}
			if v == 0 {
				return "", "", 0, false
			}
			iters = u32(v)
			have_i = true
		case 'm':
			return "", "", 0, false
		}
	}
	if !have_r || !have_s || !have_i {
		return "", "", 0, false
	}
	return nonce, salt, iters, true
}

@(private)
_scram_append :: proc(dst: []byte, pos: ^int, src: []byte) -> bool {
	if pos^ < 0 || len(src) > len(dst) - pos^ {
		return false
	}
	copy(dst[pos^:], src)
	pos^ += len(src)
	return true
}

@(private)
_scram_hex_put_lower :: proc(dst: []byte, b: u8) {
	hi := b >> 4
	lo := b & 0x0F
	dst[0] = u8('0' + hi) if hi < 10 else u8('a' + hi - 10)
	dst[1] = u8('0' + lo) if lo < 10 else u8('a' + lo - 10)
}
