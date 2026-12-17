package portmap

// Ported Rust unit tests (wire_tests, xml_tests, upnp_tests, udp_tests)
// plus loopback UDP/TCP round-trips. No test needs the internet: fake
// routers run on thread-bound loopback sockets.

import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

pcp_test_nonce :: proc() -> [12]u8 {
	nonce: [12]u8
	for i in 0 ..< 12 {
		nonce[i] = 7
	}
	return nonce
}

pcp_test_reply :: proc() -> [60]u8 {
	external := net.Endpoint{address = net.IP4_Address{203, 0, 113, 8}, port = 5555}
	reply := pcp_request(net.IP4_Loopback, pcp_test_nonce(), .Tcp, 6881, external, 3600)
	reply[1] |= 128
	return reply
}

@(test)
test_pcp_packet_layout_and_response :: proc(t: ^testing.T) {
	reply := pcp_test_reply()
	testing.expect(t, equal_bytes(reply[:8], []u8{2, 129, 0, 0, 0, 0, 14, 16}), "pcp header bytes differ")
	nonce := pcp_test_nonce()
	testing.expect(t, equal_bytes(reply[24:36], nonce[:]), "pcp nonce bytes differ")
	testing.expect_value(t, reply[36], u8(6))
	result := pcp_reply_decode(reply[:], nonce, .Tcp, 6881)
	testing.expect(t, result.matched, "pcp reply should match")
	testing.expect(t, result.err.kind == .None, "pcp reply should decode")
	expected := net.Endpoint{address = net.IP4_Address{203, 0, 113, 8}, port = 5555}
	testing.expect(t, result.lease.external == expected, "pcp external endpoint differs")
	testing.expect_value(t, result.lease.lifetime, u32(3600))
}

@(test)
test_pcp_rejects_wrong_mapping_and_reports_failures :: proc(t: ^testing.T) {
	reply := pcp_test_reply()
	nonce := pcp_test_nonce()
	wrong_nonce: [12]u8
	for i in 0 ..< 12 {
		wrong_nonce[i] = 8
	}
	testing.expect(t, !pcp_reply_decode(reply[:], wrong_nonce, .Tcp, 6881).matched, "wrong nonce must be ignored")
	testing.expect(t, !pcp_reply_decode(reply[:], nonce, .Udp, 6881).matched, "wrong protocol must be ignored")
	testing.expect(t, !pcp_reply_decode(reply[:], nonce, .Tcp, 80).matched, "wrong port must be ignored")
	reply[3] = 2
	result := pcp_reply_decode(reply[:], nonce, .Tcp, 6881)
	testing.expect(t, result.matched, "error reply should match")
	testing.expect(t, strings.contains(result.err.message, "Not authorized"), "pcp error text differs")
	testing.expect_value(t, result.result_code, u32(2))
}

@(test)
test_pcp_all_truncations_never_succeed :: proc(t: ^testing.T) {
	reply := pcp_test_reply()
	nonce := pcp_test_nonce()
	for size in 0 ..< 60 {
		result := pcp_reply_decode(reply[:size], nonce, .Tcp, 6881)
		if result.matched {
			testing.expect(t, result.err.kind != .None, "truncated pcp reply must not succeed")
		}
	}
	extended := make([]u8, 61)
	copy(extended, reply[:])
	result := pcp_reply_decode(extended, nonce, .Tcp, 6881)
	testing.expect(t, result.matched, "extended reply should match")
	testing.expect(t, result.err.kind != .None, "extended pcp reply must fail")
	delete(extended)
}

@(test)
test_pcp_ipv6_response_and_delete :: proc(t: ^testing.T) {
	reply := pcp_test_reply()
	addr6, ok6 := net.parse_ip6_address("2001:db8::5")
	testing.expect(t, ok6, "ipv6 literal should parse")
	bytes6 := ip6_to_bytes(addr6)
	copy(reply[44:60], bytes6[:])
	result := pcp_reply_decode(reply[:], pcp_test_nonce(), .Tcp, 6881)
	testing.expect(t, result.lease.external.address == net.Address(addr6), "pcp ipv6 external differs")
	testing.expect_value(t, result.lease.external.port, 5555)
	suggested := net.Endpoint{address = net.IP4_Any, port = 6881}
	request := pcp_request(net.IP4_Loopback, pcp_test_nonce(), .Udp, 6881, suggested, 0)
	testing.expect(t, equal_bytes(request[4:8], []u8{0, 0, 0, 0}), "delete lifetime must be zero")
	testing.expect_value(t, request[36], u8(17))
}

