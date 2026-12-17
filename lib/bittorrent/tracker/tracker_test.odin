package tracker

import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

test_request :: proc() -> Announce_Request {
	req: Announce_Request
	for i in 0 ..< 20 {
		req.info_hash[i] = 0xff
		req.peer_id[i] = u8(i)
	}
	req.port = 6881
	req.uploaded = 11
	req.downloaded = 22
	req.left = 33
	req.event = .Started
	req.num_want = 50
	return req
}

compact_body :: proc() -> string {
	return "d8:completei7e10:incompletei9e8:intervali30e12:min intervali60e5:peers6:\xc0\x00\x02\x01\x1a\xe16:peers618:\x20\x01\x0d\xb8\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x05\x1a\xe110:tracker id2:\x00\xff15:warning message12:Test warninge"
}

@(test)
test_parse_compact_announce :: proc(t: ^testing.T) {
	body := compact_body()
	resp, err := parse_announce_response(transmute([]u8)body)
	if !testing.expect(t, err.kind == .None, "compact announce should parse") {
		return
	}
	defer announce_response_destroy(&resp)
	testing.expect_value(t, resp.interval, u64(30))
	testing.expect_value(t, next_announce_secs(resp), u64(60))
	complete, has_complete := resp.complete.(u32)
	testing.expect(t, has_complete && complete == 7, "complete should be 7")
	incomplete, has_incomplete := resp.incomplete.(u32)
	testing.expect(t, has_incomplete && incomplete == 9, "incomplete should be 9")
	warning, has_warning := resp.warning.(string)
	testing.expect(t, has_warning && warning == "Test warning", "warning mismatch")
	testing.expect(t, len(resp.tracker_id) == 2 && resp.tracker_id[0] == 0 && resp.tracker_id[1] == 0xff, "tracker id mismatch")
	testing.expect_value(t, len(resp.peers), 2)
	if len(resp.peers) == 2 {
		addr4, is4 := resp.peers[0].address.(net.IP4_Address)
		testing.expect(t, is4 && addr4 == net.IP4_Address{192, 0, 2, 1} && resp.peers[0].port == 6881, "ipv4 peer mismatch")
		testing.expect(t, peer_is_ipv6(resp.peers[1]) && resp.peers[1].port == 6881, "ipv6 peer mismatch")
		testing.expect_value(t, peer_ipv6_bytes(resp.peers[1])[15], u8(5))
	}
}

@(test)
test_parse_failures_and_truncations :: proc(t: ^testing.T) {
	bad_bodies := []string{
		"d14:failure reason14:Not registerede",
		"d8:intervali0e5:peers0:e",
		"d8:intervali-1e5:peers0:e",
		"d8:intervali30ee",
		"d8:intervali30e5:peers3:abce",
		"d8:intervali30e6:peers61:xe",
		"li1ee",
		"d8:completei-1e8:intervali30e5:peers0:e",
	}
	for body in bad_bodies {
		resp, err := parse_announce_response(transmute([]u8)body)
		if !testing.expect(t, err.kind != .None, "bad body should fail") {
			announce_response_destroy(&resp)
			tracker_error_destroy(&err)
			continue
		}
		announce_response_destroy(&resp)
		tracker_error_destroy(&err)
	}
	resp0, err0 := parse_announce_response(transmute([]u8)bad_bodies[0])
	testing.expect_value(t, err0.kind, Tracker_Error_Kind.Tracker)
	testing.expect_value(t, err0.message, "Not registered")
	announce_response_destroy(&resp0)
	tracker_error_destroy(&err0)
	body := compact_body()
	data := transmute([]u8)body
	for length in 0 ..< len(data) {
		resp, err := parse_announce_response(data[:length])
		if !testing.expect(t, err.kind != .None, "truncated body should fail") {
			announce_response_destroy(&resp)
		}
		tracker_error_destroy(&err)
	}
	recorded := "d8:completei1208e10:incompletei16e8:intervali1800e5:peerslee"
	recorded_resp, recorded_err := parse_announce_response(transmute([]u8)recorded)
	if testing.expect(t, recorded_err.kind == .None, "recorded body should parse") {
		seeds, has_seeds := recorded_resp.complete.(u32)
		testing.expect(t, has_seeds && seeds == 1208, "recorded seeds mismatch")
		testing.expect_value(t, len(recorded_resp.peers), 0)
	}
	announce_response_destroy(&recorded_resp)
	tracker_error_destroy(&recorded_err)
}

