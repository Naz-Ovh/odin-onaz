package tls12

import "core:crypto/aead"
import "core:net"

put_u16be :: proc "contextless" (dst: []byte, v: u16) {
	dst[0] = byte(v >> 8)
	dst[1] = byte(v)
}

put_u64be :: proc "contextless" (dst: []byte, v: u64) {
	for i in 0 ..< 8 {
		dst[7 - i] = byte(v >> uint(i * 8))
	}
}

get_u16be :: proc "contextless" (src: []byte) -> u16 {
	return (u16(src[0]) << 8) | u16(src[1])
}

// build_aad is seq || type || version || plaintext_length (RFC 5246 6.2.3.3).
build_aad :: proc (aad: []byte, seq: u64, typ: byte, version: u16, plain_len: int) {
	ensure(len(aad) >= 13, "tls12: aad buffer")
	put_u64be(aad[:8], seq)
	aad[8] = typ
	put_u16be(aad[9:11], version)
	put_u16be(aad[11:13], u16(plain_len))
}

// record_nonce builds the 12-byte AEAD nonce.
record_nonce :: proc(st: ^State, sending: bool, explicit: []byte, seq: u64, out: []byte) {
	ensure(len(out) >= 12, "tls12: nonce buffer")
	iv := sending ? st.client_iv : st.server_iv
	if st.info.explicit_size == 8 {
		copy(out[:4], iv[:4])
		copy(out[4:12], explicit)
		return
	}
	// ChaCha20-Poly1305 (RFC 7905): IV xor left-padded sequence number.
	copy(out[:12], iv[:12])
	seq_buf: [8]byte
	put_u64be(seq_buf[:], seq)
	for i in 0 ..< 8 {
		out[4 + i] ~= seq_buf[i]
	}
}

write_all_tcp :: proc(fd: net.TCP_Socket, data: []byte) -> Error {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(fd, data[sent:])
		if err != nil {
			return err
		}
		if n <= 0 {
			return Protocol_Error.General_Error
		}
		sent += n
	}
	return nil
}

read_exact_tcp :: proc(fd: net.TCP_Socket, data: []byte) -> Error {
	got := 0
	for got < len(data) {
		n, err := net.recv_tcp(fd, data[got:])
		if err != nil {
			return err
		}
		if n <= 0 {
			return Protocol_Error.Unexpected_Message
		}
		got += n
	}
	return nil
}

// read_record_raw reads one record header and payload into buf (payload
// capacity must hold the wire length). Returns content type, version and
// payload slice referencing buf.
read_record_raw :: proc(
	fd: net.TCP_Socket,
	buf: []byte,
) -> (typ: byte, version: u16, payload: []byte, err: Error) {
	header: [5]byte
	if rerr := read_exact_tcp(fd, header[:]); rerr != nil {
		return 0, 0, nil, rerr
	}
	typ = header[0]
	version = get_u16be(header[1:3])
	length := int(get_u16be(header[3:5]))
	if length > MAX_CIPHERTEXT || length > len(buf) {
		if length > 0 {
			// Best effort alert is the caller's job; here just fail.
		}
		return typ, version, nil, Protocol_Error.Record_Overflow
	}
	if rerr := read_exact_tcp(fd, buf[:length]); rerr != nil {
		return typ, version, nil, rerr
	}
	return typ, version, buf[:length], nil
}

send_plain_record :: proc(fd: net.TCP_Socket, typ: byte, version: u16, payload: []byte) -> Error {
	header: [5]byte
	header[0] = typ
	put_u16be(header[1:3], version)
	put_u16be(header[3:5], u16(len(payload)))
	if err := write_all_tcp(fd, header[:]); err != nil {
		return err
	}
	if len(payload) > 0 {
		return write_all_tcp(fd, payload)
	}
	return nil
}

// encrypt_record seals plaintext into out (header + explicit + ct + tag)
// and returns the total wire length.
encrypt_record :: proc(
	st: ^State,
	typ: byte,
	plaintext: []byte,
	out: []byte,
) -> (int, Error) {
	if len(plaintext) > MAX_PLAINTEXT {
		return 0, Protocol_Error.Record_Overflow
	}
	explicit_size := st.info.explicit_size
	wire_len := 5 + explicit_size + len(plaintext) + TAG_SIZE
	if len(out) < wire_len {
		return 0, Protocol_Error.Record_Overflow
	}
	out[0] = typ
	put_u16be(out[1:3], VERSION_1_2)
	put_u16be(out[3:5], u16(explicit_size + len(plaintext) + TAG_SIZE))
	explicit: []byte
	if explicit_size == 8 {
		put_u64be(out[5:13], st.tx_seq)
		explicit = out[5:13]
	}
	nonce: [12]byte
	record_nonce(st, true, explicit, st.tx_seq, nonce[:])
	aad: [13]byte
	build_aad(aad[:], st.tx_seq, typ, VERSION_1_2, len(plaintext))
	ct_off := 5 + explicit_size
	body := out[ct_off:wire_len]
	tag := body[len(plaintext):]
	// seal_ctx needs dst and plaintext to alias exactly or not at all.
	aead.seal_ctx(&st.tx_ctx, body[:len(plaintext)], tag, nonce[:], aad[:], plaintext)
	st.tx_seq += 1
	return wire_len, nil
}