@(test)
test_natpmp_golden_packets :: proc(t: ^testing.T) {
	request := natpmp_request(.Udp, 6881, 5555, 3600)
	testing.expect(t, request == [12]u8{0, 1, 0, 0, 26, 225, 21, 179, 0, 0, 14, 16}, "nat-pmp request differs")
	address_reply := [12]u8{0, 128, 0, 0, 0, 0, 0, 1, 203, 0, 113, 9}
	address_result := natpmp_address_decode(address_reply[:])
	testing.expect(t, address_result.matched && address_result.err.kind == .None, "nat-pmp address should decode")
	testing.expect(t, address_result.address == net.IP4_Address{203, 0, 113, 9}, "nat-pmp address differs")
	reply := [16]u8{0, 130, 0, 0, 0, 0, 0, 1, 26, 225, 21, 179, 0, 0, 14, 16}
	result := natpmp_reply_decode(reply[:], .Tcp, 6881, net.IP4_Loopback)
	testing.expect(t, result.matched && result.err.kind == .None, "nat-pmp reply should decode")
	testing.expect_value(t, result.lease.external.port, 5555)
	testing.expect_value(t, result.lease.lifetime, u32(3600))
	testing.expect(t, !natpmp_reply_decode(reply[:], .Tcp, 80, net.IP4_Loopback).matched, "wrong port must be ignored")
	testing.expect(t, !natpmp_reply_decode(reply[:], .Udp, 6881, net.IP4_Loopback).matched, "wrong protocol must be ignored")
	for length in 0 ..< 16 {
		truncated := natpmp_reply_decode(reply[:length], .Tcp, 6881, net.IP4_Loopback)
		if truncated.matched {
			testing.expect(t, truncated.err.kind != .None, "truncated nat-pmp reply must not succeed")
		}
	}
}

@(test)
test_natpmp_failures_and_address_truncation :: proc(t: ^testing.T) {
	denied := [8]u8{0, 128, 0, 2, 0, 0, 0, 1}
	result := natpmp_address_decode(denied[:])
	testing.expect(t, result.matched, "denied address reply should match")
	testing.expect(t, strings.contains(result.err.message, "Not authorized"), "nat-pmp error text differs")
	short := [8]u8{0, 128, 0, 0, 0, 0, 0, 1}
	short_result := natpmp_address_decode(short[:])
	testing.expect(t, short_result.matched && short_result.err.kind != .None, "short address reply must fail")
	request := natpmp_request(.Tcp, 6881, 0, 0)
	testing.expect(t, equal_bytes(request[6:], []u8{0, 0, 0, 0, 0, 0}), "delete request tail must be zero")
}

@(test)
test_xml_namespaces_entities_and_attribute_brackets :: proc(t: ^testing.T) {
	root, err := xml_parse("<?xml version='1.0'?><!-- comment --><s:Body a='>'><u:Value>A&amp;B&#x20;&#67;</u:Value></s:Body>")
	testing.expect(t, err.kind == .None, "xml should parse")
	defer xml_destroy(root)
	node_found, ok := xml_find(&root, "Value")
	testing.expect(t, ok, "Value node missing")
	if ok {
		value, verr := xml_value(node_found^)
		testing.expect(t, verr.kind == .None, "xml value should unescape")
		testing.expect_value(t, value, "A&B C")
		delete(value)
	}
}

