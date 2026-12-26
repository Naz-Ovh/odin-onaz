package onaz_tls

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/ecdh"
import "core:crypto/hash"

content_change_cipher_spec :: u8(20)
content_alert :: u8(21)
content_handshake :: u8(22)
content_application_data :: u8(23)

alert_level_warning :: u8(1)
alert_level_fatal :: u8(2)
alert_close_notify :: u8(0)
alert_unexpected_message :: u8(10)
alert_bad_record_mac :: u8(20)
alert_record_overflow :: u8(22)
alert_handshake_failure :: u8(40)
alert_bad_certificate :: u8(42)
alert_illegal_parameter :: u8(47)
alert_decode_error :: u8(50)
alert_decrypt_error :: u8(51)
alert_protocol_version :: u8(70)
alert_internal_error :: u8(80)

// record_init_keys derives key and iv from secret and installs one AEAD direction.
record_init_keys :: proc(c: ^Client, tx: bool, secret: []u8) -> Error {
	hash_len := hash.DIGEST_SIZES[c.hash_algo]
	if len(secret) != hash_len {
		return .Invalid_Argument
	}
	key: [32]u8 = {}
	defer crypto.zero_explicit(&key, size_of(key))
	iv: [AEAD_IV_LEN]u8 = {}
	defer crypto.zero_explicit(&iv, size_of(iv))
	key_len := aead.KEY_SIZES[c.aead_algo]
	if key_len <= 0 || key_len > len(key) {
		return .Invalid_Argument
	}
	if err := key_schedule_derive_keys(c.hash_algo, c.aead_algo, secret, key[:key_len], iv[:]); err != .None {
		return err
	}
	if tx {
		aead.reset(&c.tx_aead)
		aead.init(&c.tx_aead, c.aead_algo, key[:key_len])
		c.tx_iv = iv
		c.tx_seq = 0
		c.tx_keys_valid = true
	} else {
		aead.reset(&c.rx_aead)
		aead.init(&c.rx_aead, c.aead_algo, key[:key_len])
		c.rx_iv = iv
		c.rx_seq = 0
		c.rx_keys_valid = true
	}
	return .None
}

// record_nonce computes iv XOR seq for a TLS 1.3 AEAD nonce.
record_nonce :: proc(iv: ^[AEAD_IV_LEN]u8, seq: u64, out: ^[AEAD_IV_LEN]u8) {
	out^ = iv^
	for i in 0 ..< 8 {
		out[AEAD_IV_LEN - 8 + i] ~= u8(seq >> uint((7 - i) * 8))
	}
}

// record_plain_header fills a 5-byte TLSPlaintext/TLSCiphertext header.
record_plain_header :: proc(dst: []u8, typ: u8, version: u16, payload_len: int) -> Error {
	if len(dst) < RECORD_HEADER_LEN || payload_len < 0 || payload_len > 0xffff {
		return .Output_Too_Small
	}
	dst[0] = typ
	put_u16(dst[1:3], version)
	put_u16(dst[3:5], u16(payload_len))
	return .None
}

// record_write_plain writes one unencrypted record into dst.
record_write_plain :: proc(dst: []u8, typ: u8, version: u16, payload: []u8) -> (written: int, err: Error) {
	if len(payload) > MAX_PLAINTEXT_LEN {
		return 0, .Record_Overflow
	}
	need := RECORD_HEADER_LEN + len(payload)
	if len(dst) < need {
		return 0, .Output_Too_Small
	}
	if herr := record_plain_header(dst, typ, version, len(payload)); herr != .None {
		return 0, herr
	}
	copy(dst[RECORD_HEADER_LEN:need], payload)
	return need, .None
}

