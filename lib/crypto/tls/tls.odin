package onaz_tls

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/ecdh"
import "core:crypto/hash"
import "core:crypto/x509"

MAX_PLAINTEXT_LEN :: 16384
MAX_RECORD_OVERHEAD :: 256
MAX_CIPHERTEXT_RECORD :: 16384 + 256 + 5

@(private)
RECORD_HEADER_LEN :: 5
@(private)
TLS12_VERSION :: u16(0x0303)
@(private)
TLS13_VERSION :: u16(0x0304)
@(private)
TLS10_VERSION :: u16(0x0301)
@(private)
AEAD_TAG_LEN :: 16
@(private)
AEAD_IV_LEN :: 12
@(private)
RANDOM_LEN :: 32
@(private)
SESSION_ID_LEN :: 32
@(private)
SNI_MAX_LEN :: 253
@(private)
MAX_HANDSHAKE_MESSAGE :: 16384 + 256
@(private)
MAX_CERTIFICATES :: 16
@(private)
MAX_RSA_N :: 512
@(private)
MAX_RSA_E :: 16
@(private)
MAX_EC_POINT :: 133
@(private)
MAX_HASH_LEN :: 48

// Error is the result of a sans-I/O TLS operation.
Error :: enum {
	None,
	Need_More_Data,
	Output_Too_Small,
	Invalid_State,
	Handshake_Failed,
	Bad_Record,
	Record_Overflow,
	Bad_MAC,
	Unsupported_Version,
	Unsupported_Cipher,
	Unsupported_Group,
	Unsupported_Signature,
	Certificate_Verify_Failed,
	Alert_Received,
	Close_Notify,
	Protocol_Violation,
	Invalid_Argument,
}

// State is the handshake state of a Client.
State :: enum u8 {
	Init,
	Wait_Server_Hello,
	Wait_Encrypted_Extensions,
	Wait_Cert_Or_Finished,
	Wait_Cert_Verify,
	Wait_Finished,
	Connected,
	Closing,
	Closed,
	Failed,
}

// Cipher_Suite is a TLS 1.3 cipher suite.
Cipher_Suite :: enum u16 {
	TLS_AES_128_GCM_SHA256       = 0x1301,
	TLS_AES_256_GCM_SHA384       = 0x1302,
	TLS_CHACHA20_POLY1305_SHA256 = 0x1303,
}

// Named_Group is a TLS 1.3 supported group.
Named_Group :: enum u16 {
	None            = 0,
	X25519MLKEM768  = 0x11EC,
	X25519          = 0x001D,
	SECP256R1       = 0x0017,
}

// Client_Config configures a client before client_init.
// hybrid nil keeps the default X25519 ClientHello; non-nil enables X25519MLKEM768.
// Its memory belongs to the caller, serves one connection at a time and must stay
// valid until the handshake finished or failed, or until client_reset.
Client_Config :: struct {
	server_name:          string,
	alpn:                 []string,
	insecure_skip_verify: bool,
	verify_cert:          proc(certs_der: [][]u8, server_name: string, user_data: rawptr) -> bool,
	verify_user_data:     rawptr,
	hybrid:               ^X25519MLKEM768_State,
}

// Event_Kind identifies what client_feed produced.
Event_Kind :: enum u8 {
	None,
	Need_Flush,
	Handshake_Complete,
	Application_Data,
	Alert,
	Close_Notify,
}

// Event is the result of client_feed. data is borrowed from recv_buf.
Event :: struct {
	kind:        Event_Kind,
	data:        []u8,
	alert_level: u8,
	alert_desc:  u8,
}

// Leaf_Public_Key keeps the server certificate public key across calls.
@(private)
Leaf_Public_Key :: struct {
	alg:       x509.Public_Key_Algorithm,
	rsa_n:     [MAX_RSA_N]u8,
	rsa_n_len: int,
	rsa_e:     [MAX_RSA_E]u8,
	rsa_e_len: int,
	ec_point:  [MAX_EC_POINT]u8,
	ec_len:    int,
}