@(test)
test_xml_malformed_and_unsafe :: proc(t: ^testing.T) {
	cases := [8]string{
		"",
		"<a>",
		"<a></b>",
		"<a/><b/>",
		"<!DOCTYPE a><a/>",
		"<a x='></a>",
		"<a><!--unfinished",
		"<a>&external;</a>",
	}
	for xml in cases {
		root, err := xml_parse(xml)
		succeeded := err.kind == .None
		if succeeded {
			value, verr := xml_value(root)
			if verr.kind == .None {
				delete(value)
				testing.expect(t, false, "malformed xml must not succeed")
			}
			xml_destroy(root)
		}
	}
}

@(test)
test_xml_limits_and_all_truncations :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	deep_open := strings.repeat("<a>", 33, context.temp_allocator)
	deep_close := strings.repeat("</a>", 33, context.temp_allocator)
	deep, _ := strings.concatenate([]string{deep_open, deep_close}, context.temp_allocator)
	_, deep_err := xml_parse(deep)
	testing.expect(t, deep_err.kind != .None, "deep xml must fail")
	many_inner := strings.repeat("<b/>", XML_MAX_NODES, context.temp_allocator)
	many, _ := strings.concatenate([]string{"<a>", many_inner, "</a>"}, context.temp_allocator)
	_, many_err := xml_parse(many)
	testing.expect(t, many_err.kind != .None, "node limit xml must fail")
	huge := strings.repeat("a", XML_MAX_BYTES + 1, context.temp_allocator)
	_, huge_err := xml_parse(huge)
	testing.expect(t, huge_err.kind != .None, "oversized xml must fail")
	document := "<root><value>data</value></root>"
	for length in 0 ..< len(document) {
		root, err := xml_parse(document[:length])
		testing.expect(t, err.kind != .None, "truncated xml must fail")
		if err.kind == .None {
			xml_destroy(root)
		}
	}
}

@(test)
test_xml_rejects_invalid_numeric_entity :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	cases := [4]string{"&#0;", "&#xD800;", "&#999999999999999999999;", "&amp"}
	for value_text in cases {
		doc, _ := strings.concatenate([]string{"<a>", value_text, "</a>"}, context.temp_allocator)
		root, err := xml_parse(doc)
		testing.expect(t, err.kind == .None, "entity xml should parse structurally")
		if err.kind == .None {
			value, verr := xml_value(root)
			testing.expect(t, verr.kind != .None, "invalid entity must fail")
			delete(value)
			xml_destroy(root)
		}
	}
}

@(test)
test_ssdp_location_and_invalid_targets :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	gateway := net.IP4_Address{192, 168, 1, 1}
	response := "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nEXT:\r\nLOCATION: http://192.168.1.1:5000/rootDesc.xml\r\nSERVER: Router UPnP/1.0\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"
	location, err := parse_ssdp_location(response, gateway)
	testing.expect(t, err.kind == .None, "ssdp location should parse")
	testing.expect_value(t, location, "http://192.168.1.1:5000/rootDesc.xml")
	delete(location)
	bad_locations := [4]string{
		"http://example.com/x",
		"file:///secret",
		"http://192.168.1.1@evil.invalid/",
		"http://192.168.1.1/#fragment",
	}
	for bad in bad_locations {
		doc, _ := strings.concatenate([]string{"HTTP/1.1 200 OK\r\nLocation: ", bad, "\r\n\r\n"}, context.temp_allocator)
		_, lerr := parse_ssdp_location(doc, gateway, context.temp_allocator)
		testing.expect(t, lerr.kind != .None, "invalid ssdp target must fail")
	}
	duplicate := "HTTP/1.1 200\r\nLocation: http://192.168.1.1/\r\nLocation: http://192.168.1.1/\r\n\r\n"
	_, derr := parse_ssdp_location(duplicate, gateway, context.temp_allocator)
	testing.expect(t, derr.kind != .None, "duplicate ssdp location must fail")
}

