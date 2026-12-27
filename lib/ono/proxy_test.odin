package ono

import "core:net"
import "core:testing"

// Tests of the client address: how addresses are read, which peers are trusted, and a forged header.

@(test)
test_ip_parse_is_strict :: proc(t: ^testing.T) {
	good := [?]string{"1.2.3.4", "0.0.0.0", "::1", "2001:db8::1", "fe80::1", "::"}
	for text in good {
		addr, ok := ip_parse(text)
		testing.expectf(t, ok && addr != nil, "%q must parse", text)
	}
	bad := [?]string{
		"", "1.2.3.4:80", "[::1]", "[::1]:80", " 1.2.3.4", "1.2.3.4 ", "1.2.3", "unknown", "1.2.3.4/8",
		"fe80::1%eth0", "1.2.3.256", "0x7f.0.0.1", "017.0.0.1", "_hidden", "1.2.3.4,5.6.7.8",
	}
	for text in bad {
		_, ok := ip_parse(text)
		testing.expectf(t, !ok, "%q must not parse", text)
	}
	mapped, ok := ip_parse("::ffff:1.2.3.4")
	v4, is4 := mapped.(net.IP4_Address)
	testing.expect(t, ok && is4 && v4 == net.IP4_Address{1, 2, 3, 4}, "a mapped address counts as IPv4")
	mapped, ok = ip_parse("::ffff:0102:0304")
	v4, is4 = mapped.(net.IP4_Address)
	testing.expect(t, ok && is4 && v4 == net.IP4_Address{1, 2, 3, 4}, "a mapped address in hex counts as IPv4")
}

@(test)
test_trusted_ranges :: proc(t: ^testing.T) {
	good := [?]string{"10.0.0.0/8", "10.1.2.3", "::1", "fd00::/8", "unix", "0.0.0.0/0", "::/0", "::ffff:10.0.0.0/104"}
	for text in good {
		_, _, ok := trusted_parse(text)
		testing.expectf(t, ok, "%q must be accepted", text)
	}
	bad := [?]string{"", "10.0.0.0/33", "::/129", "abc", "10.0.0.0/", "10.0.0.0/-1", "::ffff:10.0.0.0/64", "10.0.0.0/8/8", "1.2.3.4:80", "[::1]"}
	for text in bad {
		_, _, ok := trusted_parse(text)
		testing.expectf(t, !ok, "%q must be refused", text)
	}
	r8, _, _ := trusted_parse("10.0.0.0/8")
	in8, _ := ip_parse("10.200.1.1")
	out8, _ := ip_parse("11.0.0.1")
	v6, _ := ip_parse("::1")
	testing.expect(t, range_has(r8, in8) && !range_has(r8, out8) && !range_has(r8, v6), "10.0.0.0/8")
	r20, _, _ := trusted_parse("192.168.16.0/20")
	in20, _ := ip_parse("192.168.31.255")
	out20, _ := ip_parse("192.168.32.0")
	testing.expect(t, range_has(r20, in20) && !range_has(r20, out20), "a range that is not on a byte")
	r6, _, _ := trusted_parse("fd00::/8")
	in6, _ := ip_parse("fdff::1")
	out6, _ := ip_parse("fe00::1")
	testing.expect(t, range_has(r6, in6) && !range_has(r6, out6) && !range_has(r6, in8), "fd00::/8")
	rm, _, _ := trusted_parse("::ffff:10.0.0.0/104")
	testing.expect(t, range_has(rm, in8) && !range_has(rm, out8), "a mapped network is an IPv4 network")
}

@(test)
test_wrong_proxy_settings_are_an_app_error :: proc(t: ^testing.T) {
	bad := [?]App_Options{
		{trusted_proxies = []string{"nonsense"}},
		{trusted_proxies = []string{"127.0.0.1", "10.0.0.0/40"}},
		{proxy_header = "Bad Header"},
		{proxy_header = "X-A\r\nB"},
	}
	for opts, i in bad {
		app := app_init(Test_State, Test_State{}, opts)
		get(&app, "/x", core_ok)
		rs, err := start(&app, "127.0.0.1", 0, 1)
		testing.expectf(t, err == .Invalid && len(app_error(&app)) > 0, "case %d: %v", i, err)
		if err == .None {
			stop(&rs)
		}
		app_destroy(&app)
	}
}

@(private)
proxy_who :: proc(c: ^Ctx(Test_State)) -> Res {
	addr, ok := client_address(c)
	if !ok {
		return text(200, "unknown")
	}
	return text(200, net.address_to_string(addr, c.arena))
}