// Client is a sans-I/O TLS 1.3 client. The zero value is valid.
Client :: struct {
	cfg:               Client_Config,
	state:             State,
	suite:             Cipher_Suite,
	negotiated_group:  Named_Group,
	hash_algo:         hash.Algorithm,
	aead_algo:         aead.Algorithm,
	hash_len:          int,
	key_len:           int,
	negotiated_alpn:   string,
	random:            [RANDOM_LEN]u8,
	session_id:        [SESSION_ID_LEN]u8,
	transcript:        hash.Context,
	ch_hash256:        hash.Context,
	ch_hash384:        hash.Context,
	x25519_priv:       ecdh.Private_Key,
	p256_priv:         ecdh.Private_Key,
	has_x25519:        bool,
	has_p256:          bool,
	hrr_done:          bool,
	hrr_suite:         u16,
	handshake_secret:  [MAX_HASH_LEN]u8,
	master_secret:     [MAX_HASH_LEN]u8,
	client_hs_secret:  [MAX_HASH_LEN]u8,
	server_hs_secret:  [MAX_HASH_LEN]u8,
	client_app_secret: [MAX_HASH_LEN]u8,
	server_app_secret: [MAX_HASH_LEN]u8,
	exporter_master:   [MAX_HASH_LEN]u8,
	tx_aead:           aead.Context,
	rx_aead:           aead.Context,
	tx_iv:             [AEAD_IV_LEN]u8,
	rx_iv:             [AEAD_IV_LEN]u8,
	tx_seq:            u64,
	rx_seq:            u64,
	tx_keys_valid:     bool,
	rx_keys_valid:     bool,
	got_cert_request:  bool,
	cert_req_ctx:      [255]u8,
	cert_req_ctx_len:  int,
	leaf:              Leaf_Public_Key,
	hs_buf:            [MAX_HANDSHAKE_MESSAGE]u8,
	hs_len:            int,
}

// Reader is a checked cursor over untrusted handshake bytes.
@(private)
Reader :: struct {
	data: []u8,
	pos:  int,
}

@(private)
reader_init :: proc(r: ^Reader, data: []u8) {
	r.data = data
	r.pos = 0
}

@(private)
reader_remaining :: proc(r: ^Reader) -> int {
	return len(r.data) - r.pos
}

@(private)
reader_u8 :: proc(r: ^Reader) -> (v: u8, ok: bool) {
	if r.pos < 0 || r.pos >= len(r.data) {
		return 0, false
	}
	v = r.data[r.pos]
	r.pos += 1
	return v, true
}

@(private)
reader_u16 :: proc(r: ^Reader) -> (v: u16, ok: bool) {
	b, bok := reader_bytes(r, 2)
	if !bok {
		return 0, false
	}
	return (u16(b[0]) << 8) | u16(b[1]), true
}

@(private)
reader_u24 :: proc(r: ^Reader) -> (v: int, ok: bool) {
	b, bok := reader_bytes(r, 3)
	if !bok {
		return 0, false
	}
	return (int(b[0]) << 16) | (int(b[1]) << 8) | int(b[2]), true
}

@(private)
reader_bytes :: proc(r: ^Reader, n: int) -> (b: []u8, ok: bool) {
	if n < 0 || r.pos < 0 || r.pos > len(r.data) || n > len(r.data) - r.pos {
		return nil, false
	}
	b = r.data[r.pos:r.pos + n]
	r.pos += n
	return b, true
}

@(private)
reader_rest :: proc(r: ^Reader) -> []u8 {
	if r.pos < 0 || r.pos > len(r.data) {
		return nil
	}
	return r.data[r.pos:]
}

// Writer is a checked cursor over a caller-owned output buffer.
@(private)
Writer :: struct {
	data: []u8,
	len:  int,
}

@(private)
writer_init :: proc(w: ^Writer, data: []u8) {
	w.data = data
	w.len = 0
}

@(private)
writer_u8 :: proc(w: ^Writer, v: u8) -> bool {
	if w.len < 0 || w.len >= len(w.data) {
		return false
	}
	w.data[w.len] = v
	w.len += 1
	return true
}

@(private)
writer_u16 :: proc(w: ^Writer, v: u16) -> bool {
	if w.len < 0 || w.len > len(w.data) - 2 {
		return false
	}
	w.data[w.len] = u8(v >> 8)
	w.data[w.len + 1] = u8(v)
	w.len += 2
	return true
}

@(private)
writer_u24 :: proc(w: ^Writer, v: int) -> bool {
	if w.len < 0 || w.len > len(w.data) - 3 {
		return false
	}
	w.data[w.len] = u8(v >> 16)
	w.data[w.len + 1] = u8(v >> 8)
	w.data[w.len + 2] = u8(v)
	w.len += 3
	return true
}

@(private)
writer_bytes :: proc(w: ^Writer, b: []u8) -> bool {
	if w.len < 0 || w.len > len(w.data) || len(b) > len(w.data) - w.len {
		return false
	}
	copy(w.data[w.len:], b)
	w.len += len(b)
	return true
}

@(private)
writer_set_u16 :: proc(w: ^Writer, offset: int, v: u16) -> bool {
	if offset < 0 || offset > w.len - 2 || offset > len(w.data) - 2 {
		return false
	}
	w.data[offset] = u8(v >> 8)
	w.data[offset + 1] = u8(v)
	return true
}