// record_encrypt_inner seals content_type and plaintext into one TLSCiphertext record.
record_encrypt_inner :: proc(c: ^Client, dst: []u8, typ: u8, plaintext: []u8) -> (written: int, err: Error) {
	if !c.tx_keys_valid {
		return 0, .Invalid_State
	}
	if len(plaintext) > MAX_PLAINTEXT_LEN {
		return 0, .Record_Overflow
	}
	inner_len := len(plaintext) + 1
	payload_len := inner_len + AEAD_TAG_LEN
	need := RECORD_HEADER_LEN + payload_len
	if len(dst) < need {
		return 0, .Output_Too_Small
	}
	if c.tx_seq == max(u64) {
		return 0, .Record_Overflow
	}
	if herr := record_plain_header(dst, content_application_data, TLS12_VERSION, payload_len); herr != .None {
		return 0, herr
	}
	inner := dst[RECORD_HEADER_LEN:RECORD_HEADER_LEN + inner_len]
	copy(inner[:len(plaintext)], plaintext)
	inner[len(plaintext)] = typ
	tag := dst[RECORD_HEADER_LEN + inner_len:need]
	nonce: [AEAD_IV_LEN]u8 = ---
	record_nonce(&c.tx_iv, c.tx_seq, &nonce)
	aead.seal_ctx(&c.tx_aead, inner, tag, nonce[:], dst[:RECORD_HEADER_LEN], inner)
	c.tx_seq += 1
	return need, .None
}

// record_decrypt_record authenticates and decrypts one record in place in recv.
record_decrypt_record :: proc(c: ^Client, rec: []u8) -> (typ: u8, data: []u8, err: Error) {
	if !c.rx_keys_valid {
		return 0, nil, .Invalid_State
	}
	if len(rec) < RECORD_HEADER_LEN || len(rec) > MAX_CIPHERTEXT_RECORD {
		return 0, nil, .Bad_Record
	}
	if rec[0] != content_application_data {
		return 0, nil, .Bad_Record
	}
	header_len := int(get_u16(rec[3:5]))
	payload := rec[RECORD_HEADER_LEN:]
	if header_len != len(payload) {
		return 0, nil, .Bad_Record
	}
	if len(payload) < AEAD_TAG_LEN + 1 {
		return 0, nil, .Bad_Record
	}
	if c.rx_seq == max(u64) {
		return 0, nil, .Record_Overflow
	}
	ct_len := len(payload) - AEAD_TAG_LEN
	ct := payload[:ct_len]
	tag := payload[ct_len:]
	nonce: [AEAD_IV_LEN]u8 = ---
	record_nonce(&c.rx_iv, c.rx_seq, &nonce)
	if !aead.open_ctx(&c.rx_aead, ct, nonce[:], rec[:RECORD_HEADER_LEN], ct, tag) {
		return 0, nil, .Bad_MAC
	}
	c.rx_seq += 1
	plain_len := ct_len
	for plain_len > 0 && ct[plain_len - 1] == 0 {
		plain_len -= 1
	}
	if plain_len == 0 {
		return 0, nil, .Bad_Record
	}
	typ = ct[plain_len - 1]
	data = ct[:plain_len - 1]
	switch typ {
	case content_alert, content_handshake:
		if len(data) == 0 {
			return 0, nil, .Protocol_Violation
		}
	case content_application_data:
	case content_change_cipher_spec:
		return 0, nil, .Bad_Record
	case:
		return 0, nil, .Bad_Record
	}
	return typ, data, .None
}

// record_send_alert writes an alert record, encrypted once keys are active.
record_send_alert :: proc(c: ^Client, dst: []u8, level: u8, desc: u8) -> (written: int, err: Error) {
	body: [2]u8 = {level, desc}
	if c.tx_keys_valid {
		return record_encrypt_inner(c, dst, content_alert, body[:])
	}
	return record_write_plain(dst, content_alert, TLS12_VERSION, body[:])
}

// record_write_ccs writes a dummy ChangeCipherSpec record for compatibility.
record_write_ccs :: proc(dst: []u8) -> (written: int, err: Error) {
	body: [1]u8 = {0x01}
	return record_write_plain(dst, content_change_cipher_spec, TLS12_VERSION, body[:])
}