// decrypt_record opens payload (explicit + ct + tag) in place into out.
decrypt_record :: proc(
	st: ^State,
	typ: byte,
	version: u16,
	payload: []byte,
	out: []byte,
) -> (int, Error) {
	explicit_size := st.info.explicit_size
	if len(payload) < explicit_size + TAG_SIZE {
		return 0, Protocol_Error.Decode_Error
	}
	plain_len := len(payload) - explicit_size - TAG_SIZE
	if plain_len > MAX_PLAINTEXT || plain_len > len(out) {
		return 0, Protocol_Error.Record_Overflow
	}
	explicit: []byte
	if explicit_size == 8 {
		explicit = payload[:8]
	}
	nonce: [12]byte
	record_nonce(st, false, explicit, st.rx_seq, nonce[:])
	aad: [13]byte
	build_aad(aad[:], st.rx_seq, typ, version, plain_len)
	ct := payload[explicit_size:explicit_size + plain_len]
	tag := payload[len(payload) - TAG_SIZE:]
	if !aead.open_ctx(&st.rx_ctx, out[:plain_len], nonce[:], aad[:], ct, tag) {
		return 0, Protocol_Error.Bad_Record_Mac
	}
	st.rx_seq += 1
	return plain_len, nil
}

// send_alert_best sends a fatal alert, encrypted if keys are installed.
send_alert_best :: proc(sock: ^Socket, description: byte) {
	if !sock._state.fd_open {
		return
	}
	payload := [2]byte{2, description}
	if sock._state.handshaked || sock._state.encrypted_rx {
		buf: [64]byte
		n, err := encrypt_record(&sock._state, CONTENT_ALERT, payload[:], buf[:])
		if err == nil {
			_ = write_all_tcp(sock.fd, buf[:n])
		}
		return
	}
	_ = send_plain_record(sock.fd, CONTENT_ALERT, VERSION_1_2, payload[:])
}

alert_description_for :: proc "contextless" (err: Error) -> byte {
	if err == nil {
		return 80
	}
	#partial switch e in err {
	case Protocol_Error:
		#partial switch e {
		case .Bad_Certificate, .Unsupported_Certificate, .Certificate_Unknown:
			return 42
		case .Certificate_Expired:
			return 45
		case .Unknown_Ca:
			return 48
		case .Record_Overflow:
			return 22
		case .Decode_Error:
			return 50
		case .Decrypt_Error, .Bad_Record_Mac:
			return 51
		case .Protocol_Version:
			return 70
		case .Illegal_Parameter:
			return 47
		case .Handshake_Failure:
			return 40
		case .No_Renegotiation:
			return 100
		case .Unexpected_Message:
			return 10
		case:
			return 80
		}
	case General_Error:
		return 80
	}
	return 80
}

parse_alert :: proc(payload: []byte) -> Error {
	if len(payload) != 2 {
		return Protocol_Error.Decode_Error
	}
	// payload[0] is the level; warning close_notify (1) is the only
	// non-fatal alert a peer may use to end the stream.
	if payload[1] == 0 {
		return Protocol_Error.Close_Notify
	}
	switch payload[1] {
	case 10:
		return Protocol_Error.Unexpected_Message
	case 20:
		return Protocol_Error.Handshake_Failure
	case 40:
		return Protocol_Error.Handshake_Failure
	case 42:
		return Protocol_Error.Bad_Certificate
	case 43:
		return Protocol_Error.Unsupported_Certificate
	case 44:
		return Protocol_Error.Bad_Certificate
	case 45:
		return Protocol_Error.Certificate_Expired
	case 46:
		return Protocol_Error.Certificate_Unknown
	case 47:
		return Protocol_Error.Illegal_Parameter
	case 48:
		return Protocol_Error.Unknown_Ca
	case 50:
		return Protocol_Error.Decode_Error
	case 51:
		return Protocol_Error.Decrypt_Error
	case 70:
		return Protocol_Error.Protocol_Version
	case 71:
		return Protocol_Error.Insufficient_Security
	case 80:
		return Protocol_Error.Internal_Error
	case 86:
		return Protocol_Error.Insufficient_Security
	case 90:
		return Protocol_Error.General_Error
	case 100:
		return Protocol_Error.No_Renegotiation
	case 109:
		return Protocol_Error.Missing_Extension
	case 112:
		return Protocol_Error.General_Error
	case 113:
		return Protocol_Error.Bad_Certificate
	case 114:
		return Protocol_Error.Handshake_Failure
	case 116:
		return Protocol_Error.Certificate_Unknown
	case 110:
		return Protocol_Error.Unsupported_Extension
	}
	return Protocol_Error.General_Error
}

