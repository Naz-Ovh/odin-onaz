package dns

import "core:net"
import "core:testing"
import "core:time"

@(test)
test_parse_resolv_conf_fields :: proc(t: ^testing.T) {
	text := "# comment\n" +
		"nameserver 192.0.2.53\n" +
		"nameserver 2001:db8::53 # trailing comment\n" +
		"search corp.example. example.com\n" +
		"options ndots:2 timeout:3 attempts:4 edns0 single-request\n" +
		"domain final.example\n"
	cfg, err := parse_resolv_conf(text)
	testing.expect_value(t, err, Error.None)
	defer config_destroy(&cfg)
	testing.expect_value(t, len(cfg.nameservers), 2)
	testing.expect_value(t, cfg.nameservers[0], net.Endpoint{address = net.IP4_Address{192, 0, 2, 53}, port = 53})
	testing.expect_value(t, cfg.nameservers[1], net.Endpoint{address = net.IP6_Address{0x2001, 0xdb8, 0, 0, 0, 0, 0, 0x53}, port = 53})
	// domain replaces the earlier search list
	testing.expect_value(t, len(cfg.search), 1)
	testing.expect_value(t, cfg.search[0], "final.example")
	testing.expect_value(t, cfg.ndots, 2)
	testing.expect_value(t, cfg.timeout, 3 * time.Second)
	testing.expect_value(t, cfg.attempts, 4)
}

@(test)
test_parse_resolv_conf_defaults_and_clamps :: proc(t: ^testing.T) {
	cfg, err := parse_resolv_conf("")
	testing.expect_value(t, err, Error.None)
	defer config_destroy(&cfg)
	testing.expect_value(t, len(cfg.nameservers), 0)
	testing.expect_value(t, cfg.ndots, DEFAULT_NDOTS)
	testing.expect_value(t, cfg.timeout, DEFAULT_TIMEOUT)
	testing.expect_value(t, cfg.attempts, DEFAULT_ATTEMPTS)

	cfg2, err2 := parse_resolv_conf("nameserver 198.51.100.1\noptions ndots:99 timeout:0 attempts:99\n")
	testing.expect_value(t, err2, Error.None)
	defer config_destroy(&cfg2)
	testing.expect_value(t, cfg2.ndots, 15)
	testing.expect_value(t, cfg2.timeout, time.Second)
	testing.expect_value(t, cfg2.attempts, 5)

	cfg3, err3 := parse_resolv_conf("nameserver not-an-address\nsearch example.org\n")
	testing.expect_value(t, err3, Error.None)
	defer config_destroy(&cfg3)
	testing.expect_value(t, len(cfg3.nameservers), 0)
	testing.expect_value(t, len(cfg3.search), 1)
	testing.expect_value(t, cfg3.search[0], "example.org")
}

@(test)
test_parse_hosts_and_lookup :: proc(t: ^testing.T) {
	text := "# comment\n" +
		"127.0.0.1 localhost loopback\r\n" +
		"::1 localhost ip6-localhost\n" +
		"192.0.2.10 Example.COM alias\n" +
		"not-an-ip ignored\n" +
		"\n"
	entries, err := parse_hosts(text)
	testing.expect_value(t, err, Error.None)
	defer hosts_destroy(entries)
	testing.expect_value(t, len(entries), 6)
	testing.expect_value(t, entries[0].name, "localhost")
	testing.expect_value(t, entries[0].address, net.Address(net.IP4_Address{127, 0, 0, 1}))
	testing.expect_value(t, entries[1].name, "loopback")
	testing.expect_value(t, entries[2].name, "localhost")
	testing.expect_value(t, entries[3].name, "ip6-localhost")
	testing.expect_value(t, entries[4].name, "Example.COM")
	testing.expect_value(t, entries[5].name, "alias")

	v4, lerr := hosts_lookup(entries, "localhost", FAMILY_IP4)
	testing.expect_value(t, lerr, Error.None)
	defer delete(v4)
	testing.expect_value(t, len(v4), 1)
	testing.expect_value(t, v4[0], net.Address(net.IP4_Address{127, 0, 0, 1}))

	both, berr := hosts_lookup(entries, "LOCALHOST", FAMILY_BOTH)
	testing.expect_value(t, berr, Error.None)
	defer delete(both)
	testing.expect_value(t, len(both), 2)

	case_alias, cerr := hosts_lookup(entries, "alias", FAMILY_IP4)
	testing.expect_value(t, cerr, Error.None)
	defer delete(case_alias)
	testing.expect_value(t, case_alias[0], net.Address(net.IP4_Address{192, 0, 2, 10}))

	_, nerr := hosts_lookup(entries, "missing.invalid", FAMILY_BOTH)
	testing.expect_value(t, nerr, Error.Host_Not_Found)
}