@(private)
writer_set_u24 :: proc(w: ^Writer, offset: int, v: int) -> bool {
	if offset < 0 || offset > w.len - 3 || offset > len(w.data) - 3 {
		return false
	}
	w.data[offset] = u8(v >> 16)
	w.data[offset + 1] = u8(v >> 8)
	w.data[offset + 2] = u8(v)
	return true
}

@(private)
get_u16 :: proc(b: []u8) -> u16 {
	return (u16(b[0]) << 8) | u16(b[1])
}

@(private)
put_u16 :: proc(b: []u8, v: u16) {
	b[0] = u8(v >> 8)
	b[1] = u8(v)
}

@(private)
valid_alpn :: proc(alpn: []string) -> bool {
	total := 0
	for p in alpn {
		if len(p) == 0 || len(p) > 255 {
			return false
		}
		total += 1 + len(p)
		if total > 2048 || len(alpn) > 32 {
			return false
		}
	}
	return true
}

// client_init initializes c from cfg. c may start zeroed or hold a prior connection.
@(require_results)
client_init :: proc(c: ^Client, cfg: Client_Config) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	crypto.zero_explicit(c, size_of(Client))
	if len(cfg.server_name) > SNI_MAX_LEN {
		return .Invalid_Argument
	}
	if cfg.server_name == "" && !cfg.insecure_skip_verify && cfg.verify_cert == nil {
		return .Invalid_Argument
	}
	if !valid_alpn(cfg.alpn) {
		return .Invalid_Argument
	}
	c.cfg = cfg
	c.state = .Init
	return .None
}

// client_reset wipes all key material and returns c to its zero-initialized state.
client_reset :: proc(c: ^Client) {
	if c == nil {
		return
	}
	hybrid_clear_client(c)
	crypto.zero_explicit(c, size_of(Client))
}

// client_start_handshake writes the ClientHello record into out and starts the handshake.
@(require_results)
client_start_handshake :: proc(c: ^Client, out: []u8) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Init {
		return 0, .Invalid_State
	}
	return handshake_start(c, out)
}

// client_feed processes bytes from recv_buf, writing any reply to send_buf.
// data in the returned event borrows recv_buf until the next call.
@(require_results)
client_feed :: proc(
	c: ^Client,
	recv_buf: []u8,
	send_buf: []u8,
) -> (
	consumed: int,
	send_written: int,
	event: Event,
	err: Error,
) {
	if c == nil {
		return 0, 0, {}, .Invalid_Argument
	}
	return feed_impl(c, recv_buf, send_buf)
}

// client_encrypt writes one encrypted ApplicationData record into dst.
@(require_results)
client_encrypt :: proc(c: ^Client, dst: []u8, plaintext: []u8) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Connected {
		return 0, .Invalid_State
	}
	if len(plaintext) > MAX_PLAINTEXT_LEN {
		return 0, .Record_Overflow
	}
	return record_encrypt_inner(c, dst, content_application_data, plaintext)
}

// client_close_notify writes an encrypted close_notify alert record into dst.
@(require_results)
client_close_notify :: proc(c: ^Client, dst: []u8) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	switch c.state {
	case .Connected:
		n, werr := record_send_alert(c, dst, alert_level_warning, alert_close_notify)
		if werr != .None {
			return 0, werr
		}
		c.state = .Closing
		return n, .None
	case .Closing, .Closed:
		return 0, .None
	case .Init,
	     .Wait_Server_Hello,
	     .Wait_Encrypted_Extensions,
	     .Wait_Cert_Or_Finished,
	     .Wait_Cert_Verify,
	     .Wait_Finished,
	     .Failed:
		return 0, .Invalid_State
	}
	return 0, .Invalid_State
}

// client_state returns the current handshake state.
client_state :: proc(c: ^Client) -> State {
	if c == nil {
		return .Failed
	}
	return c.state
}

// client_negotiated_cipher returns the negotiated cipher suite.
client_negotiated_cipher :: proc(c: ^Client) -> Cipher_Suite {
	if c == nil {
		return Cipher_Suite(0)
	}
	return c.suite
}

// client_negotiated_alpn returns the accepted ALPN protocol, or "".
client_negotiated_alpn :: proc(c: ^Client) -> string {
	if c == nil {
		return ""
	}
	return c.negotiated_alpn
}

// client_negotiated_group returns the key exchange group used by the handshake.
client_negotiated_group :: proc(c: ^Client) -> Named_Group {
	if c == nil {
		return .None
	}
	return c.negotiated_group
}

// client_channel_binding_exporter derives RFC 9266 tls-exporter channel binding bytes.
@(require_results)
client_channel_binding_exporter :: proc(c: ^Client, dst: []u8) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	if c.state != .Connected && c.state != .Closing {
		return .Invalid_State
	}
	return key_schedule_exporter(c, dst)
}