@(test)
test_parse_dict_peers :: proc(t: ^testing.T) {
	body := "d8:intervali30e5:peersld2:ip9:192.0.2.14:porti6881eed2:ip9:192.0.2.14:porti6881eed2:ip11:2001:db8::14:porti6881eed2:ip12:peer.example4:porti6881eeee"
	resp, err := parse_announce_response(transmute([]u8)body)
	if !testing.expect(t, err.kind == .None, "dict peers should parse") {
		tracker_error_destroy(&err)
		return
	}
	defer announce_response_destroy(&resp)
	testing.expect_value(t, len(resp.peers), 2)
	testing.expect_value(t, len(resp.host_peers), 1)
	if len(resp.host_peers) == 1 {
		testing.expect_value(t, resp.host_peers[0].host, "peer.example")
		testing.expect_value(t, resp.host_peers[0].port, u16(6881))
	}
}

@(test)
test_compact_filters_and_limits :: proc(t: ^testing.T) {
	peers := make([dynamic]Peer_Addr, 0, 4)
	defer delete(peers)
	data := []u8{0, 0, 0, 0, 0, 1, 224, 1, 2, 3, 0, 1, 192, 0, 2, 1, 0, 0}
	err := parse_compact_peers(data, false, &peers)
	testing.expect(t, err.kind == .None, "filtered compact list should parse")
	testing.expect_value(t, len(peers), 0)
	many := make([]u8, 6 * (MAX_PEERS + 1))
	defer delete(many)
	err2 := parse_compact_peers(many, false, &peers)
	testing.expect(t, err2.kind != .None, "oversized compact list should fail")
	tracker_error_destroy(&err)
	tracker_error_destroy(&err2)
}

@(test)
test_announce_url_building :: proc(t: ^testing.T) {
	req := test_request()
	url, err := build_announce_url("http://tracker.example/announce?passkey=abc", req, 0xabc, []u8{0xde, 0xad})
	if !testing.expect(t, err.kind == .None, "announce url should build") {
		tracker_error_destroy(&err)
		return
	}
	defer delete(url)
	testing.expect(t, strings.contains(url, "passkey=abc&info_hash=%FF%FF%FF"), "binary info_hash encoding mismatch")
	testing.expect(t, strings.contains(url, "peer_id=%00%01%02%03"), "binary peer_id encoding mismatch")
	testing.expect(t, strings.contains(url, "trackerid=%DE%AD"), "trackerid mismatch")
	testing.expect(t, strings.contains(url, "&port=6881&uploaded=11&downloaded=22&left=33&compact=1&numwant=50&key=00000ABC"), "announce fields mismatch")
	testing.expect(t, strings.contains(url, "&event=started"), "event mismatch")
	bare, berr := build_announce_url("http://tracker.example/announce", req, 1, nil)
	if testing.expect(t, berr.kind == .None, "bare announce url should build") {
		testing.expect(t, strings.contains(bare, "/announce?info_hash="), "bare url should start query")
	}
	tracker_error_destroy(&berr)
	delete(bare)
	capped_req := req
	capped_req.num_want = 99999
	capped_req.event = .None
	capped, cerr := build_announce_url("http://tracker.example/announce", capped_req, 1, nil)
	if testing.expect(t, cerr.kind == .None, "capped url should build") {
		testing.expect(t, strings.contains(capped, "&numwant=2000&"), "numwant cap mismatch")
		testing.expect(t, !strings.contains(capped, "event="), "none event should be omitted")
	}
	tracker_error_destroy(&cerr)
	delete(capped)
}

