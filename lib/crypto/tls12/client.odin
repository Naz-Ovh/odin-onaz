package tls12

import "base:runtime"
import "core:crypto"
import "core:crypto/cert_store"
import "core:crypto/ecdh"
import "core:crypto/hash"
import "core:net"
import "core:time"

// client_handshake performs a TLS 1.2 handshake over an already
// connected blocking TCP socket, without session resumption.
// host_name is used for SNI (omitted for IP literals) and certificate
// verification. A nil store verifies against the operating system
// roots via core:crypto/cert_store. ALPN offers only http/1.1. On
// error the TCP socket is NOT closed; the caller closes it (or calls
// close) and zeroes the Socket. On success, close(socket) must be
// called.
@(require_results)
client_handshake :: proc(
	socket: ^Socket,
	tcp: net.TCP_Socket,
	host_name: string,
	store: ^cert_store.Store = nil,
	allocator: runtime.Allocator = context.allocator,
) -> Error {
	return client_handshake_with_cache(socket, tcp, host_name, 0, store, nil, allocator)
}

// client_handshake_with_cache is client_handshake with client-side
// session resumption. port is the TCP destination port and, with
// host_name, keys the session cache: a cached session is only ever
// offered to the same host name and port. A nil cache behaves exactly
// like client_handshake (no ticket extension, no session ID offered,
// no NewSessionTicket read). With a cache, the cached ticket (else
// session ID) is offered, an abbreviated handshake is completed when
// the server accepts it, and a full handshake's NewSessionTicket and
// session ID are stored. A server that declines resumption falls
// back to a full handshake on the same connection; a failed Finished
// check never falls back.
@(require_results)
client_handshake_with_cache :: proc(
	socket: ^Socket,
	tcp: net.TCP_Socket,
	host_name: string,
	port: int,
	store: ^cert_store.Store = nil,
	cache: ^Session_Cache = nil,
	allocator: runtime.Allocator = context.allocator,
) -> Error {
	if socket == nil {
		return General_Error.Bad_State
	}
	if len(host_name) == 0 || len(host_name) > 253 {
		return General_Error.Invalid_Hostname
	}
	socket^ = Socket{}
	st := &socket._state
	st.allocator = allocator
	socket.fd = tcp
	st.fd_open = true
	if err := net.set_blocking(tcp, true); err != nil {
		return Protocol_Error.General_Error
	}
	err := do_client_handshake(socket, host_name, port, store, cache, allocator)
	if err != nil {
		st.err = err
		send_alert_best(socket, alert_description_for(err))
		clear_secrets(st)
		// Keep fd_open so close() still owns the TCP close.
		return err
	}
	st.handshaked = true
	return nil
}