@(test)
test_igd_service_descriptions :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	allocator := context.allocator
	for service in SUPPORTED_SERVICE_TYPES {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "<?xml version=\"1.0\"?><root xmlns=\"urn:schemas-upnp-org:device-1-0\"><device><deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType><deviceList><device><serviceList><service><serviceType>")
		strings.write_string(&b, service)
		strings.write_string(&b, "</serviceType><serviceId>urn:upnp-org:serviceId:WANIPConn1</serviceId><controlURL>/upnp/control/WANIPConn1?x=1&amp;y=2</controlURL><eventSubURL>/event</eventSubURL></service></serviceList></device></deviceList></device></root>")
		description := strings.to_string(b)
		desc, err := parse_igd_description(description, allocator)
		testing.expect(t, err.kind == .None, "igd description should parse")
		testing.expect_value(t, desc.service_type, service)
		testing.expect_value(t, desc.control_raw, "/upnp/control/WANIPConn1?x=1&y=2")
		igd_description_destroy(&desc, allocator)
		strings.builder_destroy(&b)
	}
}

@(test)
test_soap_add_delete_and_external_bodies :: proc(t: ^testing.T) {
	allocator := context.allocator
	action, arguments, err := upnp_mapping_action(.Tcp, net.IP4_Address{192, 168, 1, 8}, 6881, 7777, 3600, allocator)
	testing.expect(t, err.kind == .None, "mapping action should build")
	testing.expect_value(t, action, "AddPortMapping")
	expected_parts := [5]string{
		"<NewProtocol>TCP</NewProtocol>",
		"<NewExternalPort>7777</NewExternalPort>",
		"<NewInternalPort>6881</NewInternalPort>",
		"<NewInternalClient>192.168.1.8</NewInternalClient>",
		"<NewLeaseDuration>3600</NewLeaseDuration>",
	}
	for part in expected_parts {
		testing.expect(t, strings.contains(arguments, part), "soap arguments missing expected element")
	}
	envelope, env_err := soap_envelope(SUPPORTED_SERVICE_TYPES[0], action, arguments, allocator)
	testing.expect(t, env_err.kind == .None, "soap envelope should build")
	root, perr := xml_parse(envelope, allocator)
	testing.expect(t, perr.kind == .None, "soap envelope should parse")
	if perr.kind == .None {
		_, ok := xml_find(&root, action)
		testing.expect(t, ok, "soap action element missing")
		xml_destroy(root, allocator)
	}
	delete(envelope, allocator)
	delete(arguments, allocator)
	del_action, del_args, del_err := upnp_mapping_action(.Udp, net.IP4_Loopback, 6881, 7777, 0, allocator)
	testing.expect(t, del_err.kind == .None, "delete action should build")
	testing.expect_value(t, del_action, "DeletePortMapping")
	testing.expect(t, !strings.contains(del_args, "NewInternalPort"), "delete must omit internal port")
	testing.expect(t, strings.contains(del_args, "<NewProtocol>UDP</NewProtocol>"), "delete must name UDP")
	delete(del_args, allocator)
	ext_envelope, _ := soap_envelope(SUPPORTED_SERVICE_TYPES[0], "GetExternalIPAddress", "", allocator)
	ext_root, ext_err := xml_parse(ext_envelope, allocator)
	testing.expect(t, ext_err.kind == .None, "external ip envelope should parse")
	if ext_err.kind == .None {
		_, ok := xml_find(&ext_root, "GetExternalIPAddress")
		testing.expect(t, ok, "GetExternalIPAddress element missing")
		xml_destroy(ext_root, allocator)
	}
	delete(ext_envelope, allocator)
}

// ---- loopback UDP fake routers ----

recv_nonempty_udp :: proc(socket: net.UDP_Socket, packet: []u8) -> (count: int, source: net.Endpoint, ok: bool) {
	for {
		n, src, rerr := net.recv_udp(socket, packet)
		if rerr != nil {
			return 0, {}, false
		}
		if n > 0 {
			return n, src, true
		}
	}
}

Pcp_Test_Server :: struct {
	socket:    net.UDP_Socket,
	lifetimes: [2]u32,
	failed:    bool,
}