@(private)
proxy_ask :: proc(t: ^testing.T, opts: App_Options, extra: string, want: string, host := "127.0.0.1") {
	app := app_init(Test_State, Test_State{}, opts)
	defer app_destroy(&app)
	get(&app, "/who", proxy_who)
	rs, err := start(&app, host, 0, 1)
	if err != .None {
		testing.expectf(t, host != "127.0.0.1", "start failed: %v", err)
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/who", extra)
	expect_ok(t, &res, 200, want)
}

@(test)
test_client_address_ignores_the_header_of_an_untrusted_peer :: proc(t: ^testing.T) {
	forged := "X-Forwarded-For: 6.6.6.6\r\n"
	proxy_ask(t, App_Options{}, forged, "127.0.0.1")
	proxy_ask(t, App_Options{trusted_proxies = []string{"10.0.0.0/8", "::1"}}, forged, "127.0.0.1")
}

@(test)
test_client_address_walks_the_header_from_the_right :: proc(t: ^testing.T) {
	local := App_Options{trusted_proxies = []string{"127.0.0.0/8"}}
	proxy_ask(t, local, "X-Forwarded-For: 203.0.113.9\r\n", "203.0.113.9")
	// The attacker's own entry is on the left; the proxy added the right one.
	proxy_ask(t, local, "X-Forwarded-For: 1.1.1.1, 203.0.113.9\r\n", "203.0.113.9")
	chain := App_Options{trusted_proxies = []string{"127.0.0.1", "203.0.113.0/24"}}
	proxy_ask(t, chain, "X-Forwarded-For: 1.1.1.1, 6.6.6.6, 203.0.113.9\r\n", "6.6.6.6")
	proxy_ask(t, chain, "X-Forwarded-For: 203.0.113.7, 203.0.113.9\r\n", "203.0.113.7")
	// Two header lines count as one list.
	proxy_ask(t, local, "X-Forwarded-For: 1.1.1.1\r\nX-Forwarded-For: 127.0.0.9\r\n", "1.1.1.1")
	// Spaces and a mapped address.
	proxy_ask(t, local, "X-Forwarded-For:   ::ffff:9.9.9.9  \r\n", "9.9.9.9")
	proxy_ask(t, local, "x-forwarded-for: 5.5.5.5 ,127.0.0.2\r\n", "5.5.5.5")
}

@(test)
test_client_address_stops_at_a_bad_entry :: proc(t: ^testing.T) {
	local := App_Options{trusted_proxies = []string{"127.0.0.0/8"}}
	// The last entry cannot be read, so nothing before it is believed.
	proxy_ask(t, local, "X-Forwarded-For: 1.1.1.1, unknown\r\n", "127.0.0.1")
	proxy_ask(t, local, "X-Forwarded-For: 1.1.1.1, 2.2.2.2:80\r\n", "127.0.0.1")
	proxy_ask(t, local, "X-Forwarded-For: 127.0.0.5, garbage, 127.0.0.6\r\n", "127.0.0.6")
	proxy_ask(t, local, "X-Forwarded-For:\r\n", "127.0.0.1")
	proxy_ask(t, local, "", "127.0.0.1")
}

@(test)
test_client_address_with_another_proxy_header :: proc(t: ^testing.T) {
	opts := App_Options{trusted_proxies = []string{"127.0.0.1"}, proxy_header = "X-Real-IP"}
	proxy_ask(t, opts, "X-Real-IP: 8.8.4.4\r\nX-Forwarded-For: 1.1.1.1\r\n", "8.8.4.4")
	proxy_ask(t, opts, "X-Forwarded-For: 1.1.1.1\r\n", "127.0.0.1")
}

@(test)
test_client_address_of_a_mapped_peer_is_ipv4 :: proc(t: ^testing.T) {
	// "::" also serves IPv4 clients: their peer address is IPv4-mapped. A machine with no IPv6 skips this.
	proxy_ask(t, App_Options{}, "", "127.0.0.1", "::")
	proxy_ask(t, App_Options{trusted_proxies = []string{"127.0.0.0/8"}}, "X-Forwarded-For: 4.4.4.4\r\n", "4.4.4.4", "::")
}

@(test)
test_client_address_without_a_request :: proc(t: ^testing.T) {
	_, ok := client_address(nil)
	testing.expect(t, !ok, "nil request")
	r: Request
	_, ok = client_address(&r)
	testing.expect(t, !ok, "a request with no server")
}
