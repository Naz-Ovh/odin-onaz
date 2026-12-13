package tls12

import "base:runtime"
import "core:bytes"
import "core:crypto/cert_store"
import "core:crypto/ecdsa"
import "core:crypto/hash"
import "core:crypto/rsa"
import "core:crypto/x509"
import "core:time"

HS_CLIENT_HELLO :: 1
HS_SERVER_HELLO :: 2
HS_CERTIFICATE :: 11
HS_SERVER_KEY_EXCHANGE :: 12
HS_CERTIFICATE_REQUEST :: 13
HS_SERVER_HELLO_DONE :: 14
HS_CLIENT_KEY_EXCHANGE :: 16
HS_FINISHED :: 20
HS_NEW_SESSION_TICKET :: 4

EXT_SERVER_NAME :: 0
EXT_EC_POINT_FORMATS :: 11
EXT_SUPPORTED_GROUPS :: 10
EXT_SIGNATURE_ALGORITHMS :: 13
EXT_ALPN :: 16
EXT_EXTENDED_MASTER_SECRET :: 23
EXT_RENEGOTIATION_INFO :: 65281
EXT_SESSION_TICKET :: 35

GROUP_SECP256R1 :: 0x0017
GROUP_X25519 :: 0x001d

cursor :: struct {
	data: []byte,
	pos:  int,
}

cur_left :: proc(c: ^cursor) -> int {
	return len(c.data) - c.pos
}

cur_u8 :: proc(c: ^cursor) -> (byte, bool) {
	if cur_left(c) < 1 {
		return 0, false
	}
	v := c.data[c.pos]
	c.pos += 1
	return v, true
}

cur_u16 :: proc(c: ^cursor) -> (u16, bool) {
	if cur_left(c) < 2 {
		return 0, false
	}
	v := get_u16be(c.data[c.pos:c.pos + 2])
	c.pos += 2
	return v, true
}

cur_u24 :: proc(c: ^cursor) -> (int, bool) {
	if cur_left(c) < 3 {
		return 0, false
	}
	v := (int(c.data[c.pos]) << 16) | (int(c.data[c.pos + 1]) << 8) | int(c.data[c.pos + 2])
	c.pos += 3
	return v, true
}

cur_bytes :: proc(c: ^cursor, n: int) -> ([]byte, bool) {
	if n < 0 || cur_left(c) < n {
		return nil, false
	}
	v := c.data[c.pos:c.pos + n]
	c.pos += n
	return v, true
}

put_u8d :: proc(d: ^[dynamic]byte, v: byte) {
	append(d, v)
}

put_u16d :: proc(d: ^[dynamic]byte, v: u16) {
	append(d, byte(v >> 8), byte(v))
}

put_u24d :: proc(d: ^[dynamic]byte, v: int) {
	append(d, byte(v >> 16), byte(v >> 8), byte(v))
}

put_bytesd :: proc(d: ^[dynamic]byte, data: []byte) {
	append(d, ..data)
}

// hs_reader reassembles handshake messages across records.
hs_reader :: struct {
	sock: ^Socket,
	buf:  [dynamic]byte,
	pos:  int,
}

hs_reader_init :: proc(r: ^hs_reader, sock: ^Socket, allocator: runtime.Allocator) -> Error {
	r.sock = sock
	buf, merr := make([dynamic]byte, 0, 8192, allocator)
	if merr != nil {
		return merr
	}
	r.buf = buf
	r.pos = 0
	return nil
}

hs_reader_destroy :: proc(r: ^hs_reader) {
	delete(r.buf)
	r^ = {}
}

hs_reader_compact :: proc(r: ^hs_reader) {
	if r.pos == 0 {
		return
	}
	left := len(r.buf) - r.pos
	copy(r.buf[:left], r.buf[r.pos:])
	delete(r.buf[left:])
	r.pos = 0
}