// send transmits data over an established connection, returning bytes
// sent. Partial sends are possible only on error.
@(require_results)
send :: proc(socket: ^Socket, buf: []byte) -> (n: int, err: Error) {
	if socket == nil || !socket._state.handshaked {
		return 0, Protocol_Error.General_Error
	}
	if socket._state.err != nil {
		return 0, socket._state.err
	}
	sent := 0
	for sent < len(buf) {
		chunk := min(MAX_PLAINTEXT, len(buf) - sent)
		wire: [MAX_CIPHERTEXT + 5]byte
		wlen, eerr := encrypt_record(&socket._state, CONTENT_APPLICATION_DATA, buf[sent:sent + chunk], wire[:])
		if eerr != nil {
			socket._state.err = eerr
			return sent, eerr
		}
		if werr := write_all_tcp(socket.fd, wire[:wlen]); werr != nil {
			socket._state.err = werr
			return sent, werr
		}
		sent += chunk
	}
	return sent, nil
}

// recv reads decrypted application data into buf.
@(require_results)
recv :: proc(socket: ^Socket, buf: []byte) -> (n: int, err: Error) {
	if socket == nil || !socket._state.handshaked {
		return 0, Protocol_Error.General_Error
	}
	if socket._state.err != nil && socket._state.rx_pos >= socket._state.rx_len {
		return 0, socket._state.err
	}
	if len(buf) == 0 {
		return 0, nil
	}
	for socket._state.rx_pos >= socket._state.rx_len {
		rerr := fill_one_app_record(socket)
		if rerr != nil {
			socket._state.err = rerr
			return 0, rerr
		}
		if socket._state.rx_len == 0 {
			continue
		}
	}
	want := min(len(buf), socket._state.rx_len - socket._state.rx_pos)
	copy(buf, socket._state.rx_buf[socket._state.rx_pos:socket._state.rx_pos + want])
	socket._state.rx_pos += want
	return want, nil
}

fill_one_app_record :: proc(socket: ^Socket) -> Error {
	st := &socket._state
	wire: [MAX_CIPHERTEXT]byte
	typ, version, payload, rerr := read_record_raw(socket.fd, wire[:])
	if rerr != nil {
		return rerr
	}
	if version != VERSION_1_2 && version != VERSION_1_0 && version != VERSION_1_1 {
		send_alert_best(socket, 70)
		return Protocol_Error.Protocol_Version
	}
	plain_len, derr := decrypt_record(st, typ, version, payload, st.rx_buf[:])
	if derr != nil {
		send_alert_best(socket, alert_description_for(derr))
		return derr
	}
	st.rx_len = plain_len
	st.rx_pos = 0
	st.rx_type = typ
	switch typ {
	case CONTENT_APPLICATION_DATA:
		return nil
	case CONTENT_ALERT:
		if plain_len == 2 && st.rx_buf[1] == 0 {
			st.rx_len = 0
			return Protocol_Error.Close_Notify
		}
		st.rx_len = 0
		return parse_alert(st.rx_buf[:plain_len])
	case CONTENT_HANDSHAKE:
		// Post-handshake messages (including renegotiation requests)
		// are refused.
		send_alert_best(socket, 100)
		return Protocol_Error.No_Renegotiation
	case:
		send_alert_best(socket, 10)
		return Protocol_Error.Unexpected_Message
	}
}

// close sends close_notify when handshaked, closes the TCP socket and
// wipes key material. It is idempotent; the zero Socket is closed.
close :: proc(socket: ^Socket) {
	if socket == nil {
		return
	}
	st := &socket._state
	if st.handshaked && st.fd_open {
		payload := [2]byte{1, 0}
		buf: [64]byte
		n, err := encrypt_record(st, CONTENT_ALERT, payload[:], buf[:])
		if err == nil {
			_ = write_all_tcp(socket.fd, buf[:n])
		}
	}
	if st.fd_open {
		net.close(socket.fd)
	}
	if len(socket.negotiated_alpn) > 0 && st.allocator.procedure != nil {
		delete(socket.negotiated_alpn, st.allocator)
	}
	clear_secrets(st)
	alloc := st.allocator
	socket^ = Socket{}
	socket._state.allocator = alloc
}