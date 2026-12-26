package onaz_tls

import "core:bytes"
import "core:crypto"
import "core:crypto/ecdh"
import "core:crypto/hash"
import "core:mem"
import "core:testing"


@(private)
hyb_start_hybrid_client :: proc(t: ^testing.T, client: ^Client, state: ^X25519MLKEM768_State, out: []u8) -> (n: int, ok: bool) {
	cfg := Client_Config{server_name = "localhost", insecure_skip_verify = true, hybrid = state}
	if !testing.expect_value(t, client_init(client, cfg), Error.None) {
		return 0, false
	}
	hn, err := client_start_handshake(client, out)
	if !testing.expectf(t, err == .None, "start hybrid handshake: %v", err) {
		return 0, false
	}
	return hn, true
}

@(test)
test_hybrid_bad_server_share_errors :: proc(t: ^testing.T) {
	// Short and long hybrid shares fail and wipe state.
	for share_len in ([2]int{1119, 1121}) {
		state: X25519MLKEM768_State = {}
		client: Client = {}
		defer client_reset(&client)
		hello: [2048]u8 = {}
		hn, ok := hyb_start_hybrid_client(t, &client, &state, hello[:])
		if !ok {
			continue
		}
		info, pok := hyb_parse_client_hello(hello[5:hn])
		if !testing.expect(t, pok, "parse CH") {
			continue
		}
		key: [1122]u8 = {}
		for i in 0 ..< share_len {
			key[i] = u8(i * 7 + 1)
		}
		sh_msg: [2048]u8 = {}
		sh_len, _ := hyb_build_server_hello(
			sh_msg[:], info.session, GROUP_X25519MLKEM768, key[:share_len], false, nil,
		)
		wire: [2048]u8 = {}
		shn, _ := record_write_plain(wire[:], content_handshake, TLS12_VERSION, sh_msg[:sh_len])
		send_buf: [1024]u8 = {}
		_, _, ev, ferr := client_feed(&client, wire[:shn], send_buf[:])
		testing.expectf(t, ferr != .None, "share_len %d: err %v", share_len, ferr)
		testing.expect_value(t, ev.kind, Event_Kind.Alert)
		testing.expect_value(t, client_state(&client), State.Failed)
		expect_zero(t, state_bytes(&state), "state zero after wrong length error")
		testing.expect(t, client.cfg.hybrid == nil, "hybrid pointer released on length error")
	}

	// All-zero X25519 share fails and wipes state.
	{
		state: X25519MLKEM768_State = {}
		client: Client = {}
		defer client_reset(&client)
		hello: [2048]u8 = {}
		hn, ok := hyb_start_hybrid_client(t, &client, &state, hello[:])
		if ok {
			info, pok := hyb_parse_client_hello(hello[5:hn])
			if testing.expect(t, pok, "parse CH") {
				server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
				_, hok := hyb_server_hybrid_share(info.shares[0], server_share[:])
				if testing.expect(t, hok, "server share") {
					for i in X25519MLKEM768_MLKEM_CT_SIZE ..< X25519MLKEM768_SERVER_SHARE_SIZE {
						server_share[i] = 0
					}
					sh_msg: [2048]u8 = {}
					sh_len, _ := hyb_build_server_hello(
						sh_msg[:], info.session, GROUP_X25519MLKEM768, server_share[:], false, nil,
					)
					wire: [2048]u8 = {}
					shn, _ := record_write_plain(wire[:], content_handshake, TLS12_VERSION, sh_msg[:sh_len])
					send_buf: [1024]u8 = {}
					_, _, ev, ferr := client_feed(&client, wire[:shn], send_buf[:])
					testing.expect_value(t, ferr, Error.Handshake_Failed)
					testing.expect_value(t, ev.kind, Event_Kind.Alert)
					testing.expect_value(t, client_state(&client), State.Failed)
					expect_zero(t, state_bytes(&state), "state zero after all-zero x25519")
					testing.expect(t, client.cfg.hybrid == nil, "hybrid pointer released on ecdh error")
				}
			}
		}
	}

	// A group not offered is an error and wipes state.
	{
		state: X25519MLKEM768_State = {}
		client: Client = {}
		defer client_reset(&client)
		hello: [2048]u8 = {}
		hn, ok := hyb_start_hybrid_client(t, &client, &state, hello[:])
		if ok {
			info, pok := hyb_parse_client_hello(hello[5:hn])
			if testing.expect(t, pok, "parse CH") {
				key: [32]u8 = {}
				sh_msg: [256]u8 = {}
				sh_len, _ := hyb_build_server_hello(sh_msg[:], info.session, 0x9999, key[:], false, nil)
				wire: [512]u8 = {}
				shn, _ := record_write_plain(wire[:], content_handshake, TLS12_VERSION, sh_msg[:sh_len])
				send_buf: [1024]u8 = {}
				_, _, ev, ferr := client_feed(&client, wire[:shn], send_buf[:])
				testing.expect_value(t, ferr, Error.Unsupported_Group)
				testing.expect_value(t, ev.kind, Event_Kind.Alert)
				testing.expect_value(t, client_state(&client), State.Failed)
				expect_zero(t, state_bytes(&state), "state zero after unoffered group error")
				testing.expect(t, client.cfg.hybrid == nil, "hybrid pointer released on group error")
			}
		}
	}

	// A corrupted ML-KEM ciphertext decapsulates implicitly and breaks the flight.
	{
		state: X25519MLKEM768_State = {}
		client: Client = {}
		defer client_reset(&client)
		hello: [2048]u8 = {}
		hn, ok := hyb_start_hybrid_client(t, &client, &state, hello[:])
		if ok {
			info, pok := hyb_parse_client_hello(hello[5:hn])
			if testing.expect(t, pok, "parse CH") {
				cert := decode_hex(t, ed_cert_hex)
				defer delete(cert)
				srv := make_srv(t, cert)
				server_share: [X25519MLKEM768_SERVER_SHARE_SIZE]u8 = {}
				hyb_secret, hok := hyb_server_hybrid_share(info.shares[0], server_share[:])
				if testing.expect(t, hok, "server share") {
					defer crypto.zero_explicit(&hyb_secret, size_of(hyb_secret))
					sh_msg: [2048]u8 = {}
					sh_len, _ := hyb_build_server_hello(
						sh_msg[:], info.session, GROUP_X25519MLKEM768, server_share[:], false, nil,
					)
					hash.init(&srv.tr, .SHA256)
					hash.update(&srv.tr, hello[5:hn])
					hash.update(&srv.tr, sh_msg[:sh_len])
					if hyb_finish_server_keys(t, &srv, hyb_secret[:]) {
						server_share[0] ~= 0x01
						bad_sh: [2048]u8 = {}
						bad_len, _ := hyb_build_server_hello(
							bad_sh[:], info.session, GROUP_X25519MLKEM768, server_share[:], false, nil,
						)
						wire: [2048]u8 = {}
						shn, _ := record_write_plain(wire[:], content_handshake, TLS12_VERSION, bad_sh[:bad_len])
						send_buf: [4096]u8 = {}
						_, _, _, ferr := client_feed(&client, wire[:shn], send_buf[:])
						testing.expect_value(t, ferr, Error.Need_More_Data)
						testing.expect_value(t, client_state(&client), State.Wait_Encrypted_Extensions)
						testing.expect_value(t, client_negotiated_group(&client), Named_Group.X25519MLKEM768)
						expect_zero(t, state_bytes(&state), "state zero after corrupted ServerHello")
						flight_n, fok := srv_build_flight(&srv, wire[:])
						if testing.expect(t, fok, "server flight") {
							_, _, ev, ferr2 := client_feed(&client, wire[:flight_n], send_buf[:])
							testing.expect(t, ferr2 != .None, "flight with corrupted share must fail")
							testing.expect_value(t, ev.kind, Event_Kind.Alert)
							testing.expect_value(t, client_state(&client), State.Failed)
						}
					}
				}
			}
		}
	}
}