hs_reader_fill_record :: proc(r: ^hs_reader) -> Error {
	st := &r.sock._state
	wire: [MAX_CIPHERTEXT]byte
	typ, version, payload, rerr := read_record_raw(r.sock.fd, wire[:])
	if rerr != nil {
		return rerr
	}
	if version != VERSION_1_2 && version != VERSION_1_0 && version != VERSION_1_1 {
		return Protocol_Error.Protocol_Version
	}
	if !st.encrypted_rx {
		if typ == CONTENT_ALERT {
			return parse_alert(payload)
		}
		if typ != CONTENT_HANDSHAKE {
			return Protocol_Error.Unexpected_Message
		}
		if len(r.buf) + len(payload) > MAX_HANDSHAKE_FLIGHT {
			return Protocol_Error.Record_Overflow
		}
		append(&r.buf, ..payload) or_return
		return nil
	}
	plain_len, derr := decrypt_record(st, typ, version, payload, st.rx_buf[:])
	if derr != nil {
		return derr
	}
	plain := st.rx_buf[:plain_len]
	if typ == CONTENT_ALERT {
		return parse_alert(plain)
	}
	if typ != CONTENT_HANDSHAKE {
		return Protocol_Error.Unexpected_Message
	}
	if len(r.buf) + plain_len > MAX_HANDSHAKE_FLIGHT {
		return Protocol_Error.Record_Overflow
	}
	append(&r.buf, ..plain) or_return
	return nil
}

// hs_next_msg returns the next complete handshake message (header
// included) as a slice into the reader buffer, valid until hs_consume.
hs_next_msg :: proc(r: ^hs_reader) -> ([]byte, Error) {
	for {
		unread := len(r.buf) - r.pos
		if unread >= 4 {
			msg_len := (int(r.buf[r.pos + 1]) << 16) | (int(r.buf[r.pos + 2]) << 8) | int(r.buf[r.pos + 3])
			if msg_len > MAX_HANDSHAKE_FLIGHT {
				return nil, Protocol_Error.Record_Overflow
			}
			if unread >= 4 + msg_len {
				return r.buf[r.pos:r.pos + 4 + msg_len], nil
			}
		}
		hs_reader_compact(r)
		if err := hs_reader_fill_record(r); err != nil {
			return nil, err
		}
	}
}

hs_consume :: proc(r: ^hs_reader, msg: []byte) {
	r.pos += len(msg)
	if r.pos == len(r.buf) {
		r.pos = 0
		clear(&r.buf)
	}
}