do_client_handshake :: proc(
	socket: ^Socket,
	host_name: string,
	port: int,
	store: ^cert_store.Store,
	cache: ^Session_Cache,
	allocator: runtime.Allocator,
) -> Error {
	st := &socket._state
	is_ip := net.parse_address(host_name) != nil
	now_unix := time.time_to_unix(time.now())

	candidate: Session_Candidate
	have_candidate := cache != nil && session_cache_lookup(cache, host_name, port, now_unix, &candidate)
	defer crypto.zero_explicit(&candidate, size_of(candidate))

	client_random: [32]byte
	crypto.rand_bytes(client_random[:])

	ch_msg: [dynamic]byte
	defer delete(ch_msg)
	{
		made, merr := make([dynamic]byte, 0, 1024, allocator)
		if merr != nil {
			return merr
		}
		ch_msg = made
	}
	sid_offer: []byte
	ticket_offer: []byte
	rand_sid: [32]byte
	if have_candidate {
		sid_offer = candidate.session_id[:candidate.session_id_len]
		ticket_offer = candidate.ticket[:candidate.ticket_len]
		if candidate.session_id_len == 0 && candidate.ticket_len > 0 {
			// Presenting a ticket with an empty session ID is declined
			// by some servers (OpenSSL); send a random session ID as
			// browsers and Go do. It is echoed in the ServerHello on
			// resumption and stored by finish_resumed.
			crypto.rand_bytes(rand_sid[:])
			sid_offer = rand_sid[:]
		}
	}
	build_client_hello(allocator, host_name, is_ip, client_random[:], sid_offer, ticket_offer, cache != nil, &ch_msg) or_return
	if err := send_plain_record(socket.fd, CONTENT_HANDSHAKE, VERSION_1_0, ch_msg[:]); err != nil {
		return err
	}

	reader: hs_reader
	hs_reader_init(&reader, socket, allocator) or_return
	defer hs_reader_destroy(&reader)

	// ServerHello.
	sh_msg, sherr := hs_next_msg(&reader)
	if sherr != nil {
		return sherr
	}
	if len(sh_msg) < 4 || sh_msg[0] != HS_SERVER_HELLO {
		return Protocol_Error.Unexpected_Message
	}
	sh_info, serr := parse_server_hello(sh_msg)
	if serr != nil {
		return serr
	}
	socket.cipher_suite = sh_info.suite
	st.info = sh_info.info
	algo := sh_info.info.hash_algo
	transcript: hash.Context
	hash.init(&transcript, algo)
	hash.update(&transcript, ch_msg[:])
	hash.update(&transcript, sh_msg)
	hs_consume(&reader, sh_msg)

	new_ticket_made, tmerr := make([dynamic]byte, 0, 256, allocator)
	if tmerr != nil {
		return tmerr
	}
	new_ticket := new_ticket_made
	defer {
		if len(new_ticket) > 0 {
			session_zero_bytes(new_ticket[:])
		}
		delete(new_ticket)
	}
	new_hint: u32
	have_new_ticket := false

	if have_candidate {
		done, rerr := try_resume(socket, &reader, &transcript, &sh_info, &candidate, client_random[:], now_unix, host_name, port, cache, &new_ticket, &new_hint, &have_new_ticket, allocator)
		if rerr != nil {
			return rerr
		}
		if done {
			return nil
		}
	}

	return complete_full_handshake(socket, &reader, &transcript, &sh_info, client_random[:], host_name, port, store, cache, now_unix, &new_ticket, &new_hint, &have_new_ticket, allocator)
}

// complete_full_handshake runs the full handshake after the
// ServerHello: server flight, ECDH, client flight, Finished
// exchange, and session storage when a cache is present.
complete_full_handshake :: proc(
	socket: ^Socket,
	reader: ^hs_reader,
	transcript: ^hash.Context,
	sh_info: ^Server_Hello_Info,
	client_random: []byte,
	host_name: string,
	port: int,
	store: ^cert_store.Store,
	cache: ^Session_Cache,
	now_unix: i64,
	new_ticket: ^[dynamic]byte,
	new_hint: ^u32,
	have_new_ticket: ^bool,
	allocator: runtime.Allocator,
) -> Error {
	st := &socket._state
	algo := sh_info.info.hash_algo
	// Ephemeral keys (full handshake only).
	var_x: ecdh.Private_Key
	var_p: ecdh.Private_Key
	defer ecdh.private_key_clear(&var_x)
	defer ecdh.private_key_clear(&var_p)
	if !ecdh.private_key_generate(&var_x, .X25519) {
		return General_Error.Key_Generation_Failed
	}
	if !ecdh.private_key_generate(&var_p, .SECP256R1) {
		return General_Error.Key_Generation_Failed
	}

	ems_hash: [hash.MAX_DIGEST_SIZE]byte
	ems_slice: []byte

	cert_res, group, server_pub_copy, pub_len, want_client_cert, flight_err := read_server_flight(reader, transcript, sh_info.info, sh_info.random[:], client_random[:], host_name, store, allocator)
	if flight_err != nil {
		return flight_err
	}
	server_pub := server_pub_copy[:pub_len]
	defer free_cert_result(&cert_res, allocator)

	shared: [32]byte
	defer crypto.zero_explicit(&shared, size_of(shared))
	compute_shared_secret(&var_x, &var_p, group, server_pub, shared[:]) or_return

	// Client Certificate (empty) if requested, then ClientKeyExchange.
	send_client_key_exchange(socket, transcript, &var_x, &var_p, group, pub_len, want_client_cert, allocator) or_return

	if sh_info.got_ems {
		transcript_hash_now(transcript, ems_hash[:hash.DIGEST_SIZES[algo]])
		ems_slice = ems_hash[:hash.DIGEST_SIZES[algo]]
	}

	// Premaster -> master -> key block.
	master: [MASTER_SECRET_SIZE]byte
	defer crypto.zero_explicit(&master, size_of(master))
	derive_master_secret(algo, shared[:], client_random[:], sh_info.random[:], ems_slice, master[:])
	kb_buf: [160]byte
	kb := derive_key_block(algo, sh_info.info, master[:], client_random[:], sh_info.random[:], kb_buf[:])
	install_keys(st, kb)
	crypto.zero_explicit(&kb_buf, size_of(kb_buf))

	exchange_finished(socket, reader, transcript, master[:], algo, cache != nil, new_ticket, new_hint, have_new_ticket, allocator) or_return

	if cache != nil && (have_new_ticket^ || sh_info.session_id_len > 0) {
		expires: i64 = 0
		if have_new_ticket^ {
			expires = ticket_expiry_unix(new_hint^, now_unix)
		}
		// A store failure (allocation) must not fail a completed
		// handshake; the session simply is not resumable.
		_ = session_cache_store(cache, host_name, port, sh_info.suite, sh_info.got_ems, master[:], sh_info.session_id[:sh_info.session_id_len], new_ticket^[:], expires, allocator)
	}

	set_negotiated_alpn(socket, sh_info.got_alpn, allocator) or_return
	return nil
}