@(test)
test_scrape_url_and_parse :: proc(t: ^testing.T) {
	req := test_request()
	url, err := build_scrape_url("http://tracker.example/announce?passkey=abc", req.info_hash)
	if !testing.expect(t, err.kind == .None, "scrape url should build") {
		tracker_error_destroy(&err)
		return
	}
	defer delete(url)
	testing.expect(t, strings.contains(url, "/scrape?passkey=abc&info_hash=%FF%FF%FF"), "scrape url mismatch")
	missing, merr := build_scrape_url("http://tracker.example/foo", req.info_hash)
	testing.expect(t, merr.kind != .None, "scrape without announce should fail")
	delete(missing)
	tracker_error_destroy(&merr)
	body := "d5:filesd20:\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xffd8:completei11e10:downloadedi123e10:incompletei19eeee"
	scrape_resp, serr := parse_scrape_response(transmute([]u8)body, req.info_hash)
	if testing.expect(t, serr.kind == .None, "scrape should parse") {
		testing.expect_value(t, scrape_resp.complete, u32(11))
		testing.expect_value(t, scrape_resp.downloaded, u32(123))
		testing.expect_value(t, scrape_resp.incomplete, u32(19))
	}
	tracker_error_destroy(&serr)
	wrong_hash := req.info_hash
	wrong_hash[0] = 1
	_, werr := parse_scrape_response(transmute([]u8)body, wrong_hash)
	testing.expect(t, werr.kind != .None, "scrape with wrong hash should fail")
	tracker_error_destroy(&werr)
}

@(test)
test_udp_wire_codecs :: proc(t: ^testing.T) {
	req := test_request()
	connect_packet := udp_connect_request(123)
	magic_hi, _ := get_u32_be(connect_packet[:], 0)
	magic_lo, _ := get_u32_be(connect_packet[:], 4)
	testing.expect_value(t, magic_hi, u32(0x00000417))
	_ = magic_lo
	testing.expect_value(t, u64(magic_hi) << 32 | u64(magic_lo), u64(UDP_MAGIC))
	trans, _ := get_u32_be(connect_packet[:], 12)
	testing.expect_value(t, trans, u32(123))
	events := [4]Announce_Event{.None, .Started, .Stopped, .Completed}
	codes := [4]u32{0, 2, 3, 1}
	for i in 0 ..< 4 {
		event_req := req
		event_req.event = events[i]
		packet := udp_announce_request(99, 123, 456, event_req)
		action, _ := get_u32_be(packet[:], 8)
		packet_trans, _ := get_u32_be(packet[:], 12)
		downloaded, _ := get_u64_be(packet[:], 56)
		left, _ := get_u64_be(packet[:], 64)
		uploaded, _ := get_u64_be(packet[:], 72)
		code, _ := get_u32_be(packet[:], 80)
		key, _ := get_u32_be(packet[:], 88)
		port, _ := get_u16_be(packet[:], 96)
		testing.expect_value(t, action, u32(1))
		testing.expect_value(t, packet_trans, u32(123))
		testing.expect_value(t, downloaded, u64(22))
		testing.expect_value(t, left, u64(33))
		testing.expect_value(t, uploaded, u64(11))
		testing.expect_value(t, code, codes[i])
		testing.expect_value(t, key, u32(456))
		testing.expect_value(t, port, u16(6881))
		testing.expect_value(t, packet[16], u8(0xff))
	}
	scrape_packet := udp_scrape_request(99, 7, req.info_hash)
	scrape_action, _ := get_u32_be(scrape_packet[:], 8)
	testing.expect_value(t, scrape_action, u32(2))
	testing.expect_value(t, len(scrape_packet), 36)
	error_packet: [64]u8
	put_u32_be(error_packet[:], 0, 3)
	put_u32_be(error_packet[:], 4, 123)
	copy(error_packet[8:], transmute([]u8)string("Not registered"))
	matched_wrong, wrong_err := udp_check_header(error_packet[:22], 124, 1)
	testing.expect(t, !matched_wrong && wrong_err.kind == .None, "wrong transaction should be ignored")
	tracker_error_destroy(&wrong_err)
	matched, header_err := udp_check_header(error_packet[:22], 123, 1)
	testing.expect(t, !matched && header_err.kind == .Tracker, "error packet should surface")
	testing.expect_value(t, header_err.message, "Not registered")
	tracker_error_destroy(&header_err)
	announce_packet: [26]u8
	put_u32_be(announce_packet[:], 8, 30)
	put_u32_be(announce_packet[:], 12, 9)
	put_u32_be(announce_packet[:], 16, 7)
	copy(announce_packet[20:], []u8{192, 0, 2, 1, 0x1a, 0xe1})
	announce_resp, aerr := udp_parse_announce_response(announce_packet[:], false)
	if testing.expect(t, aerr.kind == .None, "udp announce reply should parse") {
		testing.expect_value(t, announce_resp.interval, u64(30))
		testing.expect_value(t, len(announce_resp.peers), 1)
		seeds, has_seeds := announce_resp.complete.(u32)
		testing.expect(t, has_seeds && seeds == 7, "udp seeds mismatch")
	}
	announce_response_destroy(&announce_resp)
	tracker_error_destroy(&aerr)
	for length in 0 ..< 20 {
		truncated_resp, terr := udp_parse_announce_response(announce_packet[:length], false)
		testing.expect(t, terr.kind != .None, "truncated udp announce should fail")
		announce_response_destroy(&truncated_resp)
		tracker_error_destroy(&terr)
		_, serr := udp_parse_scrape_response(announce_packet[:length])
		testing.expect(t, serr.kind != .None, "truncated udp scrape should fail")
		tracker_error_destroy(&serr)
	}
	_, cerr := udp_parse_connect_response(announce_packet[:10])
	testing.expect(t, cerr.kind != .None, "truncated connect reply should fail")
	tracker_error_destroy(&cerr)
}