pcp_test_server_thread :: proc(data: rawptr) {
	server := (^Pcp_Test_Server)(data)
	_ = net.set_option(server.socket, net.Socket_Option.Receive_Timeout, 5 * time.Second)
	packet: [128]u8
	for index in 0 ..< 2 {
		expected := server.lifetimes[index]
		count, source, ok := recv_nonempty_udp(server.socket, packet[:])
		if !ok || count != 60 {
			server.failed = true
			return
		}
		lifetime, lok := get_u32_be(packet[:count], 4)
		if !lok || lifetime != expected {
			server.failed = true
			return
		}
		packet[1] |= 128
		mapped := ipv4_mapped_bytes(net.IP4_Address{203, 0, 113, 1})
		copy(packet[44:60], mapped[:])
		packet[24] = packet[24] ~ 1
		if _, serr := net.send_udp(server.socket, packet[:count], source); serr != nil {
			server.failed = true
			return
		}
		packet[24] = packet[24] ~ 1
		if lifetime == 0 {
			put_u32_be(packet[:], 4, 3600)
			if _, serr := net.send_udp(server.socket, packet[:count], source); serr != nil {
				server.failed = true
				return
			}
			put_u32_be(packet[:], 4, 0)
		}
		if _, serr := net.send_udp(server.socket, packet[:count], source); serr != nil {
			server.failed = true
			return
		}
	}
}

@(test)
test_loopback_pcp_map_and_delete :: proc(t: ^testing.T) {
	allocator := context.allocator
	server := new(Pcp_Test_Server, allocator)
	server.lifetimes = {3600, 0}
	socket, serr := net.make_bound_udp_socket(net.IP4_Loopback, 0)
	if !testing.expect(t, serr == nil, "udp bind failed") {
		free(server, allocator)
		return
	}
	server.socket = socket
	router, eperr := net.bound_endpoint(socket)
	if !testing.expect(t, eperr == nil, "udp endpoint failed") {
		net.close(socket)
		free(server, allocator)
		return
	}
	th := thread.create_and_start_with_data(rawptr(server), pcp_test_server_thread)
	client, oerr := udp_client_open(router, .Pcp, net.IP4_Loopback, allocator)
	testing.expect(t, oerr.kind == .None, "pcp client open failed")
	suggested := net.Endpoint{address = net.IP4_Any, port = 6881}
	for lifetime in server.lifetimes {
		lease, merr := udp_client_map(&client, .Tcp, 6881, suggested, lifetime)
		testing.expect(t, merr.kind == .None, "pcp map failed")
		testing.expect_value(t, lease.lifetime, lifetime)
		ip4, is4 := lease.external.address.(net.IP4_Address)
		testing.expect(t, is4 && ip4 == net.IP4_Address{203, 0, 113, 1}, "pcp external ip differs")
	}
	thread.join(th)
	thread.destroy(th)
	net.close(socket)
	udp_client_destroy(&client, allocator)
	portmap_error_destroy(&oerr, allocator)
	testing.expect(t, !server.failed, "pcp fake router failed")
	free(server, allocator)
}

Natpmp_Test_Server :: struct {
	socket:    net.UDP_Socket,
	lifetimes: [2]u32,
	failed:    bool,
}

natpmp_test_server_thread :: proc(data: rawptr) {
	server := (^Natpmp_Test_Server)(data)
	_ = net.set_option(server.socket, net.Socket_Option.Receive_Timeout, 5 * time.Second)
	packet: [128]u8
	count, source, ok := recv_nonempty_udp(server.socket, packet[:])
	if !ok || count != 2 || packet[0] != 0 || packet[1] != 0 {
		server.failed = true
		return
	}
	address_reply := [12]u8{0, 128, 0, 0, 0, 0, 0, 1, 203, 0, 113, 8}
	if _, serr := net.send_udp(server.socket, address_reply[:], source); serr != nil {
		server.failed = true
		return
	}
	for index in 0 ..< 2 {
		expected := server.lifetimes[index]
		mcount, msource, mok := recv_nonempty_udp(server.socket, packet[:])
		if !mok || mcount != 12 || packet[1] != 1 {
			server.failed = true
			return
		}
		lifetime, lok := get_u32_be(packet[:], 8)
		if !lok || lifetime != expected {
			server.failed = true
			return
		}
		reply := [16]u8{0, 129, 0, 0, 0, 0, 0, 1, 26, 225, 26, 225, 0, 0, 0, 0}
		put_u32_be(reply[:], 12, expected)
		if _, serr := net.send_udp(server.socket, reply[:], msource); serr != nil {
			server.failed = true
			return
		}
	}
}

