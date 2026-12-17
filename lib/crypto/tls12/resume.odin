package tls12

import "base:runtime"
import "core:crypto"
import "core:crypto/hash"

// Abbreviated-handshake completion and NewSessionTicket handling
// for client_handshake_with_cache (see session.odin for the cache).

// capture_ticket replaces out with a copy of ticket, zeroing the old
// contents first.
capture_ticket :: proc(out: ^[dynamic]byte, ticket: []byte) -> Error {
	if len(out) > 0 {
		session_zero_bytes(out[:])
	}
	clear(out)
	append(out, ..ticket) or_return
	return nil
}
// probe_resumption reads records after the ServerHello to decide
// whether the server accepted resumption. An abbreviated flight
// starts with ChangeCipherSpec (optionally preceded by a plaintext
// NewSessionTicket, which is added to the transcript and captured).
// A handshake record carrying anything else is the start of the full
// flight: the bytes are pushed back into the reader and false is
// returned so the full handshake continues on this connection.
probe_resumption :: proc(
	reader: ^hs_reader,
	transcript: ^hash.Context,
	ticket_out: ^[dynamic]byte,
	hint_out: ^u32,
	have_out: ^bool,
	allocator: runtime.Allocator,
) -> (abbreviated: bool, err: Error) {
	if len(reader.buf) - reader.pos > 0 {
		// More handshake bytes arrived in the ServerHello record:
		// that is the full flight, not an abbreviated one.
		return false, nil
	}
	pending_made, perr := make([dynamic]byte, 0, 512, allocator)
	if perr != nil {
		return false, perr
	}
	pending := pending_made
	defer {
		if len(pending) > 0 {
			session_zero_bytes(pending[:])
		}
		delete(pending)
	}
	ppos := 0
	for {
		pushback := false
		for len(pending) - ppos >= 4 {
			mlen := (int(pending[ppos + 1]) << 16) | (int(pending[ppos + 2]) << 8) | int(pending[ppos + 3])
			if mlen > MAX_HANDSHAKE_FLIGHT {
				return false, Protocol_Error.Record_Overflow
			}
			if len(pending) - ppos < 4 + mlen {
				break
			}
			msg := pending[ppos:ppos + 4 + mlen]
			if msg[0] != HS_NEW_SESSION_TICKET {
				pushback = true
				break
			}
			ticket, hint, ok := parse_new_session_ticket(msg)
			if !ok {
				return false, Protocol_Error.Decode_Error
			}
			capture_ticket(ticket_out, ticket) or_return
			hint_out^ = hint
			have_out^ = true
			hash.update(transcript, msg)
			ppos += 4 + mlen
		}
		if pushback {
			append(&reader.buf, ..pending[ppos:]) or_return
			return false, nil
		}
		if ppos > 0 {
			copy(pending[:], pending[ppos:])
			resize(&pending, len(pending) - ppos) or_return
			ppos = 0
		}
		wire: [MAX_CIPHERTEXT]byte
		typ, version, payload, rerr := read_record_raw(reader.sock.fd, wire[:])
		if rerr != nil {
			return false, rerr
		}
		switch typ {
		case CONTENT_CHANGE_CIPHER_SPEC:
			if len(payload) != 1 || payload[0] != 1 {
				return false, Protocol_Error.Unexpected_Message
			}
			if version != VERSION_1_2 && version != VERSION_1_0 && version != VERSION_1_1 {
				return false, Protocol_Error.Protocol_Version
			}
			if len(pending) > 0 {
				return false, Protocol_Error.Decode_Error
			}
			return true, nil
		case CONTENT_HANDSHAKE:
			if version != VERSION_1_2 && version != VERSION_1_0 && version != VERSION_1_1 {
				return false, Protocol_Error.Protocol_Version
			}
			if len(pending) + len(payload) > MAX_HANDSHAKE_FLIGHT {
				return false, Protocol_Error.Record_Overflow
			}
			append(&pending, ..payload) or_return
		case CONTENT_ALERT:
			return false, parse_alert(payload)
		case:
			return false, Protocol_Error.Unexpected_Message
		}
	}
}
// verify_server_finished reads and verifies the encrypted server
// Finished. Plaintext NewSessionTicket messages that preceded the
// server ChangeCipherSpec were already added to the transcript by
// the caller (full handshake); an encrypted NewSessionTicket sharing
// the Finished record is captured here without transcript effect.
verify_server_finished :: proc(
	socket: ^Socket,
	reader: ^hs_reader,
	transcript: ^hash.Context,
	master: []byte,
	algo: hash.Algorithm,
	want_ticket: bool,
	first: bool,
	ticket_out: ^[dynamic]byte,
	hint_out: ^u32,
	have_out: ^bool,
	allocator: runtime.Allocator,
) -> Error {
	if len(reader.buf) - reader.pos != 0 {
		return Protocol_Error.Unexpected_Message
	}
	hash_len := hash.DIGEST_SIZES[algo]
	sfin, ferr := hs_next_msg(reader)
	if ferr != nil {
		return ferr
	}
	if len(sfin) < 4 || sfin[0] != HS_FINISHED {
		return Protocol_Error.Unexpected_Message
	}
	if len(sfin) != 4 + FINISHED_VERIFY_SIZE {
		return Protocol_Error.Decode_Error
	}
	server_verify: [hash.MAX_DIGEST_SIZE]byte
	transcript_hash_now(transcript, server_verify[:hash_len])
	expected: [hash.MAX_DIGEST_SIZE]byte
	finished_verify_data(algo, master, "server finished", server_verify[:hash_len], expected[:FINISHED_VERIFY_SIZE])
	match := crypto.compare_constant_time(expected[:FINISHED_VERIFY_SIZE], sfin[4:]) == 1
	crypto.zero_explicit(&server_verify, size_of(server_verify))
	crypto.zero_explicit(&expected, size_of(expected))
	if !match {
		return Protocol_Error.Decrypt_Error
	}
	if first {
		hash.update(transcript, sfin)
	}
	hs_consume(reader, sfin)
	for len(reader.buf) - reader.pos > 0 {
		if !want_ticket {
			return Protocol_Error.Unexpected_Message
		}
		msg, nerr := hs_next_msg(reader)
		if nerr != nil {
			return nerr
		}
		if len(msg) < 4 || msg[0] != HS_NEW_SESSION_TICKET {
			return Protocol_Error.Unexpected_Message
		}
		ticket, hint, ok := parse_new_session_ticket(msg)
		if !ok {
			return Protocol_Error.Decode_Error
		}
		capture_ticket(ticket_out, ticket) or_return
		hint_out^ = hint
		have_out^ = true
		hs_consume(reader, msg)
	}
	return nil
}
// exchange_finished_resumed completes the abbreviated handshake: the
// server ChangeCipherSpec was already consumed by the probe and keys
// are installed. The server Finished is verified first (its
// transcript is CH+SH(+NST), RFC 5246 section 7.4.9), added to the
// transcript, and only then is the client Finished computed and sent.
exchange_finished_resumed :: proc(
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
	verify_server_finished(socket, reader, transcript, master, algo, want_ticket, true, ticket_out, hint_out, have_out, allocator) or_return
	send_client_finished(socket, transcript, master, algo) or_return
	return nil
}
// finish_resumed completes an abbreviated handshake: the probe saw
// the server ChangeCipherSpec, so the suite and EMS flag must match
// the cached session (RFC 7627 section 5.3) before any Finished is
// trusted. Keys come from the cached master secret. Any failure
// removes the cache entry and is returned; there is no fallback.
finish_resumed :: proc(
	socket: ^Socket,
	reader: ^hs_reader,
	transcript: ^hash.Context,
	sh_info: ^Server_Hello_Info,
	candidate: ^Session_Candidate,
	client_random: []byte,
	now_unix: i64,
	host_name: string,
	port: int,
	cache: ^Session_Cache,
	new_ticket: ^[dynamic]byte,
	new_hint: ^u32,
	have_new_ticket: ^bool,
	allocator: runtime.Allocator,
) -> Error {
	st := &socket._state
	algo := sh_info.info.hash_algo
	if sh_info.suite != candidate.suite {
		session_cache_remove(cache, host_name, port)
		return Protocol_Error.Handshake_Failure
	}
	if sh_info.got_ems != candidate.used_ems {
		session_cache_remove(cache, host_name, port)
		return Protocol_Error.Illegal_Parameter
	}
	if candidate.ticket_len == 0 && candidate.session_id_len > 0 {
		sid_match := sh_info.session_id_len == candidate.session_id_len
		if sid_match {
			for i in 0 ..< candidate.session_id_len {
				if sh_info.session_id[i] != candidate.session_id[i] {
					sid_match = false
					break
				}
			}
		}
		if !sid_match {
			session_cache_remove(cache, host_name, port)
			return Protocol_Error.Illegal_Parameter
		}
	}
	master: [MASTER_SECRET_SIZE]byte
	defer crypto.zero_explicit(&master, size_of(master))
	copy(master[:], candidate.master_secret[:])
	kb_buf: [160]byte
	kb := derive_key_block(algo, sh_info.info, master[:], client_random, sh_info.random[:], kb_buf[:])
	install_keys(st, kb)
	crypto.zero_explicit(&kb_buf, size_of(kb_buf))
	st.encrypted_rx = true

	ferr := exchange_finished_resumed(socket, reader, transcript, master[:], algo, cache != nil, new_ticket, new_hint, have_new_ticket, allocator)
	if ferr != nil {
		session_cache_remove(cache, host_name, port)
		return ferr
	}

	// Refresh the entry when the server issued a new ticket or a new
	// session ID; otherwise the cached entry stands (its lifetime
	// hint is not extended).
	sid_refresh := candidate.session_id[:candidate.session_id_len]
	if sh_info.session_id_len > 0 {
		sid_refresh = sh_info.session_id[:sh_info.session_id_len]
	}
	ticket_refresh := candidate.ticket[:candidate.ticket_len]
	expires_refresh := candidate.expires_at_unix
	if have_new_ticket^ {
		ticket_refresh = new_ticket[:]
		expires_refresh = ticket_expiry_unix(new_hint^, now_unix)
	}
	if have_new_ticket^ || sh_info.session_id_len > 0 {
		_ = session_cache_store(cache, host_name, port, sh_info.suite, sh_info.got_ems, master[:], sid_refresh, ticket_refresh, expires_refresh, allocator)
	}

	set_negotiated_alpn(socket, sh_info.got_alpn, allocator) or_return
	return nil
}
// try_resume probes for an abbreviated handshake and, when the
// server accepts, completes it via finish_resumed (done=true). When
// the server declines, the stale cache entry is dropped and
// done=false so the caller continues with a full handshake.
try_resume :: proc(
	socket: ^Socket,
	reader: ^hs_reader,
	transcript: ^hash.Context,
	sh_info: ^Server_Hello_Info,
	candidate: ^Session_Candidate,
	client_random: []byte,
	now_unix: i64,
	host_name: string,
	port: int,
	cache: ^Session_Cache,
	new_ticket: ^[dynamic]byte,
	new_hint: ^u32,
	have_new_ticket: ^bool,
	allocator: runtime.Allocator,
) -> (done: bool, err: Error) {
	abbreviated, perr := probe_resumption(reader, transcript, new_ticket, new_hint, have_new_ticket, allocator)
	if perr != nil {
		return false, perr
	}
	if abbreviated {
		ferr := finish_resumed(socket, reader, transcript, sh_info, candidate, client_random, now_unix, host_name, port, cache, new_ticket, new_hint, have_new_ticket, allocator)
		return true, ferr
	}
	session_cache_remove(cache, host_name, port)
	if len(new_ticket) > 0 {
		session_zero_bytes(new_ticket[:])
		clear(new_ticket)
	}
	have_new_ticket^ = false
	return false, nil
}