build_client_hello :: proc(
	allocator: runtime.Allocator,
	host: string,
	is_ip: bool,
	client_random: []byte,
	session_id: []byte,
	ticket: []byte,
	offer_ticket: bool,
	out: ^[dynamic]byte,
) -> Error {
	if len(session_id) > 32 || len(ticket) > MAX_SESSION_TICKET {
		return Protocol_Error.Illegal_Parameter
	}
	ext_made, ext_err := make([dynamic]byte, 0, 512, allocator)
	if ext_err != nil {
		return ext_err
	}
	ext := ext_made
	defer delete(ext)
	// server_name
	if !is_ip && len(host) > 0 {
		append(&ext, byte(EXT_SERVER_NAME >> 8), byte(EXT_SERVER_NAME)) or_return
		body_len := 2 + 1 + 2 + len(host)
		put_u16d(&ext, u16(body_len))
		put_u16d(&ext, u16(1 + 2 + len(host)))
		append(&ext, 0) or_return // host_name
		put_u16d(&ext, u16(len(host)))
		append(&ext, ..transmute([]byte)host) or_return
	}
	// ec_point_formats
	append(&ext, byte(EXT_EC_POINT_FORMATS >> 8), byte(EXT_EC_POINT_FORMATS), 0, 2, 1, 0) or_return
	// supported_groups
	append(&ext, byte(EXT_SUPPORTED_GROUPS >> 8), byte(EXT_SUPPORTED_GROUPS), 0, 6, 0, 4) or_return
	append(&ext, byte(GROUP_X25519 >> 8), byte(GROUP_X25519), byte(GROUP_SECP256R1 >> 8), byte(GROUP_SECP256R1)) or_return
	// signature_algorithms
	sig_algs := []u16{0x0403, 0x0503, 0x0401, 0x0501, 0x0601, 0x0804, 0x0805, 0x0806}
	append(&ext, byte(EXT_SIGNATURE_ALGORITHMS >> 8), byte(EXT_SIGNATURE_ALGORITHMS)) or_return
	put_u16d(&ext, u16(2 + 2 * len(sig_algs)))
	put_u16d(&ext, u16(2 * len(sig_algs)))
	for a in sig_algs {
		put_u16d(&ext, a)
	}
	// renegotiation_info (empty; we refuse renegotiation)
	append(&ext, byte(EXT_RENEGOTIATION_INFO >> 8), byte(EXT_RENEGOTIATION_INFO & 0xff), 0, 1, 0) or_return
	// extended_master_secret
	append(&ext, byte(EXT_EXTENDED_MASTER_SECRET >> 8), byte(EXT_EXTENDED_MASTER_SECRET), 0, 0) or_return
	// ALPN http/1.1
	alpn := transmute([]byte)string("http/1.1")
	append(&ext, byte(EXT_ALPN >> 8), byte(EXT_ALPN)) or_return
	put_u16d(&ext, u16(2 + 1 + len(alpn)))
	put_u16d(&ext, u16(1 + len(alpn)))
	append(&ext, byte(len(alpn))) or_return
	append(&ext, ..alpn) or_return
	// session_ticket (RFC 5077): cached ticket when resuming by
	// ticket, otherwise empty to request a new ticket.
	if offer_ticket {
		append(&ext, byte(EXT_SESSION_TICKET >> 8), byte(EXT_SESSION_TICKET)) or_return
		put_u16d(&ext, u16(len(ticket)))
		append(&ext, ..ticket) or_return
	}

	body_made, body_err := make([dynamic]byte, 0, 512, allocator)
	if body_err != nil {
		return body_err
	}
	body := body_made
	defer delete(body)
	put_u16d(&body, VERSION_1_2)
	append(&body, ..client_random) or_return
	append(&body, byte(len(session_id))) or_return
	append(&body, ..session_id) or_return
	put_u16d(&body, u16(2 * len(OFFERED_SUITES)))
	for s in OFFERED_SUITES {
		put_u16d(&body, u16(s))
	}
	append(&body, 1, 0) or_return // compression: null only
	put_u16d(&body, u16(len(ext)))
	append(&body, ..ext[:]) or_return

	append(out, byte(HS_CLIENT_HELLO)) or_return
	put_u24d(out, len(body))
	append(out, ..body[:]) or_return
	return nil
}

send_handshake_plain :: proc(sock: ^Socket, msg: []byte) -> Error {
	// msg is a complete handshake message; fragment to 16 KiB records.
	sent := 0
	for sent < len(msg) {
		chunk := min(MAX_PLAINTEXT, len(msg) - sent)
		if err := send_plain_record(sock.fd, CONTENT_HANDSHAKE, VERSION_1_2, msg[sent:sent + chunk]); err != nil {
			return err
		}
		sent += chunk
	}
	return nil
}

send_handshake_encrypted :: proc(sock: ^Socket, msg: []byte) -> Error {
	sent := 0
	for sent < len(msg) {
		chunk := min(MAX_PLAINTEXT, len(msg) - sent)
		wire: [MAX_CIPHERTEXT + 5]byte
		n, err := encrypt_record(&sock._state, CONTENT_HANDSHAKE, msg[sent:sent + chunk], wire[:])
		if err != nil {
			return err
		}
		if werr := write_all_tcp(sock.fd, wire[:n]); werr != nil {
			return werr
		}
		sent += chunk
	}
	return nil
}

Server_Hello_Info :: struct {
	random:          [32]byte,
	session_id:      [32]byte,
	session_id_len:  int,
	suite:           Cipher_Suite,
	info:            Suite_Info,
	got_ems:         bool,
	got_alpn:        bool,
	ticket_supported: bool,
	ext_raw_len:     int,
}