// read_server_flight reads Certificate, ServerKeyExchange,
// [CertificateRequest] and ServerHelloDone, updating transcript. On
// success cert_res is owned by the caller (free with
// free_cert_result). On error everything is freed internally.
read_server_flight :: proc(
	reader: ^hs_reader,
	transcript: ^hash.Context,
	info: Suite_Info,
	server_random: []byte,
	client_random: []byte,
	host_name: string,
	store: ^cert_store.Store,
	allocator: runtime.Allocator,
) -> (cert_res: Cert_Result, group: u16, pub_copy: [65]byte, pub_len: int, want_client_cert: bool, err: Error) {
	stage := 0 // 0 cert, 1 ske, 2 certreq-or-shd, 3 done
	have_cert := false
	for stage < 3 {
		msg, merr := hs_next_msg(reader)
		if merr != nil {
			if have_cert {
				free_cert_result(&cert_res, allocator)
			}
			return {}, 0, pub_copy, 0, false, merr
		}
		mtype := msg[0]
		switch stage {
		case 0:
			if mtype != HS_CERTIFICATE {
				free_cert_result(&cert_res, allocator)
				return {}, 0, pub_copy, 0, false, Protocol_Error.Unexpected_Message
			}
			cr, cerr := parse_certificate(msg, host_name, store, allocator)
			if cerr != nil {
				return {}, 0, pub_copy, 0, false, cerr
			}
			cert_res = cr
			have_cert = true
			stage = 1
		case 1:
			if mtype != HS_SERVER_KEY_EXCHANGE {
				free_cert_result(&cert_res, allocator)
				return {}, 0, pub_copy, 0, false, Protocol_Error.Unexpected_Message
			}
			g, pub, verr := verify_server_key_exchange(msg, info, &cert_res.leaf, client_random, server_random)
			if verr != nil {
				free_cert_result(&cert_res, allocator)
				return {}, 0, pub_copy, 0, false, verr
			}
			group = g
			copy(pub_copy[:], pub)
			pub_len = len(pub)
			stage = 2
		case 2:
			if mtype == HS_CERTIFICATE_REQUEST {
				if !check_certificate_request(msg) {
					free_cert_result(&cert_res, allocator)
					return {}, 0, pub_copy, 0, false, Protocol_Error.Decode_Error
				}
				want_client_cert = true
			} else if mtype == HS_SERVER_HELLO_DONE {
				if len(msg) != 4 {
					free_cert_result(&cert_res, allocator)
					return {}, 0, pub_copy, 0, false, Protocol_Error.Decode_Error
				}
				stage = 3
			} else {
				free_cert_result(&cert_res, allocator)
				return {}, 0, pub_copy, 0, false, Protocol_Error.Unexpected_Message
			}
		}
		hash.update(transcript, msg)
		hs_consume(reader, msg)
	}
	if !have_cert {
		free_cert_result(&cert_res, allocator)
		return {}, 0, pub_copy, 0, false, Protocol_Error.Unexpected_Message
	}
	return cert_res, group, pub_copy, pub_len, want_client_cert, nil
}