// ---- live HTTP server ----

Http_Test_Server :: struct {
	listen:      net.TCP_Socket,
	body:        []u8,
	redirect_to: string,
	requests:    [dynamic]u8,
	failed:      bool,
}

http_server_read_request :: proc(server: ^Http_Test_Server, client: net.TCP_Socket) -> bool {
	start := len(server.requests)
	buf: [1024]u8
	for {
		count, rerr := net.recv_tcp(client, buf[:])
		if rerr != nil || count == 0 {
			return false
		}
		for i in 0 ..< count {
			if _, aerr := append(&server.requests, buf[i]); aerr != nil {
				return false
			}
		}
		if strings.contains(transmute(string)server.requests[start:], "\r\n\r\n") {
			return true
		}
		if len(server.requests) - start > 65536 {
			return false
		}
	}
}

http_test_server_thread :: proc(data: rawptr) {
	server := (^Http_Test_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	if !http_server_read_request(server, client) {
		server.failed = true
		return
	}
	if len(server.redirect_to) > 0 {
		redirect_builder := strings.builder_make(context.temp_allocator)
		strings.write_string(&redirect_builder, "HTTP/1.1 302 Found\r\nLocation: ")
		strings.write_string(&redirect_builder, server.redirect_to)
		strings.write_string(&redirect_builder, "\r\nContent-Length: 0\r\n\r\n")
		payload := transmute([]byte)strings.to_string(redirect_builder)
		if !send_all_tcp(client, payload) || !http_server_read_request(server, client) {
			server.failed = true
			return
		}
	}
	head_builder := strings.builder_make(context.temp_allocator)
	strings.write_string(&head_builder, "HTTP/1.1 200 OK\r\nContent-Length: ")
	write_u64_decimal(&head_builder, u64(len(server.body)))
	strings.write_string(&head_builder, "\r\n\r\n")
	payload := transmute([]byte)strings.to_string(head_builder)
	if !send_all_tcp(client, payload) || !send_all_tcp(client, server.body) {
		server.failed = true
	}
}

send_all_tcp :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		count, err := net.send_tcp(sock, data[sent:])
		if err != nil || count <= 0 {
			return false
		}
		sent += count
	}
	return true
}