parse_server_hello :: proc(msg: []byte) -> (Server_Hello_Info, Error) {
	info: Server_Hello_Info
	c := cursor{data = msg[4:]}
	ver, ok := cur_u16(&c)
	if !ok || ver != VERSION_1_2 {
		return info, Protocol_Error.Protocol_Version
	}
	rand_bytes, rok := cur_bytes(&c, RANDOM_SIZE)
	if !rok {
		return info, Protocol_Error.Decode_Error
	}
	copy(info.random[:], rand_bytes)
	sid_len, sok := cur_u8(&c)
	if !sok || int(sid_len) > 32 {
		return info, Protocol_Error.Decode_Error
	}
	sid_bytes, ok2 := cur_bytes(&c, int(sid_len))
	if !ok2 {
		return info, Protocol_Error.Decode_Error
	}
	copy(info.session_id[:], sid_bytes)
	info.session_id_len = int(sid_len)
	suite_val, cok := cur_u16(&c)
	if !cok {
		return info, Protocol_Error.Decode_Error
	}
	si, sok2 := suite_info(Cipher_Suite(suite_val))
	if !sok2 {
		return info, Protocol_Error.Handshake_Failure
	}
	for s in OFFERED_SUITES {
		if u16(s) == suite_val {
			info.suite = si.suite
			info.info = si
			break
		}
	}
	if info.suite == Cipher_Suite(0) {
		return info, Protocol_Error.Handshake_Failure
	}
	comp, cok2 := cur_u8(&c)
	if !cok2 || comp != 0 {
		return info, Protocol_Error.Illegal_Parameter
	}
	ext_len, eok := cur_u16(&c)
	if !eok || int(ext_len) != cur_left(&c) {
		return {}, Protocol_Error.Decode_Error
	}
	info.ext_raw_len = int(ext_len)
	for cur_left(&c) > 0 {
		etype, tok := cur_u16(&c)
		elen, lok := cur_u16(&c)
		if !tok || !lok {
			return info, Protocol_Error.Decode_Error
		}
		edata, dok := cur_bytes(&c, int(elen))
		if !dok {
			return info, Protocol_Error.Decode_Error
		}
		switch etype {
		case EXT_EXTENDED_MASTER_SECRET:
			if info.got_ems || len(edata) != 0 {
				return info, Protocol_Error.Illegal_Parameter
			}
			info.got_ems = true
		case EXT_ALPN:
			if info.got_alpn {
				return info, Protocol_Error.Illegal_Parameter
			}
			info.got_alpn = true
			if err := check_alpn_ext(edata); err != nil {
				return info, err
			}
		case EXT_SESSION_TICKET:
			info.ticket_supported = true
		case EXT_RENEGOTIATION_INFO:
			if len(edata) != 1 || edata[0] != 0 {
				return info, Protocol_Error.No_Renegotiation
			}
		case:
			// Unknown server extensions are ignored.
		}
	}
	return info, nil
}

check_alpn_ext :: proc(data: []byte) -> Error {
	c := cursor{data = data}
	list_len, ok := cur_u16(&c)
	if !ok || int(list_len) != cur_left(&c) || cur_left(&c) < 1 {
		return Protocol_Error.Decode_Error
	}
	plen, pok := cur_u8(&c)
	if !pok {
		return Protocol_Error.Decode_Error
	}
	proto, dok := cur_bytes(&c, int(plen))
	if !dok || cur_left(&c) != 0 {
		return Protocol_Error.Decode_Error
	}
	if string(proto) != "http/1.1" {
		return Protocol_Error.Illegal_Parameter
	}
	return nil
}

// parse_and_verify_certificate parses the Certificate message, clones
// every DER blob with allocator, verifies the chain, then frees the
// clones. leaf_key_out receives the leaf public key material views;
// the caller must destroy *leaf_out and delete(*leaf_der_out) and the
// intermediate clones returned in ders_out ([dynamic][]byte of DER
// clones, plus certs). On error everything allocated here is freed.
Cert_Result :: struct {
	leaf:        x509.Certificate,
	leaf_der:    []byte,
	intermediates: [dynamic]^x509.Certificate,
	inter_ders:  [dynamic][]byte,
}

free_cert_result :: proc(r: ^Cert_Result, allocator: runtime.Allocator) {
	if len(r.leaf_der) > 0 {
		x509.destroy(&r.leaf, allocator)
		delete(r.leaf_der, allocator)
	}
	for cert in r.intermediates {
		x509.destroy(cert, allocator)
		free(cert, allocator)
	}
	for der in r.inter_ders {
		delete(der, allocator)
	}
	delete(r.intermediates)
	delete(r.inter_ders)
	r^ = {}
}

map_cert_error :: proc "contextless" (e: x509.Error) -> Error {
	#partial switch e {
	case .Expired, .Not_Yet_Valid:
		return Protocol_Error.Certificate_Expired
	case .Unknown_Authority:
		return Protocol_Error.Unknown_Ca
	case:
		return Protocol_Error.Bad_Certificate
	}
}