@(test)
test_hybrid_hrr_rejects_sent_or_unoffered_group :: proc(t: ^testing.T) {
	for bad_group in ([3]u16{group_x25519, GROUP_X25519MLKEM768, 0x9999}) {
		state: X25519MLKEM768_State = {}
		client: Client = {}
		defer client_reset(&client)
		hello: [2048]u8 = {}
		hn, ok := hyb_start_hybrid_client(t, &client, &state, hello[:])
		if !ok {
			continue
		}
		info, pok := hyb_parse_client_hello(hello[5:hn])
		if !testing.expect(t, pok, "parse CH") {
			continue
		}
		hrr_msg: [256]u8 = {}
		hrr_len, _ := hyb_build_server_hello(hrr_msg[:], info.session, bad_group, nil, true, nil)
		wire: [512]u8 = {}
		hrn, _ := record_write_plain(wire[:], content_handshake, TLS12_VERSION, hrr_msg[:hrr_len])
		send_buf: [1024]u8 = {}
		_, _, ev, ferr := client_feed(&client, wire[:hrn], send_buf[:])
		testing.expectf(t, ferr != .None, "HRR group %#x must fail: %v", bad_group, ferr)
		testing.expect_value(t, ev.kind, Event_Kind.Alert)
		testing.expect_value(t, client_state(&client), State.Failed)
		expect_zero(t, state_bytes(&state), "state zero after bad HRR")
		testing.expect(t, client.cfg.hybrid == nil, "hybrid pointer released after bad HRR")
	}
}

@(test)
test_client_hello_off_golden :: proc(t: ^testing.T) {
	c: Client = {}
	cfg := Client_Config{server_name = "localhost", insecure_skip_verify = true}
	testing.expect_value(t, client_init(&c, cfg), Error.None)
	for i in 0 ..< 32 {
		c.random[i] = u8(i)
		c.session_id[i] = u8(0x40 + i)
	}
	scalar: [32]u8 = {}
	for i in 0 ..< 32 {
		scalar[i] = u8(0x50 + i)
	}
	testing.expect(t, ecdh.private_key_set_bytes(&c.x25519_priv, .X25519, scalar[:]), "set x25519")
	buf: [512]u8 = {}
	n, err := write_client_hello(&c, buf[:], group_x25519, &c.x25519_priv, nil)
	testing.expect_value(t, err, Error.None)
	expect_hex(t, buf[:n], client_hello_off_golden_hex, "off ClientHello bytes unchanged")
}