@(test)
test_live_http_announce :: proc(t: ^testing.T) {
	allocator := context.allocator
	server := new(Http_Test_Server, allocator)
	server.body = transmute([]u8)compact_body()
	server.requests = make([dynamic]u8, 0, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "http listen failed") {
		delete(server.requests)
		free(server, allocator)
		return
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "http bound endpoint failed") {
		net.close(listen)
		delete(server.requests)
		free(server, allocator)
		return
	}
	th := thread.create_and_start_with_data(rawptr(server), http_test_server_thread)
	port_builder := strings.builder_make(allocator)
	strings.write_string(&port_builder, "http://127.0.0.1:")
	write_u64_decimal(&port_builder, u64(ep.port))
	strings.write_string(&port_builder, "/announce?passkey=x")
	base_url := strings.to_string(port_builder)
	defer delete(base_url)
	resp, err := http_announce(base_url, test_request(), 0x1234, nil, allocator)
	thread.join(th)
	thread.destroy(th)
	net.close(listen)
	if testing.expect(t, err.kind == .None, "live http announce failed") {
		testing.expect_value(t, len(resp.peers), 2)
		testing.expect_value(t, resp.interval, u64(30))
	}
	announce_response_destroy(&resp, allocator)
	tracker_error_destroy(&err, allocator)
	testing.expect(t, !server.failed, "http test server failed")
	testing.expect(t, strings.contains(transmute(string)server.requests[:], "passkey=x&info_hash=%FF%FF%FF"), "live request missing encoded hash")
	delete(server.requests)
	free(server, allocator)
}

@(test)
test_live_http_announce_redirect :: proc(t: ^testing.T) {
	allocator := context.allocator
	server := new(Http_Test_Server, allocator)
	server.body = transmute([]u8)compact_body()
	server.redirect_to = "/final"
	server.requests = make([dynamic]u8, 0, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "http listen failed") {
		delete(server.requests)
		free(server, allocator)
		return
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "http bound endpoint failed") {
		net.close(listen)
		delete(server.requests)
		free(server, allocator)
		return
	}
	th := thread.create_and_start_with_data(rawptr(server), http_test_server_thread)
	port_builder := strings.builder_make(allocator)
	strings.write_string(&port_builder, "http://127.0.0.1:")
	write_u64_decimal(&port_builder, u64(ep.port))
	strings.write_string(&port_builder, "/announce?passkey=x")
	base_url := strings.to_string(port_builder)
	defer delete(base_url)
	resp, err := http_announce(base_url, test_request(), 0x1234, nil, allocator)
	thread.join(th)
	thread.destroy(th)
	net.close(listen)
	if testing.expect(t, err.kind == .None, "redirected live http announce failed") {
		testing.expect_value(t, len(resp.peers), 2)
		testing.expect_value(t, resp.interval, u64(30))
	}
	announce_response_destroy(&resp, allocator)
	tracker_error_destroy(&err, allocator)
	testing.expect(t, !server.failed, "http test server failed")
	testing.expect(t, strings.contains(transmute(string)server.requests[:], "GET /announce?"), "first request missing")
	testing.expect(t, strings.contains(transmute(string)server.requests[:], "GET /final HTTP/1.1"), "redirect target never requested")
	delete(server.requests)
	free(server, allocator)
}

// ---- live UDP fake tracker ----

Udp_Test_Server :: struct {
	socket:       net.UDP_Socket,
	failed:       bool,
	seen_connect: bool,
	seen_announce: bool,
	seen_scrape:  bool,
}