@(test)
test_loopback_natpmp_map_and_delete :: proc(t: ^testing.T) {
	allocator := context.allocator
	server := new(Natpmp_Test_Server, allocator)
	server.lifetimes = {3600, 0}
	socket, serr := net.make_bound_udp_socket(net.IP4_Loopback, 0)
	if !testing.expect(t, serr == nil, "udp bind failed") {
		free(server, allocator)
		return
	}
	server.socket = socket
	router, eperr := net.bound_endpoint(socket)
	if !testing.expect(t, eperr == nil, "udp endpoint failed") {
		net.close(socket)
		free(server, allocator)
		return
	}
	th := thread.create_and_start_with_data(rawptr(server), natpmp_test_server_thread)
	client, oerr := udp_client_open(router, .Nat_Pmp, net.IP4_Loopback, allocator)
	testing.expect(t, oerr.kind == .None, "nat-pmp client open failed")
	aerr := udp_client_address(&client)
	testing.expect(t, aerr.kind == .None, "nat-pmp address failed")
	testing.expect(t, client.public_ip == net.IP4_Address{203, 0, 113, 8}, "nat-pmp public ip differs")
	suggested := net.Endpoint{address = net.IP4_Any, port = 6881}
	for lifetime in server.lifetimes {
		lease, merr := udp_client_map(&client, .Udp, 6881, suggested, lifetime)
		testing.expect(t, merr.kind == .None, "nat-pmp map failed")
		testing.expect_value(t, lease.lifetime, lifetime)
		ip4, is4 := lease.external.address.(net.IP4_Address)
		testing.expect(t, is4 && ip4 == net.IP4_Address{203, 0, 113, 8}, "nat-pmp external ip differs")
		testing.expect_value(t, lease.external.port, 6881)
	}
	thread.join(th)
	thread.destroy(th)
	net.close(socket)
	udp_client_destroy(&client, allocator)
	portmap_error_destroy(&oerr, allocator)
	portmap_error_destroy(&aerr, allocator)
	testing.expect(t, !server.failed, "nat-pmp fake router failed")
	free(server, allocator)
}

// ---- loopback SOAP server ----

Soap_Test_Server :: struct {
	listen:  net.TCP_Socket,
	status:  u16,
	body:    string,
	request: [dynamic]u8,
	failed:  bool,
}

soap_request_complete :: proc(request: []u8) -> bool {
	text := transmute(string)request
	head_end := strings.index(text, "\r\n\r\n")
	if head_end < 0 {
		return false
	}
	head := text[:head_end]
	cl := strings.index(head, "Content-Length:")
	if cl < 0 {
		return false
	}
	rest := head[cl + len("Content-Length:"):]
	line_end := strings.index(rest, "\r\n")
	if line_end < 0 {
		line_end = len(rest)
	}
	value_text := strings.trim_space(rest[:line_end])
	length, ok := parse_u32_decimal(value_text)
	if !ok {
		return false
	}
	return len(request) >= head_end + 4 + int(length)
}

soap_test_server_thread :: proc(data: rawptr) {
	server := (^Soap_Test_Server)(data)
	client_sock, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client_sock)
	_ = net.set_option(client_sock, net.Socket_Option.Receive_Timeout, 5 * time.Second)
	buf: [4096]u8
	for {
		n, rerr := net.recv_tcp(client_sock, buf[:])
		if rerr != nil || n == 0 {
			server.failed = true
			return
		}
		for i in 0 ..< n {
			append(&server.request, buf[i])
		}
		if soap_request_complete(server.request[:]) {
			break
		}
	}
	b := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "HTTP/1.1 ")
	write_decimal_to_builder(&b, u64(server.status))
	strings.write_string(&b, " Response\r\nContent-Length: ")
	write_decimal_to_builder(&b, u64(len(server.body)))
	strings.write_string(&b, "\r\nConnection: close\r\n\r\n")
	strings.write_string(&b, server.body)
	response := transmute([]byte)strings.to_string(b)
	sent := 0
	for sent < len(response) {
		n, serr := net.send_tcp(client_sock, response[sent:])
		if serr != nil || n <= 0 {
			server.failed = true
			return
		}
		sent += n
	}
}