// error_alert_desc maps a local TLS error to the alert description to send.
error_alert_desc :: proc(err: Error) -> u8 {
	switch err {
	case .Bad_Record, .Bad_MAC:
		return alert_bad_record_mac
	case .Record_Overflow:
		return alert_record_overflow
	case .Unsupported_Version:
		return alert_protocol_version
	case .Unsupported_Cipher, .Unsupported_Group:
		return alert_illegal_parameter
	case .Unsupported_Signature, .Certificate_Verify_Failed:
		return alert_decrypt_error
	case .Handshake_Failed:
		return alert_handshake_failure
	case .Protocol_Violation:
		return alert_unexpected_message
	case .Output_Too_Small:
		return alert_internal_error
	case .None, .Need_More_Data, .Invalid_State, .Alert_Received, .Close_Notify, .Invalid_Argument:
		return alert_internal_error
	}
	return alert_internal_error
}

// append_handshake_data appends reassembly bytes to hs_buf with bounds checks.
append_handshake_data :: proc(c: ^Client, data: []u8) -> Error {
	if len(data) > len(c.hs_buf) - c.hs_len {
		return .Record_Overflow
	}
	copy(c.hs_buf[c.hs_len:], data)
	c.hs_len += len(data)
	return .None
}

// drain_handshake processes complete handshake messages in hs_buf.
drain_handshake :: proc(c: ^Client, fs: ^Feed_State) -> Error {
	for c.hs_len >= 4 {
		msg_len := (int(c.hs_buf[1]) << 16) | (int(c.hs_buf[2]) << 8) | int(c.hs_buf[3])
		if msg_len > len(c.hs_buf) - 4 {
			return .Record_Overflow
		}
		total := 4 + msg_len
		if c.hs_len < total {
			break
		}
		msg := c.hs_buf[:total]
		if err := handshake_process_message(c, msg, fs); err != .None {
			return err
		}
		rem := c.hs_len - total
		if rem > 0 {
			copy(c.hs_buf[:rem], c.hs_buf[total:c.hs_len])
		}
		c.hs_len = rem
		if fs.stopped {
			return .None
		}
	}
	return .None
}

// handle_peer_alert turns a received alert into an event and error.
handle_peer_alert :: proc(c: ^Client, body: []u8, fs: ^Feed_State) -> Error {
	if len(body) != 2 || (body[0] != alert_level_warning && body[0] != alert_level_fatal) {
		return .Protocol_Violation
	}
	level := body[0]
	desc := body[1]
	if desc == alert_close_notify {
		c.state = .Closed
		fs.event = Event{kind = .Close_Notify, alert_level = level, alert_desc = desc}
		fs.stopped = true
		fs.result_err = .Close_Notify
		return .None
	}
	c.state = .Failed
	fs.event = Event{kind = .Alert, alert_level = level, alert_desc = desc}
	fs.stopped = true
	fs.result_err = .Alert_Received
	return .None
}

// process_record handles one complete TLS record from recv_buf.
process_record :: proc(c: ^Client, rec: []u8, fs: ^Feed_State) -> Error {
	if len(rec) < RECORD_HEADER_LEN {
		return .Bad_Record
	}
	typ := rec[0]
	payload_len := int(get_u16(rec[3:5]))
	payload := rec[RECORD_HEADER_LEN:]
	if typ == content_change_cipher_spec {
		if payload_len != 1 || payload[0] != 0x01 {
			return .Protocol_Violation
		}
		return .None
	}
	if payload_len > MAX_CIPHERTEXT_RECORD - RECORD_HEADER_LEN {
		return .Record_Overflow
	}
	if !c.rx_keys_valid {
		if payload_len > MAX_PLAINTEXT_LEN {
			return .Record_Overflow
		}
		switch typ {
		case content_handshake:
			if c.state != .Wait_Server_Hello {
				return .Protocol_Violation
			}
			saved_hs_len := c.hs_len
			if err := append_handshake_data(c, payload); err != .None {
				c.hs_len = saved_hs_len
				return err
			}
			if err := drain_handshake(c, fs); err != .None {
				c.hs_len = saved_hs_len
				return err
			}
			if c.state != .Wait_Server_Hello && c.hs_len != 0 {
				return .Protocol_Violation
			}
			return .None
		case content_alert:
			if payload_len != 2 {
				return .Protocol_Violation
			}
			return handle_peer_alert(c, payload, fs)
		case content_application_data:
			return .Protocol_Violation
		case:
			return .Bad_Record
		}
	}
	if typ != content_application_data {
		return .Protocol_Violation
	}
	inner_type, data, derr := record_decrypt_record(c, rec)
	if derr != .None {
		return derr
	}
	switch inner_type {
	case content_handshake:
		if err := append_handshake_data(c, data); err != .None {
			return err
		}
		return drain_handshake(c, fs)
	case content_alert:
		if len(data) != 2 {
			return .Protocol_Violation
		}
		return handle_peer_alert(c, data, fs)
	case content_application_data:
		if c.state != .Connected {
			return .Protocol_Violation
		}
		fs.event = Event{kind = .Application_Data, data = data}
		fs.stopped = true
		fs.result_err = .None
		return .None
	case:
		return .Bad_Record
	}
}