udp_test_server_thread :: proc(data: rawptr) {
	server := (^Udp_Test_Server)(data)
	_ = net.set_option(server.socket, net.Socket_Option.Receive_Timeout, 5 * time.Second)
	buf: [2048]u8
	for packet_index in 0 ..< 3 {
		_ = packet_index
		count, src, rerr := net.recv_udp(server.socket, buf[:])
		if rerr != nil || count < 16 {
			server.failed = true
			return
		}
		packet := buf[:count]
		action, _ := get_u32_be(packet, 8)
		transaction, _ := get_u32_be(packet, 12)
		reply: [64]u8
		reply_len := 0
		switch action {
		case 0:
			server.seen_connect = true
			put_u32_be(reply[:], 0, 0)
			put_u32_be(reply[:], 4, transaction)
			put_u64_be(reply[:], 8, 0x1122334455667788)
			reply_len = 16
		case 1:
			server.seen_announce = true
			put_u32_be(reply[:], 0, 1)
			put_u32_be(reply[:], 4, transaction)
			put_u32_be(reply[:], 8, 30)
			put_u32_be(reply[:], 12, 9)
			put_u32_be(reply[:], 16, 7)
			copy(reply[20:], []u8{192, 0, 2, 1, 0x1a, 0xe1})
			reply_len = 26
		case 2:
			server.seen_scrape = true
			put_u32_be(reply[:], 0, 2)
			put_u32_be(reply[:], 4, transaction)
			put_u32_be(reply[:], 8, 11)
			put_u32_be(reply[:], 12, 123)
			put_u32_be(reply[:], 16, 19)
			reply_len = 20
		case:
			server.failed = true
			return
		}
		_, serr := net.send_udp(server.socket, reply[:reply_len], src)
		if serr != nil {
			server.failed = true
			return
		}
	}
}

@(test)
test_live_udp_announce_and_scrape :: proc(t: ^testing.T) {
	allocator := context.allocator
	server := new(Udp_Test_Server, allocator)
	socket, serr := net.make_bound_udp_socket(net.IP4_Address{127, 0, 0, 1}, 0)
	if !testing.expect(t, serr == nil, "udp bind failed") {
		free(server, allocator)
		return
	}
	server.socket = socket
	ep, eperr := net.bound_endpoint(socket)
	if !testing.expect(t, eperr == nil, "udp bound endpoint failed") {
		net.close(socket)
		free(server, allocator)
		return
	}
	th := thread.create_and_start_with_data(rawptr(server), udp_test_server_thread)
	url_builder := strings.builder_make(allocator)
	strings.write_string(&url_builder, "udp://127.0.0.1:")
	write_u64_decimal(&url_builder, u64(ep.port))
	url := strings.to_string(url_builder)
	defer delete(url)
	client, open_err := udp_client_open(url, 3, allocator)
	if !testing.expect(t, open_err.kind == .None, "udp client open failed") {
		tracker_error_destroy(&open_err, allocator)
		net.close(socket)
		thread.join(th)
		thread.destroy(th)
		free(server, allocator)
		return
	}
	client.initial_wait = 2 * time.Second
	req := test_request()
	resp, aerr := udp_announce(&client, req, 0x1234, allocator)
	if testing.expect(t, aerr.kind == .None, "live udp announce failed") {
		testing.expect_value(t, len(resp.peers), 1)
		testing.expect_value(t, resp.interval, u64(30))
		if len(resp.peers) == 1 {
			addr4, is4 := resp.peers[0].address.(net.IP4_Address)
			testing.expect(t, is4 && addr4 == net.IP4_Address{192, 0, 2, 1} && resp.peers[0].port == 6881, "live udp peer mismatch")
		}
	}
	announce_response_destroy(&resp, allocator)
	tracker_error_destroy(&aerr, allocator)
	scrape_resp, serr2 := udp_scrape(&client, req.info_hash)
	if testing.expect(t, serr2.kind == .None, "live udp scrape failed") {
		testing.expect_value(t, scrape_resp.complete, u32(11))
		testing.expect_value(t, scrape_resp.downloaded, u32(123))
		testing.expect_value(t, scrape_resp.incomplete, u32(19))
	}
	tracker_error_destroy(&serr2, allocator)
	udp_client_destroy(&client, allocator)
	thread.join(th)
	thread.destroy(th)
	net.close(socket)
	testing.expect(t, !server.failed, "udp test server failed")
	testing.expect(t, server.seen_connect && server.seen_announce && server.seen_scrape, "udp server missed packets")
	free(server, allocator)
}
