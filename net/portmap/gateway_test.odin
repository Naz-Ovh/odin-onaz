package portmap

// Gateway discovery parser fixtures, PCP-over-IPv6 encoding, IGDv2
// action selection, and a print-only live lookup. The parsers are
// portable, so these run on every OS; the live test only prints.

import "core:fmt"
import "core:net"
import "core:testing"

IP6_ZERO_HEX :: "00000000000000000000000000000000"

@(test)
test_parse_linux_ipv4_route_picks_lowest_metric :: proc(t: ^testing.T) {
	table := "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n" +
		"eth0\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\n" +
		"eth0\t0000A8C0\t00000000\t0001\t0\t0\t100\t00FFFFFF\t0\t0\t0\n" +
		"wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n" +
		"eth1\t00000000\t00000000\t0003\t0\t0\t10\t00000000\t0\t0\t0\n" +
		"eth2\t00000000\t0102A8C0\t0001\t0\t0\t5\t00000000\t0\t0\t0\n" +
		"garbage line\n" +
		"eth0\tZZZZZZZZ\t0100A8C0\t0003\t0\t0\t1\t00000000\t0\t0\t0\n" +
		"eth0\t00000000\t0100A8C0\n"
	gateway, metric, ok := parse_linux_ipv4_route(table)
	testing.expect(t, ok, "ipv4 default route should parse")
	testing.expect_value(t, gateway, net.IP4_Address{192, 168, 0, 1})
	testing.expect_value(t, metric, u32(100))
}

@(test)
test_parse_linux_ipv4_route_rejects_absent_and_malformed :: proc(t: ^testing.T) {
	_, _, ok_empty := parse_linux_ipv4_route("")
	testing.expect(t, !ok_empty, "empty table must have no default route")
	_, _, ok_header := parse_linux_ipv4_route("Iface\tDestination\tGateway\n")
	testing.expect(t, !ok_header, "header-only table must have no default route")
	malformed := "Iface\tDestination\n" +
		"eth0\t00000000\t0100A8C0\tXXXX\t0\t0\t100\t00000000\n" +
		"eth0\t00000000\t0100A8C0\t0003\t0\t0\tNaN\t00000000\n" +
		"eth0\t00000000\t0100A8C0\t0003\t0\t0\t1\tFFFFFFFF\n" +
		"\n\n"
	_, _, ok_bad := parse_linux_ipv4_route(malformed)
	testing.expect(t, !ok_bad, "malformed lines must not yield a default route")
}

@(test)
test_parse_linux_ipv6_route_picks_lowest_metric :: proc(t: ^testing.T) {
	table := "fe800000000000000000000000000000 40 " + IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " 00000000 00000001 00000000 00000001 eth0\n" +
		IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " 00 fe800000000000000000000000000001 00000400 00000001 00000000 00000003 eth0\n" +
		IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " 00 20010db8000000000000000000000001 00000200 00000001 00000000 00000003 eth0\n" +
		IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " ffffffff 00000001 00000000 00200200 lo\n" +
		"garbage\n" +
		"zzzz 00 " + IP6_ZERO_HEX + " 00 fe800000000000000000000000000001 00000100 00000001 00000000 00000003 eth0\n"
	gateway, metric, ok := parse_linux_ipv6_route(table)
	testing.expect(t, ok, "ipv6 default route should parse")
	expected, pok := net.parse_ip6_address("2001:db8::1")
	testing.expect(t, pok, "ipv6 literal should parse")
	testing.expect_value(t, gateway, expected)
	testing.expect_value(t, metric, u32(0x200))
}

@(test)
test_parse_linux_ipv6_route_rejects_absent_and_malformed :: proc(t: ^testing.T) {
	_, _, ok_empty := parse_linux_ipv6_route("")
	testing.expect(t, !ok_empty, "empty table must have no default route")
	malformed := IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " 00000100 00000001 00000000 00000003 eth0\n" +
		IP6_ZERO_HEX + " 10 " + IP6_ZERO_HEX + " 00 fe800000000000000000000000000001 00000100 00000001 00000000 00000003 eth0\n" +
		IP6_ZERO_HEX + " 00 " + IP6_ZERO_HEX + " 00 fe800000000000000000000000000001 nothex 00000001 00000000 00000003 eth0\n"
	_, _, ok_bad := parse_linux_ipv6_route(malformed)
	testing.expect(t, !ok_bad, "zero nexthop, nonzero prefix and bad metric must not match")
}

@(test)
test_pcp_ipv6_request_encoding :: proc(t: ^testing.T) {
	client6, cok := net.parse_ip6_address("2001:db8::2")
	testing.expect(t, cok, "ipv6 client literal should parse")
	external6, eok := net.parse_ip6_address("2001:db8::99")
	testing.expect(t, eok, "ipv6 external literal should parse")
	suggested := net.Endpoint{address = external6, port = 5555}
	request := pcp_request_ipv6(client6, pcp_test_nonce(), .Tcp, 6881, suggested, 3600)
	testing.expect_value(t, request[0], u8(2))
	testing.expect_value(t, request[1], u8(1))
	client_bytes := ip6_to_bytes(client6)
	testing.expect(t, equal_bytes(request[8:24], client_bytes[:]), "pcp ipv6 client bytes differ")
	nonce := pcp_test_nonce()
	testing.expect(t, equal_bytes(request[24:36], nonce[:]), "pcp ipv6 nonce differs")
	testing.expect_value(t, request[36], u8(6))
	internal_port, pok := get_u16_be(request[:], 40)
	testing.expect(t, pok, "pcp ipv6 internal port truncated")
	testing.expect_value(t, internal_port, u16(6881))
	external_port, xok := get_u16_be(request[:], 42)
	testing.expect(t, xok, "pcp ipv6 external port truncated")
	testing.expect_value(t, external_port, u16(5555))
	external_bytes := ip6_to_bytes(external6)
	testing.expect(t, equal_bytes(request[44:60], external_bytes[:]), "pcp ipv6 external bytes differ")
	v4_request := pcp_request(net.IP4_Address{192, 168, 0, 8}, pcp_test_nonce(), .Tcp, 6881, net.Endpoint{address = net.IP4_Any, port = 6881}, 3600)
	testing.expect_value(t, v4_request[18], u8(0xff))
	testing.expect_value(t, v4_request[19], u8(0xff))
	testing.expect_value(t, v4_request[23], u8(8))
}