start_soap_test_server :: proc(t: ^testing.T, status: u16, body: string) -> (server: ^Soap_Test_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Soap_Test_Server, allocator)
	server.status = status
	server.body = body
	server.request = make([dynamic]u8, 0, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "soap listen failed") {
		testing.fail_now(t, "soap listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "soap endpoint failed") {
		testing.fail_now(t, "soap endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), soap_test_server_thread)
	url_builder := strings.builder_make(allocator)
	strings.write_string(&url_builder, "http://127.0.0.1:")
	write_decimal_to_builder(&url_builder, u64(ep.port))
	base_url = strings.to_string(url_builder)
	return server, base_url, th
}

stop_soap_test_server :: proc(t: ^testing.T, server: ^Soap_Test_Server, th: ^thread.Thread, base_url: string) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "soap fake router failed")
	delete(server.request)
	free(server, context.allocator)
	delete(base_url, context.allocator)
}

make_soap_test_client :: proc(t: ^testing.T, base_url: string) -> Upnp_Client {
	allocator := context.allocator
	control_url, cerr := strings.concatenate([]string{base_url, "/control"}, allocator)
	if cerr != nil {
		testing.fail_now(t, "control url allocation failed")
	}
	service_type, serr := strings.clone(SUPPORTED_SERVICE_TYPES[1], allocator)
	if serr != nil {
		testing.fail_now(t, "service type allocation failed")
	}
	return Upnp_Client{
		control_url = control_url,
		service_type = service_type,
		local_ip = net.IP4_Loopback,
		external_ip = net.IP4_Address{203, 0, 113, 1},
		open = true,
		allocator = allocator,
	}
}

@(test)
test_soap_loopback_sends_and_parses_success :: proc(t: ^testing.T) {
	body := "<s:Envelope xmlns:s='http://schemas.xmlsoap.org/soap/envelope/'><s:Body><u:AddPortMappingResponse xmlns:u='urn:schemas-upnp-org:service:WANIPConnection:1'/></s:Body></s:Envelope>"
	server, base_url, th := start_soap_test_server(t, 200, body)
	client := make_soap_test_client(t, base_url)
	lease, merr := upnp_client_map(&client, .Tcp, 6881, 7777, 3600)
	testing.expect(t, merr.kind == .None, "soap map failed")
	testing.expect_value(t, lease.external.port, 7777)
	request, _ := strings.clone(transmute(string)server.request[:])
	stop_soap_test_server(t, server, th, base_url)
	testing.expect(t, strings.has_prefix(request, "POST /control HTTP/1.1\r\n"), "soap request line differs")
	testing.expect(t, strings.contains(request, "SOAPAction: \"urn:schemas-upnp-org:service:WANIPConnection:1#AddPortMapping\""), "soap action header differs")
	delete(request)
	upnp_client_destroy(&client)
	portmap_error_destroy(&merr)
}

@(test)
test_soap_loopback_preserves_router_fault :: proc(t: ^testing.T) {
	body := "<s:Envelope><s:Body><s:Fault><detail><UPnPError><errorCode>718</errorCode><errorDescription>ConflictInMappingEntry</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>"
	server, base_url, th := start_soap_test_server(t, 500, body)
	client := make_soap_test_client(t, base_url)
	_, merr := upnp_client_map(&client, .Udp, 6881, 7777, 3600)
	testing.expect(t, merr.kind == .Router, "soap fault must be a router error")
	testing.expect(t, strings.contains(merr.message, "ConflictInMappingEntry"), "soap fault text differs")
	testing.expect_value(t, merr.code, u32(718))
	stop_soap_test_server(t, server, th, base_url)
	upnp_client_destroy(&client)
	portmap_error_destroy(&merr)
}