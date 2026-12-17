// Tests for onaz:net/ssh Phase 1 transport: handshakes across every
// KEX/cipher/host key, strict-KEX rejection, re-keying, and fuzzing.
package ssh

import "core:testing"

@(private)
Peer :: struct {
	t:                ^Transport,
	recv:             [65536]u8,
	recv_len:         int,
	kex_count:        int,
	last_kind:        Event_Kind,
	last_type:        u8,
	last_disconnect:  u32,
	last_payload:     [1024]u8,
	last_payload_len: int,
}

@(private)
flush_to :: proc(dst: ^Peer, data: []u8) -> bool {
	if dst.recv_len + len(data) > len(dst.recv) {
		return false
	}
	copy(dst.recv[dst.recv_len:dst.recv_len + len(data)], data)
	dst.recv_len += len(data)
	return true
}

@(private)
peer_step :: proc(p: ^Peer, other: ^Peer) -> (err: Error, progress: bool) {
	if p.recv_len == 0 {
		return .Need_More_Data, false
	}
	out: [65536]u8 = {}
	consumed, written, ev, er := transport_feed(p.t, p.recv[:p.recv_len], out[:])
	if ev.kind != .None {
		p.last_kind = ev.kind
		p.last_type = ev.msg_type
		p.last_disconnect = ev.disconnect_code
		p.last_payload_len = len(ev.payload)
		if len(ev.payload) <= len(p.last_payload) {
			copy(p.last_payload[:len(ev.payload)], ev.payload)
		}
		if ev.kind == .KEX_Complete {
			p.kex_count += 1
		}
	}
	if consumed > 0 {
		rem := p.recv_len - consumed
		for i in 0 ..< rem {
			p.recv[i] = p.recv[consumed + i]
		}
		p.recv_len = rem
		progress = true
	}
	if written > 0 {
		if !flush_to(other, out[:written]) {
			return .Output_Too_Small, true
		}
	}
	return er, progress
}

@(private)
pump_kex :: proc(cp, sp: ^Peer, target: int) -> bool {
	for _ in 0 ..< 500 {
		if cp.kex_count >= target && sp.kex_count >= target {
			return true
		}
		e1, g1 := peer_step(sp, cp)
		if e1 != .None && e1 != .Need_More_Data {
			return false
		}
		if cp.kex_count >= target && sp.kex_count >= target {
			return true
		}
		e2, g2 := peer_step(cp, sp)
		if e2 != .None && e2 != .Need_More_Data {
			return false
		}
		if !g1 && !g2 && sp.recv_len == 0 && cp.recv_len == 0 {
			return false
		}
	}
	return false
}

@(private)
start_pair :: proc(c, s: ^Transport, cp, sp: ^Peer) -> bool {
	out: [65536]u8 = {}
	cn, ce := transport_start(c, out[:])
	if ce != .None || !flush_to(sp, out[:cn]) {
		return false
	}
	sn, se := transport_start(s, out[:])
	if se != .None || !flush_to(cp, out[:sn]) {
		return false
	}
	return true
}

@(private)
make_pair :: proc(
	c, s: ^Transport,
	cp, sp: ^Peer,
	host: ^Private_Key,
	kex, cipher, mac, hkalg: string,
	verify_proc: proc(key_blob: []u8, user_data: rawptr) -> bool = accept_any_host,
) -> bool {
	ccfg := Transport_Config{
		role                = .Client,
		ident               = "SSH-2.0-OnazClient_1.0",
		verify_host_key     = verify_proc,
		max_packet_size     = 35000,
		kex_algorithms      = kex,
		host_key_algorithms = hkalg,
		ciphers             = cipher,
		macs                = mac,
	}
	scfg := Transport_Config{
		role                = .Server,
		ident               = "SSH-2.0-OnazServer_1.0",
		host_key            = host,
		max_packet_size     = 35000,
		kex_algorithms      = kex,
		host_key_algorithms = hkalg,
		ciphers             = cipher,
		macs                = mac,
	}
	if transport_init(c, ccfg) != .None || transport_init(s, scfg) != .None {
		return false
	}
	cp.t = c
	sp.t = s
	return start_pair(c, s, cp, sp)
}