@(test)
test_upnp_igd2_action_selection :: proc(t: ^testing.T) {
	allocator := context.allocator
	testing.expect(t, upnp_service_supports_any("urn:schemas-upnp-org:service:WANIPConnection:2"), "WANIPConnection:2 should support AddAny")
	testing.expect(t, !upnp_service_supports_any("urn:schemas-upnp-org:service:WANIPConnection:1"), "WANIPConnection:1 must not support AddAny")
	testing.expect(t, !upnp_service_supports_any("urn:schemas-upnp-org:service:WANPPPConnection:1"), "WANPPPConnection:1 must not support AddAny")
	client6, cok := net.parse_ip6_address("2001:db8::5")
	testing.expect(t, cok, "ipv6 client literal should parse")
	any_action, any_args, any_err := upnp_mapping_action_for(SUPPORTED_SERVICE_TYPES[0], .Udp, net.Address(client6), 6881, 0, 3600, allocator)
	testing.expect(t, any_err.kind == .None, "AddAny action should build")
	testing.expect_value(t, any_action, "AddAnyPortMapping")
	testing.expect(t, any_args != "", "AddAny args missing")
	delete(any_args, allocator)
	v1_action, v1_args, v1_err := upnp_mapping_action_for(SUPPORTED_SERVICE_TYPES[1], .Tcp, net.Address(net.IP4_Loopback), 6881, 7777, 3600, allocator)
	testing.expect(t, v1_err.kind == .None, "AddPortMapping action should build")
	testing.expect_value(t, v1_action, "AddPortMapping")
	delete(v1_args, allocator)
	del_action, del_args, del_err := upnp_mapping_action_for(SUPPORTED_SERVICE_TYPES[0], .Tcp, net.Address(client6), 6881, 0, 0, allocator)
	testing.expect(t, del_err.kind == .None, "delete action should build")
	testing.expect_value(t, del_action, "DeletePortMapping")
	delete(del_args, allocator)
}

@(test)
test_upnp_specific_mapping_build_and_parse :: proc(t: ^testing.T) {
	allocator := context.allocator
	action, arguments, aerr := upnp_specific_mapping_action(.Tcp, 54321, allocator)
	testing.expect(t, aerr.kind == .None, "specific mapping action should build")
	testing.expect_value(t, action, "GetSpecificPortMappingEntry")
	// The builder keeps the mapping argument shape used for deletes.
	testing.expect(t, arguments != "", "specific mapping args missing")
	delete(arguments, allocator)
	body := "<s:Envelope xmlns:s='http://schemas.xmlsoap.org/soap/envelope/'><s:Body><u:GetSpecificPortMappingEntryResponse xmlns:u='urn:schemas-upnp-org:service:WANIPConnection:2'><NewInternalPort>6881</NewInternalPort><NewInternalClient>2001:db8::5</NewInternalClient><NewEnabled>1</NewEnabled><NewPortMappingDescription>FDM BitTorrent</NewPortMappingDescription><NewLeaseDuration>3600</NewLeaseDuration></u:GetSpecificPortMappingEntryResponse></s:Body></s:Envelope>"
	mapping, perr := parse_upnp_specific_mapping_response(body, allocator)
	testing.expect(t, perr.kind == .None, "specific mapping response should parse")
	testing.expect_value(t, mapping.internal_port, u16(6881))
	testing.expect(t, mapping.enabled, "specific mapping should be enabled")
	testing.expect_value(t, mapping.lease_duration, u32(3600))
	client6, cok := net.parse_ip6_address("2001:db8::5")
	testing.expect(t, cok, "ipv6 client literal should parse")
	testing.expect(t, upnp_specific_mapping_matches(mapping, net.Address(client6), 6881), "specific mapping should match its entry")
	testing.expect(t, !upnp_specific_mapping_matches(mapping, net.Address(client6), 6882), "specific mapping must not match another port")
	upnp_specific_mapping_destroy(&mapping, allocator)
	bad, berr := parse_upnp_specific_mapping_response("<root><NewInternalPort>6881</NewInternalPort></root>", allocator)
	testing.expect(t, berr.kind != .None, "missing internal client must fail")
	upnp_specific_mapping_destroy(&bad, allocator)
	port_body := "<root><NewExternalPort>54321</NewExternalPort></root>"
	assigned, aok := parse_upnp_external_port(port_body, allocator)
	testing.expect(t, aok, "assigned external port should parse")
	testing.expect_value(t, assigned, u16(54321))
	_, nok := parse_upnp_external_port("<root/>", allocator)
	testing.expect(t, !nok, "missing external port must not parse")
}

@(test)
test_live_gateway_lookup_prints :: proc(t: ^testing.T) {
	info, err := discover_gateways()
	if err.kind != .None {
		fmt.printfln("portmap live gateway: error %s", err.message)
		portmap_error_destroy(&err)
		return
	}
	fmt.printfln("portmap live gateway: ipv4=%v has_ipv4=%v ipv6=%v has_ipv6=%v", info.ipv4, info.has_ipv4, info.ipv6, info.has_ipv6)
}