parse_certificate :: proc(
	msg: []byte,
	host: string,
	store: ^cert_store.Store,
	allocator: runtime.Allocator,
) -> (Cert_Result, Error) {
	res: Cert_Result
	{
		made, merr := make([dynamic]^x509.Certificate, 0, allocator)
		if merr != nil {
			return {}, merr
		}
		res.intermediates = made
	}
	{
		made, merr := make([dynamic][]byte, 0, allocator)
		if merr != nil {
			delete(res.intermediates)
			return {}, merr
		}
		res.inter_ders = made
	}
	c := cursor{data = msg[4:]}
	total, ok := cur_u24(&c)
	if !ok || total != cur_left(&c) {
		free_cert_result(&res, allocator)
		return {}, Protocol_Error.Decode_Error
	}
	n := 0
	for cur_left(&c) > 0 {
		clen, cok := cur_u24(&c)
		if !cok {
			free_cert_result(&res, allocator)
			return {}, Protocol_Error.Decode_Error
		}
		der, dok := cur_bytes(&c, clen)
		if !dok || clen == 0 {
			free_cert_result(&res, allocator)
			return {}, Protocol_Error.Decode_Error
		}
		cloned, cerr := bytes.clone_safe(der, allocator)
		if cerr != nil {
			free_cert_result(&res, allocator)
			return {}, cerr
		}
		if n == 0 {
			res.leaf_der = cloned
			cert, perr2 := x509.parse(cloned, allocator)
			res.leaf = cert
			if perr2 != nil {
				free_cert_result(&res, allocator)
				return {}, Protocol_Error.Bad_Certificate
			}
		} else {
			cert_ptr, nerr := new(x509.Certificate, allocator)
			if nerr != nil {
				delete(cloned, allocator)
				free_cert_result(&res, allocator)
				return {}, nerr
			}
			cert, perr := x509.parse(cloned, allocator)
			if perr != nil {
				free(cert_ptr, allocator)
				delete(cloned, allocator)
				free_cert_result(&res, allocator)
				return {}, Protocol_Error.Bad_Certificate
			}
			cert_ptr^ = cert
			append(&res.intermediates, cert_ptr)
			append(&res.inter_ders, cloned)
		}
		n += 1
		if n > 32 {
			free_cert_result(&res, allocator)
			return {}, Protocol_Error.Decode_Error
		}
	}
	if n == 0 || cur_left(&c) != 0 {
		free_cert_result(&res, allocator)
		return {}, Protocol_Error.Decode_Error
	}
	cerr := cert_store.verify(store, &res.leaf, res.intermediates[:], host, time.now(), allocator)
	if cerr != nil {
		mapped := map_cert_error(cerr)
		free_cert_result(&res, allocator)
		return {}, mapped
	}
	return res, nil
}

verify_server_key_exchange :: proc(
	msg: []byte,
	info: Suite_Info,
	leaf: ^x509.Certificate,
	client_random, server_random: []byte,
) -> (group: u16, pubkey: []byte, err: Error) {
	c := cursor{data = msg[4:]}
	curve_type, ok1 := cur_u8(&c)
	group16, ok2 := cur_u16(&c)
	plen8, ok3 := cur_u8(&c)
	plen := int(plen8)
	if !ok1 || !ok2 || !ok3 || (curve_type != 3 && curve_type != 1) {
		return 0, nil, Protocol_Error.Decode_Error
	}
	if group16 != GROUP_X25519 && group16 != GROUP_SECP256R1 {
		return 0, nil, Protocol_Error.Handshake_Failure
	}
	want_len := group16 == GROUP_X25519 ? 32 : 65
	if int(plen) != want_len {
		return 0, nil, Protocol_Error.Decode_Error
	}
	pub, dok := cur_bytes(&c, int(plen))
	if !dok {
		return 0, nil, Protocol_Error.Decode_Error
	}
	params_end := c.pos
	sig_alg, sok := cur_u16(&c)
	sig_len, slok := cur_u16(&c)
	if !sok || !slok {
		return group16, pub, Protocol_Error.Decode_Error
	}
	sig, dok2 := cur_bytes(&c, int(sig_len))
	if !dok2 || cur_left(&c) != 0 || len(sig) == 0 {
		return group16, pub, Protocol_Error.Decode_Error
	}
	signed: [256]byte
	copy(signed[:32], client_random)
	copy(signed[32:64], server_random)
	copy(signed[64:], (msg[4:])[0:params_end])
	signed_data := signed[:64 + params_end]
	sig_err := verify_ske_signature(sig_alg, sig, signed_data, info, leaf)
	if sig_err != nil {
		return group16, pub, sig_err
	}
	return group16, pub, nil
}