@(private)
run_case :: proc(host: ^Private_Key, kex, cipher, mac, hkalg: string) -> bool {
	c := new(Transport)
	s := new(Transport)
	cp := new(Peer)
	sp := new(Peer)
	defer free(c)
	defer free(s)
	defer free(cp)
	defer free(sp)
	if !make_pair(c, s, cp, sp, host, kex, cipher, mac, hkalg) {
		return false
	}
	if !pump_kex(cp, sp, 1) {
		return false
	}
	if !c.strict_kex || !s.strict_kex {
		return false
	}
	if c.send_seq != 0 || c.recv_seq != 0 || s.send_seq != 0 || s.recv_seq != 0 {
		return false
	}
	out: [65536]u8 = {}
	msg: [512]u8 = {}
	for round in 0 ..< 4 {
		plen := 1 + ((round * 73 + 11) % 400)
		msg[0] = 50
		for i in 1 ..< plen {
			msg[i] = u8(round + i)
		}
		wn, we := transport_write_packet(c, out[:], msg[:plen])
		if we != .None || !flush_to(sp, out[:wn]) {
			return false
		}
		serr, _ := peer_step(sp, cp)
		if serr != .None || sp.last_kind != .Packet || sp.last_type != 50 ||
			sp.last_payload_len != plen - 1 || !bytes_same(sp.last_payload[:sp.last_payload_len], msg[1:plen]) {
			return false
		}
		wn2, we2 := transport_write_packet(s, out[:], msg[:plen])
		if we2 != .None || !flush_to(cp, out[:wn2]) {
			return false
		}
		cerr, _ := peer_step(cp, sp)
		if cerr != .None || cp.last_kind != .Packet || cp.last_type != 50 ||
			cp.last_payload_len != plen - 1 || !bytes_same(cp.last_payload[:cp.last_payload_len], msg[1:plen]) {
			return false
		}
	}
	return true
}

@(test)
test_transport_handshake_matrix :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	kexs := []string{KEX_ALG_MLKEM768_X25519_SHA256, KEX_ALG_CURVE25519_SHA256, KEX_ALG_ECDH_SHA2_NISTP256}
	ciphers := []string{
		"chacha20-poly1305@openssh.com",
		"aes256-gcm@openssh.com",
		"aes128-gcm@openssh.com",
		"aes256-ctr",
		"aes128-ctr",
	}
	for kex in kexs {
		for cipher in ciphers {
			ok := run_case(&host, kex, cipher, "hmac-sha2-512-etm@openssh.com", SIG_ALG_ED25519)
			testing.expectf(t, ok, "handshake failed: %s %s", kex, cipher)
		}
	}
	ok := run_case(&host, KEX_ALG_CURVE25519_SHA256, "aes256-ctr", "hmac-sha2-256-etm@openssh.com", SIG_ALG_ED25519)
	testing.expect(t, ok, "handshake failed: hmac-sha2-256-etm")
}

@(test)
test_transport_host_key_algorithms :: proc(t: ^testing.T) {
	cases := []struct {
		pem, alg: string,
	}{
		{PEM_EC_NONE, SIG_ALG_ECDSA_P256},
		{PEM_EC384_NONE, SIG_ALG_ECDSA_P384},
		{PEM_RSA_NONE, SIG_ALG_RSA_SHA2_512},
		{PEM_RSA_NONE, SIG_ALG_RSA_SHA2_256},
	}
	for tc in cases {
		host, perr := parse_key_vec(tc.pem, "")
		testing.expect_value(t, perr, Error.None)
		ok := run_case(&host, KEX_ALG_CURVE25519_SHA256, "aes256-gcm@openssh.com", "hmac-sha2-256-etm@openssh.com", tc.alg)
		testing.expectf(t, ok, "host key alg failed: %s", tc.alg)
		private_key_destroy(&host)
	}
}