// feed_fail marks the connection failed and writes a best-effort alert.
feed_fail :: proc(c: ^Client, send_buf: []u8, err: Error) -> (written: int, event: Event, out_err: Error) {
	c.state = .Failed
	hybrid_clear_client(c)
	ecdh.private_key_clear(&c.x25519_priv)
	ecdh.private_key_clear(&c.p256_priv)
	c.has_x25519 = false
	c.has_p256 = false
	desc := error_alert_desc(err)
	level := alert_level_fatal
	n, aerr := record_send_alert(c, send_buf, level, desc)
	if aerr != .None {
		n = 0
	}
	return n, Event{kind = .Alert, alert_level = level, alert_desc = desc}, err
}

// feed_impl is the sans-I/O record and handshake pump.
feed_impl :: proc(c: ^Client, recv_buf: []u8, send_buf: []u8) -> (consumed: int, send_written: int, event: Event, err: Error) {
	switch c.state {
	case .Init, .Failed, .Closed:
		return 0, 0, {}, .Invalid_State
	case .Wait_Server_Hello, .Wait_Encrypted_Extensions, .Wait_Cert_Or_Finished,
	     .Wait_Cert_Verify, .Wait_Finished, .Connected, .Closing:
	}
	if c.state == .Wait_Finished && len(send_buf) < FEED_SEND_MIN {
		return 0, 0, {}, .Output_Too_Small
	}
	if c.hs_len >= 4 {
		fs := Feed_State{send_buf = send_buf}
		if derr := drain_handshake(c, &fs); derr != .None {
			if derr == .Output_Too_Small {
				return 0, 0, {}, derr
			}
			w, ev, ferr := feed_fail(c, send_buf, derr)
			return 0, w, ev, ferr
		}
		if fs.stopped {
			return 0, fs.out_pos, fs.event, fs.result_err
		}
	}
	pos := 0
	recv_len := len(recv_buf)
	for {
		if recv_len - pos < RECORD_HEADER_LEN {
			break
		}
		payload_len := int(get_u16(recv_buf[pos + 3:pos + 5]))
		if payload_len > MAX_CIPHERTEXT_RECORD - RECORD_HEADER_LEN {
			w, ev, ferr := feed_fail(c, send_buf, .Record_Overflow)
			return pos, w, ev, ferr
		}
		if !c.rx_keys_valid && recv_buf[pos] != content_change_cipher_spec && payload_len > MAX_PLAINTEXT_LEN {
			w, ev, ferr := feed_fail(c, send_buf, .Record_Overflow)
			return pos, w, ev, ferr
		}
		total := RECORD_HEADER_LEN + payload_len
		if recv_len - pos < total {
			break
		}
		fs := Feed_State{send_buf = send_buf}
		perr := process_record(c, recv_buf[pos:pos + total], &fs)
		if perr != .None {
			if perr == .Output_Too_Small {
				return 0, 0, {}, perr
			}
			w, ev, ferr := feed_fail(c, send_buf, perr)
			return pos + total, w, ev, ferr
		}
		pos += total
		if fs.stopped {
			return pos, fs.out_pos, fs.event, fs.result_err
		}
	}
	return pos, 0, {}, .Need_More_Data
}