@(test)
test_client_hello_hybrid_shape_and_small_buffer :: proc(t: ^testing.T) {
	hybrid_state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&hybrid_state)
	cfg := Client_Config{
		server_name = "localhost",
		insecure_skip_verify = true,
		hybrid = &hybrid_state,
	}
	c: Client = {}
	testing.expect_value(t, client_init(&c, cfg), Error.None)
	for i in 0 ..< 32 {
		c.random[i] = u8(i)
		c.session_id[i] = u8(0x40 + i)
	}
	scalar: [32]u8 = {}
	for i in 0 ..< 32 {
		scalar[i] = u8(0x50 + i)
	}
	testing.expect(t, ecdh.private_key_set_bytes(&c.x25519_priv, .X25519, scalar[:]), "set x25519")
	buf: [2048]u8 = {}
	n, err := write_client_hello(&c, buf[:], group_x25519, &c.x25519_priv, nil)
	testing.expect_value(t, err, Error.None)
	info, ok := hyb_parse_client_hello(buf[:n])
	if !testing.expect(t, ok, "parse hybrid ClientHello") {
		return
	}
	testing.expect_value(t, info.group_count, 3)
	testing.expect_value(t, info.groups[0], GROUP_X25519MLKEM768)
	testing.expect_value(t, info.groups[1], group_x25519)
	testing.expect_value(t, info.groups[2], group_secp256r1)
	testing.expect_value(t, info.share_count, 2)
	testing.expect_value(t, info.share_groups[0], GROUP_X25519MLKEM768)
	testing.expect_value(t, len(info.shares[0]), X25519MLKEM768_CLIENT_SHARE_SIZE)
	testing.expect_value(t, info.share_groups[1], group_x25519)
	testing.expect_value(t, len(info.shares[1]), 32)
	pub: [32]u8 = ---
	ecdh.private_key_public_bytes(&c.x25519_priv, pub[:])
	testing.expect(t, bytes.equal(info.shares[1], pub[:]), "standalone x25519 share matches key")
	testing.expect(t, !all_zero(state_bytes(&hybrid_state)), "hybrid state populated")
	x25519mlkem768_clear(&hybrid_state)

	client: Client = {}
	defer client_reset(&client)
	testing.expect_value(t, client_init(&client, cfg), Error.None)
	full: [2048]u8 = {}
	wn, serr := client_start_handshake(&client, full[:])
	if !testing.expectf(t, serr == .None, "start hybrid handshake: %v", serr) {
		return
	}
	testing.expect(t, wn > 1300, "hybrid ClientHello grows about 1.2 KB")
	small: [2048]u8 = {}
	client2: Client = {}
	testing.expect_value(t, client_init(&client2, cfg), Error.None)
	wn2, serr2 := client_start_handshake(&client2, small[:wn - 1])
	testing.expect_value(t, serr2, Error.Output_Too_Small)
	testing.expect_value(t, wn2, 0)
	testing.expect_value(t, client_state(&client2), State.Init)
	expect_zero(t, state_bytes(&hybrid_state), "hybrid state zero after small buffer error")
	retry_n, rerr := client_start_handshake(&client2, small[:])
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, retry_n > 1300, "retry after Output_Too_Small succeeds")
	testing.expect(t, !all_zero(state_bytes(&hybrid_state)), "hybrid state ready after retry")
}

@(test)
test_hybrid_feed_error_wipes_state :: proc(t: ^testing.T) {
	state: X25519MLKEM768_State = {}
	client: Client = {}
	defer client_reset(&client)
	hello: [2048]u8 = {}
	hn, ok := hyb_start_hybrid_client(t, &client, &state, hello[:])
	if !ok || !testing.expect(t, hn > 1300, "hybrid hello written") {
		return
	}
	wire: [6]u8 = {content_application_data, 0x03, 0x03, 0x00, 0x01, 0x41}
	send_buf: [512]u8 = {}
	_, _, ev, ferr := client_feed(&client, wire[:], send_buf[:])
	testing.expect_value(t, ferr, Error.Protocol_Violation)
	testing.expect_value(t, ev.kind, Event_Kind.Alert)
	testing.expect_value(t, client_state(&client), State.Failed)
	expect_zero(t, state_bytes(&state), "state zero after feed error before ServerHello")
	testing.expect(t, client.cfg.hybrid == nil, "hybrid pointer released on feed error")
}

@(test)
test_client_init_ignores_previous_memory :: proc(t: ^testing.T) {
	c := new(Client)
	defer free(c)
	// A stale hybrid pointer in unset memory must never be followed.
	mem.set(c, 0xA5, size_of(Client))
	state: X25519MLKEM768_State
	testing.expect_value(t, client_init(c, {server_name = "example.com", hybrid = &state}), Error.None)
	testing.expect(t, c.cfg.hybrid == &state)
	client_reset(c)
}