@(test)
test_transport_verify_callback_rejects :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	c := new(Transport)
	s := new(Transport)
	cp := new(Peer)
	sp := new(Peer)
	defer free(c)
	defer free(s)
	defer free(cp)
	defer free(sp)
	if !make_pair(c, s, cp, sp, &host, KEX_ALG_CURVE25519_SHA256, "chacha20-poly1305@openssh.com", "hmac-sha2-512-etm@openssh.com", SIG_ALG_ED25519, reject_host) {
		testing.expect(t, false, "pair setup failed")
		return
	}
	got_failure := false
	for _ in 0 ..< 100 {
		e1, g1 := peer_step(sp, cp)
		if e1 != .None && e1 != .Need_More_Data {
			break
		}
		e2, g2 := peer_step(cp, sp)
		if e2 == .KEX_Failed {
			got_failure = true
			break
		}
		if e2 != .None && e2 != .Need_More_Data {
			break
		}
		if !g1 && !g2 {
			break
		}
	}
	testing.expect(t, got_failure, "verify_host_key rejection not reported")
}

@(test)
test_transport_strict_kex_violation :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	// Case 1: peer KEXINIT advertises strict markers, then sends IGNORE.
	client := new(Transport)
	server := new(Transport)
	defer free(client)
	defer free(server)
	ccfg := Transport_Config{role = .Client, ident = "SSH-2.0-StrictPeer_1.0", max_packet_size = 35000}
	scfg := Transport_Config{role = .Server, ident = DEFAULT_IDENT, host_key = &host, max_packet_size = 35000}
	testing.expect_value(t, transport_init(client, ccfg), Error.None)
	testing.expect_value(t, transport_init(server, scfg), Error.None)
	cbuf: [8192]u8 = {}
	cn, ce := transport_start(client, cbuf[:])
	testing.expect_value(t, ce, Error.None)
	ign_n, ign_e := transport_write_packet(client, cbuf[cn:], []u8{SSH_MSG_IGNORE})
	testing.expect_value(t, ign_e, Error.None)
	sout: [8192]u8 = {}
	_, _ = transport_start(server, sout[:])
	_, _, _, ferr := transport_feed(server, cbuf[:cn + ign_n], sout[:])
	testing.expect_value(t, ferr, Error.Strict_KEX_Violation)

	// Case 2: strict peer's KEXINIT arrives at sequence number 1.
	client2 := new(Transport)
	server2 := new(Transport)
	defer free(client2)
	defer free(server2)
	testing.expect_value(t, transport_init(client2, ccfg), Error.None)
	testing.expect_value(t, transport_init(server2, scfg), Error.None)
	raw: [8192]u8 = {}
	c2n, c2e := transport_start(client2, raw[:])
	testing.expect_value(t, c2e, Error.None)
	banner_len := len(ccfg.ident) + 2
	kex_wire := raw[banner_len:c2n]
	packet_buf: [8192]u8 = {}
	none: Packet_Cipher = {}
	ipn, ipe := packet_encrypt(&none, 0, []u8{SSH_MSG_IGNORE}, packet_buf[:], 35000)
	testing.expect_value(t, ipe, Error.None)
	final_buf: [8192]u8 = {}
	fpos := 0
	copy(final_buf[fpos:], raw[:banner_len])
	fpos += banner_len
	copy(final_buf[fpos:fpos + ipn], packet_buf[:ipn])
	fpos += ipn
	copy(final_buf[fpos:fpos + len(kex_wire)], kex_wire)
	fpos += len(kex_wire)
	s2out: [8192]u8 = {}
	_, _ = transport_start(server2, s2out[:])
	_, _, _, ferr2 := transport_feed(server2, final_buf[:fpos], s2out[:])
	testing.expect_value(t, ferr2, Error.Strict_KEX_Violation)
}