verify_ske_signature :: proc(
	sig_alg: u16,
	sig: []byte,
	signed: []byte,
	info: Suite_Info,
	leaf: ^x509.Certificate,
) -> Error {
	hash_algo, is_ecdsa, is_pss, known := sig_alg_info(sig_alg)
	if !known {
		return Protocol_Error.Decrypt_Error
	}
	if is_ecdsa != info.is_ecdsa {
		return Protocol_Error.Decrypt_Error
	}
	if info.is_ecdsa {
		curve: ecdsa.Curve
		#partial switch leaf.public_key_algorithm {
		case .ECDSA_P256:
			if sig_alg != 0x0403 {
				return Protocol_Error.Decrypt_Error
			}
			curve = .SECP256R1
		case .ECDSA_P384:
			if sig_alg != 0x0503 {
				return Protocol_Error.Decrypt_Error
			}
			curve = .SECP384R1
		case:
			return Protocol_Error.Unsupported_Certificate
		}
		pk: ecdsa.Public_Key
		if !ecdsa.public_key_set_bytes(&pk, curve, leaf.ec_point) {
			return Protocol_Error.Bad_Certificate
		}
		if !ecdsa.verify_asn1(&pk, hash_algo, signed, sig) {
			return Protocol_Error.Decrypt_Error
		}
		return nil
	}
	if leaf.public_key_algorithm != .RSA {
		return Protocol_Error.Unsupported_Certificate
	}
	pk: rsa.Public_Key
	if !rsa.public_key_set_bytes(&pk, leaf.rsa_n, leaf.rsa_e) {
		return Protocol_Error.Bad_Certificate
	}
	if is_pss {
		if !rsa.verify_pss(&pk, hash_algo, hash.DIGEST_SIZES[hash_algo], signed, sig) {
			return Protocol_Error.Decrypt_Error
		}
	} else {
		if !rsa.verify_pkcs1(&pk, hash_algo, signed, sig) {
			return Protocol_Error.Decrypt_Error
		}
	}
	return nil
}

sig_alg_info :: proc "contextless" (sig_alg: u16) -> (algo: hash.Algorithm, is_ecdsa, is_pss, known: bool) {
	switch sig_alg {
	case 0x0403:
		return .SHA256, true, false, true
	case 0x0503:
		return .SHA384, true, false, true
	case 0x0401:
		return .SHA256, false, false, true
	case 0x0501:
		return .SHA384, false, false, true
	case 0x0601:
		return .SHA512, false, false, true
	case 0x0804:
		return .SHA256, false, true, true
	case 0x0805:
		return .SHA384, false, true, true
	case 0x0806:
		return .SHA512, false, true, true
	}
	return .Invalid, false, false, false
}

check_certificate_request :: proc(msg: []byte) -> bool {
	c := cursor{data = msg[4:]}
	tlen, ok1 := cur_u8(&c)
	if !ok1 {
		return false
	}
	if _, ok := cur_bytes(&c, int(tlen)); !ok {
		return false
	}
	slen, ok2 := cur_u16(&c)
	if !ok2 {
		return false
	}
	if _, ok := cur_bytes(&c, int(slen)); !ok {
		return false
	}
	clen, ok3 := cur_u16(&c)
	if !ok3 {
		return false
	}
	if _, ok := cur_bytes(&c, int(clen)); !ok {
		return false
	}
	return cur_left(&c) == 0
}

transcript_hash_now :: proc(ctx: ^hash.Context, out: []byte) {
	clone_ctx: hash.Context
	hash.clone(&clone_ctx, ctx)
	hash.final(&clone_ctx, out[:hash.digest_size(ctx)])
}