compute_shared_secret :: proc(
	var_x: ^ecdh.Private_Key,
	var_p: ^ecdh.Private_Key,
	group: u16,
	server_pub: []byte,
	shared: []byte,
) -> Error {
	pub_key: ecdh.Public_Key
	okc := false
	if group == GROUP_X25519 {
		okc = ecdh.public_key_set_bytes(&pub_key, .X25519, server_pub)
	} else {
		okc = ecdh.public_key_set_bytes(&pub_key, .SECP256R1, server_pub)
	}
	if !okc {
		return Protocol_Error.Handshake_Failure
	}
	priv := group == GROUP_X25519 ? var_x : var_p
	if !ecdh.ecdh(priv, &pub_key, shared) {
		return Protocol_Error.Handshake_Failure
	}
	zeroes: [32]byte
	if crypto.compare_constant_time(shared, zeroes[:]) == 1 {
		return Protocol_Error.Handshake_Failure
	}
	return nil
}

// send_client_key_exchange sends the empty client Certificate (only
// when the server asked for one) and the ECDHE ClientKeyExchange,
// updating transcript with both.
send_client_key_exchange :: proc(
	socket: ^Socket,
	transcript: ^hash.Context,
	var_x: ^ecdh.Private_Key,
	var_p: ^ecdh.Private_Key,
	group: u16,
	pub_len: int,
	want_client_cert: bool,
	allocator: runtime.Allocator,
) -> Error {
	if want_client_cert {
		empty_cert: [10]byte
		empty_cert[0] = HS_CERTIFICATE
		put_u24d2(empty_cert[1:4], 6)
		put_u24d2(empty_cert[4:7], 3)
		put_u24d2(empty_cert[7:10], 0)
		send_handshake_plain(socket, empty_cert[:]) or_return
		hash.update(transcript, empty_cert[:])
	}
	ckx, merr := make([dynamic]byte, 0, 80, allocator)
	if merr != nil {
		return merr
	}
	defer delete(ckx)
	append(&ckx, byte(HS_CLIENT_KEY_EXCHANGE))
	put_u24d(&ckx, 1 + pub_len)
	append(&ckx, byte(pub_len))
	if group == GROUP_X25519 {
		pub_buf: [32]byte
		ecdh.private_key_public_bytes(var_x, pub_buf[:])
		append(&ckx, ..pub_buf[:])
	} else {
		pub_buf: [65]byte
		ecdh.private_key_public_bytes(var_p, pub_buf[:])
		append(&ckx, ..pub_buf[:])
	}
	send_handshake_plain(socket, ckx[:]) or_return
	hash.update(transcript, ckx[:])
	return nil
}

// send_client_finished sends ChangeCipherSpec and the encrypted
// client Finished, updating transcript with the Finished message.
send_client_finished :: proc(
	socket: ^Socket,
	transcript: ^hash.Context,
	master: []byte,
	algo: hash.Algorithm,
) -> Error {
	ccs := [1]byte{1}
	send_plain_record(socket.fd, CONTENT_CHANGE_CIPHER_SPEC, VERSION_1_2, ccs[:]) or_return

	hash_len := hash.DIGEST_SIZES[algo]
	client_verify: [hash.MAX_DIGEST_SIZE]byte
	transcript_hash_now(transcript, client_verify[:hash_len])
	fin_body: [hash.MAX_DIGEST_SIZE]byte
	finished_verify_data(algo, master, "client finished", client_verify[:hash_len], fin_body[:FINISHED_VERIFY_SIZE])
	fin_msg: [4 + hash.MAX_DIGEST_SIZE]byte
	fin_msg[0] = HS_FINISHED
	put_u24d2(fin_msg[1:4], FINISHED_VERIFY_SIZE)
	copy(fin_msg[4:], fin_body[:FINISHED_VERIFY_SIZE])
	send_handshake_encrypted(socket, fin_msg[:4 + FINISHED_VERIFY_SIZE]) or_return
	hash.update(transcript, fin_msg[:4 + FINISHED_VERIFY_SIZE])
	crypto.zero_explicit(&client_verify, size_of(client_verify))
	crypto.zero_explicit(&fin_body, size_of(fin_body))
	return nil
}