@(test)
test_transport_rekey :: proc(t: ^testing.T) {
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	c := new(Transport)
	s := new(Transport)
	cp := new(Peer)
	sp := new(Peer)
	defer free(c)
	defer free(s)
	defer free(cp)
	defer free(sp)
	if !make_pair(c, s, cp, sp, &host, KEX_ALG_CURVE25519_SHA256, "aes256-ctr", "hmac-sha2-512-etm@openssh.com", SIG_ALG_ED25519) {
		testing.expect(t, false, "rekey setup failed")
		return
	}
	testing.expect(t, pump_kex(cp, sp, 1), "initial kex failed")
	out: [65536]u8 = {}
	rn, re := transport_rekey(c, out[:])
	testing.expect_value(t, re, Error.None)
	testing.expect(t, flush_to(sp, out[:rn]))
	testing.expect(t, pump_kex(cp, sp, 2), "rekey failed")
	testing.expect_value(t, c.send_seq, u32(0))
	testing.expect_value(t, s.recv_seq, u32(0))
	testing.expect(t, c.session_id_len == 32 && s.session_id_len == 32)
	for i in 0 ..< c.session_id_len {
		testing.expect_value(t, c.session_id[i], s.session_id[i])
	}
	msg := []u8{51, 7, 8, 9}
	wn, we := transport_write_packet(s, out[:], msg)
	testing.expect_value(t, we, Error.None)
	testing.expect(t, flush_to(cp, out[:wn]))
	ev_err, _ := peer_step(cp, sp)
	testing.expect_value(t, ev_err, Error.None)
	testing.expect_value(t, cp.last_kind, Event_Kind.Packet)
	testing.expect_value(t, cp.last_type, u8(51))
	testing.expect(t, bytes_same(cp.last_payload[:cp.last_payload_len], msg[1:]))
}

@(test)
test_fuzz_corrupt_inputs :: proc(t: ^testing.T) {
	state: u64 = 0x123456789abcdef
	blob: [256]u8 = {}
	for iter in 0 ..< 300 {
		n := int(test_rand_next(&state) % u64(len(blob)))
		for i in 0 ..< n {
			blob[i] = u8(test_rand_next(&state))
		}
		_, _ = public_key_from_blob(blob[:n])
		_, _ = parse_kexinit_payload(blob[:n])
		line := transmute(string)blob[:n]
		_, _, _ = parse_known_hosts_line(line, "example.com")
		_ = iter
	}
	// Mutate an encoded unencrypted private key at random byte positions.
	pem_buf: [1024]u8 = {}
	copy(pem_buf[:], as_bytes(PEM_ED_NONE))
	pem_len := len(PEM_ED_NONE)
	for _ in 0 ..< 120 {
		idx := int(test_rand_next(&state) % u64(pem_len))
		orig := pem_buf[idx]
		pem_buf[idx] = u8(test_rand_next(&state))
		kp, kerr := parse_openssh_private_key(pem_buf[:pem_len], nil, context.allocator)
		if kerr == .None {
			private_key_destroy(&kp)
		}
		pem_buf[idx] = orig
	}
	// Feed random bytes to a fresh server transport at every stage; no panic.
	server := new(Transport)
	defer free(server)
	send: [8192]u8 = {}
	recv: [512]u8 = {}
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	for _ in 0 ..< 80 {
		cfg := Transport_Config{role = .Server, ident = DEFAULT_IDENT, host_key = &host, max_packet_size = 35000}
		_ = transport_init(server, cfg)
		_, _ = transport_start(server, send[:])
		n := int(test_rand_next(&state) % u64(len(recv)))
		for i in 0 ..< n {
			recv[i] = u8(test_rand_next(&state))
		}
		_, _, _, _ = transport_feed(server, recv[:n], send[:])
		transport_reset(server)
	}
	// Truncated/corrupt private keys must return errors, never panic.
	bad_pem := as_bytes("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----")
	_, bp_err := parse_openssh_private_key(bad_pem, nil, context.allocator)
	testing.expect(t, bp_err != .None)
}
