package tls12

import "base:runtime"
import "core:crypto/aead"
import "core:crypto/hash"
import "core:net"

VERSION_1_2 :: 0x0303
VERSION_1_0 :: 0x0301
VERSION_1_1 :: 0x0302
MAX_PLAINTEXT :: 16384
MAX_CIPHERTEXT :: 16384 + 2048
TAG_SIZE :: 16
MAX_HANDSHAKE_FLIGHT :: 256 * 1024
RANDOM_SIZE :: 32
MASTER_SECRET_SIZE :: 48
FINISHED_VERIFY_SIZE :: 12

CONTENT_HANDSHAKE :: 22
CONTENT_ALERT :: 21
CONTENT_CHANGE_CIPHER_SPEC :: 20
CONTENT_APPLICATION_DATA :: 23

Cipher_Suite :: enum u16 {
	ECDHE_ECDSA_WITH_AES_128_GCM_SHA256       = 0xC02B,
	ECDHE_ECDSA_WITH_AES_256_GCM_SHA384       = 0xC02C,
	ECDHE_RSA_WITH_AES_128_GCM_SHA256         = 0xC02F,
	ECDHE_RSA_WITH_AES_256_GCM_SHA384         = 0xC030,
	ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256 = 0xCCA9,
	ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256   = 0xCCA8,
}

Protocol_Error :: enum {
	None = 0,
	Close_Notify,
	Unexpected_Message,
	Bad_Record_Mac,
	Record_Overflow,
	Handshake_Failure,
	Bad_Certificate,
	Unsupported_Certificate,
	Certificate_Expired,
	Unknown_Ca,
	Certificate_Unknown,
	Illegal_Parameter,
	Decode_Error,
	Decrypt_Error,
	Protocol_Version,
	Insufficient_Security,
	Internal_Error,
	Missing_Extension,
	Unsupported_Extension,
	No_Renegotiation,
	General_Error,
}

General_Error :: enum {
	None,
	Invalid_Hostname,
	Key_Generation_Failed,
	Bad_State,
	Unsupported_Suite,
}

Error :: union #shared_nil {
	runtime.Allocator_Error,
	net.TCP_Send_Error,
	net.TCP_Recv_Error,
	General_Error,
	Protocol_Error,
}

Suite_Info :: struct {
	suite:       Cipher_Suite,
	hash_algo:   hash.Algorithm,
	aead_algo:   aead.Algorithm,
	key_size:    int,
	iv_size:     int,
	explicit_size: int,
	is_ecdsa:    bool,
}

suite_info :: proc "contextless" (suite: Cipher_Suite) -> (info: Suite_Info, ok: bool) {
	switch suite {
	case .ECDHE_ECDSA_WITH_AES_128_GCM_SHA256:
		return {suite, .SHA256, .AES_GCM_128, 16, 4, 8, true}, true
	case .ECDHE_ECDSA_WITH_AES_256_GCM_SHA384:
		return {suite, .SHA384, .AES_GCM_256, 32, 4, 8, true}, true
	case .ECDHE_RSA_WITH_AES_128_GCM_SHA256:
		return {suite, .SHA256, .AES_GCM_128, 16, 4, 8, false}, true
	case .ECDHE_RSA_WITH_AES_256_GCM_SHA384:
		return {suite, .SHA384, .AES_GCM_256, 32, 4, 8, false}, true
	case .ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256:
		return {suite, .SHA256, .CHACHA20POLY1305, 32, 12, 0, true}, true
	case .ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256:
		return {suite, .SHA256, .CHACHA20POLY1305, 32, 12, 0, false}, true
	}
	return {}, false
}

@(rodata)
OFFERED_SUITES := []Cipher_Suite{
	.ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256,
	.ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
	.ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
	.ECDHE_RSA_WITH_AES_128_GCM_SHA256,
	.ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
	.ECDHE_RSA_WITH_AES_256_GCM_SHA384,
}

State :: struct {
	allocator:     runtime.Allocator,
	info:          Suite_Info,
	client_key:    [32]byte,
	server_key:    [32]byte,
	client_iv:     [12]byte,
	server_iv:     [12]byte,
	tx_ctx:        aead.Context,
	rx_ctx:        aead.Context,
	tx_seq:        u64,
	rx_seq:        u64,
	handshaked:    bool,
	fd_open:       bool,
	encrypted_rx:  bool,
	err:           Error,
	rx_buf:        [MAX_PLAINTEXT]byte,
	rx_pos:        int,
	rx_len:        int,
	rx_type:       byte,
}

// Socket is one TLS 1.2 client connection. The zero value is a valid
// closed socket. After a successful handshake a Socket must never be
// copied.
Socket :: struct {
	fd:              net.TCP_Socket,
	cipher_suite:    Cipher_Suite,
	negotiated_alpn: string,
	_state:          State,
}