// exchange_finished sends CCS + client Finished, then reads the
// server flight tail: an optional plaintext NewSessionTicket (added
// to the transcript before the server Finished is verified, per
// RFC 5246 section 7.4.9), the server CCS, and the encrypted server
// Finished. The transcript hash for the server Finished includes the
// client Finished and any NewSessionTicket.
exchange_finished :: proc(
	socket: ^Socket,
	reader: ^hs_reader,
	transcript: ^hash.Context,
	master: []byte,
	algo: hash.Algorithm,
	want_ticket: bool,
	ticket_out: ^[dynamic]byte,
	hint_out: ^u32,
	have_out: ^bool,
	allocator: runtime.Allocator,
) -> Error {
	st := &socket._state
	send_client_finished(socket, transcript, master, algo) or_return

	pending_made, perr := make([dynamic]byte, 0, 512, allocator)
	if perr != nil {
		return perr
	}
	pending := pending_made
	defer {
		if len(pending) > 0 {
			session_zero_bytes(pending[:])
		}
		delete(pending)
	}
	ppos := 0
	ccs_seen := false
	for !ccs_seen {
		wire: [MAX_CIPHERTEXT]byte
		typ, version, payload, rerr := read_record_raw(socket.fd, wire[:])
		if rerr != nil {
			return rerr
		}
		switch typ {
		case CONTENT_HANDSHAKE:
			if !want_ticket {
				return Protocol_Error.Unexpected_Message
			}
			if version != VERSION_1_2 && version != VERSION_1_0 && version != VERSION_1_1 {
				return Protocol_Error.Protocol_Version
			}
			if len(pending) + len(payload) > MAX_HANDSHAKE_FLIGHT {
				return Protocol_Error.Record_Overflow
			}
			append(&pending, ..payload) or_return
			for len(pending) - ppos >= 4 {
				mlen := (int(pending[ppos + 1]) << 16) | (int(pending[ppos + 2]) << 8) | int(pending[ppos + 3])
				if mlen > MAX_HANDSHAKE_FLIGHT {
					return Protocol_Error.Record_Overflow
				}
				if len(pending) - ppos < 4 + mlen {
					break
				}
				msg := pending[ppos:ppos + 4 + mlen]
				if msg[0] != HS_NEW_SESSION_TICKET {
					return Protocol_Error.Unexpected_Message
				}
				ticket, hint, ok := parse_new_session_ticket(msg)
				if !ok {
					return Protocol_Error.Decode_Error
				}
				capture_ticket(ticket_out, ticket) or_return
				hint_out^ = hint
				have_out^ = true
				hash.update(transcript, msg)
				ppos += 4 + mlen
			}
			if ppos > 0 {
				copy(pending[:], pending[ppos:])
				resize(&pending, len(pending) - ppos) or_return
				ppos = 0
			}
		case CONTENT_CHANGE_CIPHER_SPEC:
			if len(payload) != 1 || payload[0] != 1 {
				return Protocol_Error.Unexpected_Message
			}
			if version != VERSION_1_2 && version != VERSION_1_0 && version != VERSION_1_1 {
				return Protocol_Error.Protocol_Version
			}
			if len(pending) > 0 {
				return Protocol_Error.Decode_Error
			}
			st.encrypted_rx = true
			ccs_seen = true
		case CONTENT_ALERT:
			return parse_alert(payload)
		case:
			return Protocol_Error.Unexpected_Message
		}
	}
	return verify_server_finished(socket, reader, transcript, master, algo, want_ticket, false, ticket_out, hint_out, have_out, allocator)
}

set_negotiated_alpn :: proc(socket: ^Socket, got_alpn: bool, allocator: runtime.Allocator) -> Error {
	if !got_alpn {
		return nil
	}
	alpn_bytes := transmute([]byte)string("http/1.1")
	dup, derr := make([]byte, len(alpn_bytes), allocator)
	if derr != nil {
		return derr
	}
	copy(dup, alpn_bytes)
	socket.negotiated_alpn = transmute(string)dup
	return nil
}

put_u24d2 :: proc "contextless" (dst: []byte, v: int) {
	dst[0] = byte(v >> 16)
	dst[1] = byte(v >> 8)
	dst[2] = byte(v)
}
