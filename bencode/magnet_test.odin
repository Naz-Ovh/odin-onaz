package bencode

import "core:strings"
import "core:testing"

MAGNET_HEX :: "0123456789abcdef0123456789abcdef01234567"

magnet_ok :: proc(t: ^testing.T, uri: string) -> Magnet {
	m, err := parse_magnet(uri)
	if !testing.expect(t, err == .None, "magnet parse failed") {
		return Magnet{}
	}
	return m
}

magnet_uri :: proc(rest: string, allocator := context.allocator) -> string {
	s, _ := strings.concatenate({"magnet:?xt=urn:btih:", MAGNET_HEX, rest}, allocator)
	return s
}

@(test)
test_hex_hash_and_scheme_case :: proc(t: ^testing.T) {
	uri := magnet_uri("")
	defer if len(uri) > 0 {
		delete(uri, context.allocator)
	}
	m := magnet_ok(t, uri)
	if m.has_v1 {
		defer magnet_destroy(&m)
		hex, hok := info_hash_to_hex(m.info_hash)
		testing.expect(t, hok && hex == MAGNET_HEX, "wrong hex hash")
		if hok {
			delete(hex, context.allocator)
		}
		_, has := m.display_name.(string)
		testing.expect(t, !has, "unexpected name")
		name, nok := magnet_name_or_hash(&m)
		testing.expect(t, nok && name == MAGNET_HEX, "name_or_hash wrong")
		if nok {
			delete(name, context.allocator)
		}
	}
	upper := "MAGNET:?XT=urn:btih:0123456789ABCDEF0123456789ABCDEF01234567"
	m2 := magnet_ok(t, upper)
	if m2.has_v1 {
		defer magnet_destroy(&m2)
		hex, hok := info_hash_to_hex(m2.info_hash)
		testing.expect(t, hok && hex == MAGNET_HEX, "upper hash wrong")
		if hok {
			delete(hex, context.allocator)
		}
	}
	h, hok := info_hash_from_hex("0123456789abcdef0123456789ABCDEF01234567")
	testing.expect(t, hok && h[0] == 0x01, "from_hex byte 0")
	_, bad1 := info_hash_from_hex(MAGNET_HEX[:39])
	testing.expect(t, !bad1, "short hex accepted")
	_, bad2 := info_hash_from_hex("g123456789abcdef0123456789abcdef01234567")
	testing.expect(t, !bad2, "non-hex accepted")
}

@(test)
test_base32_hash :: proc(t: ^testing.T) {
	b32 := "AAAQEAYEAUDAOCAJBIFQYDIOB4IBCEQT"
	uri := magnet_uri("")
	// Build the base32 uri explicitly (magnet_uri only takes suffixes).
	if len(uri) > 0 {
		delete(uri, context.allocator)
	}
	full, _ := strings.concatenate({"magnet:?xt=urn:btih:", b32}, context.allocator)
	defer if len(full) > 0 {
		delete(full, context.allocator)
	}
	m := magnet_ok(t, full)
	if m.has_v1 {
		defer magnet_destroy(&m)
		testing.expect_value(t, m.info_hash[0], u8(0))
		testing.expect_value(t, m.info_hash[1], u8(1))
		testing.expect_value(t, m.info_hash[2], u8(2))
		testing.expect_value(t, m.info_hash[3], u8(3))
	}
	low, _ := strings.to_lower(b32, context.allocator)
	defer if len(low) > 0 {
		delete(low, context.allocator)
	}
	good, gok := info_hash_from_base32(low)
	testing.expect(t, gok && good[3] == 3, "base32 lower")
	_, short := info_hash_from_base32(b32[:31])
	testing.expect(t, !short, "short base32 accepted")
}

@(test)
test_bad_hashes_and_missing :: proc(t: ^testing.T) {
	_, e1 := parse_magnet("magnet:?xt=urn:btih:1234")
	testing.expect_value(t, e1, Magnet_Error.Bad_Hash)
	z40 := strings.repeat("z", 40, context.allocator)
	defer if len(z40) > 0 {
		delete(z40, context.allocator)
	}
	bad40, _ := strings.concatenate({"magnet:?xt=urn:btih:", z40}, context.allocator)
	defer if len(bad40) > 0 {
		delete(bad40, context.allocator)
	}
	_, e2 := parse_magnet(bad40)
	testing.expect_value(t, e2, Magnet_Error.Bad_Hash)
	_, e3 := parse_magnet("magnet:?dn=x")
	testing.expect_value(t, e3, Magnet_Error.Missing_Hash)
	_, e4 := parse_magnet("magnet:?xt=urn:sha1:abc")
	testing.expect_value(t, e4, Magnet_Error.Missing_Hash)
}

@(test)
test_v2_magnet_and_hybrid :: proc(t: ^testing.T) {
	ab32 := strings.repeat("ab", 32, context.allocator)
	defer if len(ab32) > 0 {
		delete(ab32, context.allocator)
	}
	v2uri, _ := strings.concatenate({"magnet:?xt=urn:btmh:1220", ab32}, context.allocator)
	defer if len(v2uri) > 0 {
		delete(v2uri, context.allocator)
	}
	m := magnet_ok(t, v2uri)
	if m.has_v2 {
		defer magnet_destroy(&m)
		testing.expect(t, !m.has_v1, "v2-only has v1")
		testing.expect_value(t, m.info_hash_v2[0], u8(0xab))
		testing.expect_value(t, m.info_hash_v2[31], u8(0xab))
		hex2, hok := info_hash_v2_to_hex(m.info_hash_v2)
		testing.expect(t, hok && len(hex2) == 64, "v2 hex len")
		if hok {
			delete(hex2, context.allocator)
		}
	}
	hybrid, _ := strings.concatenate({v2uri, "&xt=urn:btih:", MAGNET_HEX}, context.allocator)
	defer if len(hybrid) > 0 {
		delete(hybrid, context.allocator)
	}
	m2 := magnet_ok(t, hybrid)
	if m2.has_v1 {
		defer magnet_destroy(&m2)
		testing.expect(t, m2.has_v2, "hybrid lost v2")
		hex3, hok3 := info_hash_to_hex(m2.info_hash)
		testing.expect(t, hok3 && hex3 == MAGNET_HEX, "hybrid v1 wrong")
		if hok3 {
			delete(hex3, context.allocator)
		}
	}
	_, e_bad := parse_magnet("magnet:?xt=urn:btmh:1220zz")
	testing.expect_value(t, e_bad, Magnet_Error.Bad_Hash)
}

@(test)
test_not_magnet_and_too_long :: proc(t: ^testing.T) {
	for bad in ([]string{"http://example.com/", "magnet:xt=1", "", "mag"}) {
		_, err := parse_magnet(bad)
		testing.expect_value(t, err, Magnet_Error.Not_Magnet)
	}
	pad := strings.repeat("a", 70_000, context.allocator)
	defer if len(pad) > 0 {
		delete(pad, context.allocator)
	}
	long_uri, _ := strings.concatenate({"magnet:?xt=urn:btih:", MAGNET_HEX, "&dn=", pad}, context.allocator)
	defer if len(long_uri) > 0 {
		delete(long_uri, context.allocator)
	}
	_, err := parse_magnet(long_uri)
	testing.expect_value(t, err, Magnet_Error.Too_Long)
}

@(test)
test_display_name_plus_and_percent :: proc(t: ^testing.T) {
	uri := magnet_uri("&dn=My+Movie%20%282024%29%2B1")
	defer if len(uri) > 0 {
		delete(uri, context.allocator)
	}
	m := magnet_ok(t, uri)
	defer magnet_destroy(&m)
	if name, ok := m.display_name.(string); ok {
		testing.expect_value(t, name, "My Movie (2024)+1")
		noh, nok := magnet_name_or_hash(&m)
		testing.expect(t, nok && noh == "My Movie (2024)+1", "name_or_hash wrong")
		if nok {
			delete(noh, context.allocator)
		}
	} else {
		testing.expect(t, false, "no display name")
	}
	uri2 := magnet_uri("&tr=http%3A%2F%2Fa%2Fann%3Fx%3D1+2")
	defer if len(uri2) > 0 {
		delete(uri2, context.allocator)
	}
	m2 := magnet_ok(t, uri2)
	defer magnet_destroy(&m2)
	testing.expect_value(t, len(m2.trackers), 1)
	if len(m2.trackers) == 1 {
		testing.expect_value(t, m2.trackers[0], "http://a/ann?x=1+2")
	}
}

@(test)
test_trackers_peers_seeds :: proc(t: ^testing.T) {
	uri := magnet_uri("&tr=udp%3A%2F%2Fa%3A1&tr.1=udp%3A%2F%2Fb%3A2&tr=udp%3A%2F%2Fa%3A1&tr.x=no&tr.2=&x.pe=1.2.3.4%3A5678&ws=http%3A%2F%2Fseed%2F&xl=12345&unknown=1&flag")
	defer if len(uri) > 0 {
		delete(uri, context.allocator)
	}
	m := magnet_ok(t, uri)
	defer magnet_destroy(&m)
	testing.expect_value(t, len(m.trackers), 2)
	if len(m.trackers) == 2 {
		testing.expect_value(t, m.trackers[0], "udp://a:1")
		testing.expect_value(t, m.trackers[1], "udp://b:2")
	}
	testing.expect_value(t, len(m.peers), 1)
	if len(m.peers) == 1 {
		testing.expect_value(t, m.peers[0], "1.2.3.4:5678")
	}
	testing.expect_value(t, len(m.web_seeds), 1)
	if len(m.web_seeds) == 1 {
		testing.expect_value(t, m.web_seeds[0], "http://seed/")
	}
	if xl, ok := m.exact_length.(u64); ok {
		testing.expect_value(t, xl, u64(12345))
	} else {
		testing.expect(t, false, "no xl")
	}
}

@(test)
test_tracker_cap :: proc(t: ^testing.T) {
	buf := make([dynamic]u8, context.allocator)
	defer delete(buf)
	_ = dyn_push_string(&buf, "magnet:?xt=urn:btih:")
	_ = dyn_push_string(&buf, MAGNET_HEX)
	for i in 0 ..< 300 {
		_ = dyn_push_string(&buf, "&tr=udp%3A%2F%2Fh")
		_ = dyn_push_u64(&buf, u64(i))
		_ = dyn_push_string(&buf, "%3A1")
	}
	uri := transmute(string)buf[:]
	m := magnet_ok(t, uri)
	defer magnet_destroy(&m)
	testing.expect_value(t, len(m.trackers), 200)
	if len(m.trackers) > 0 {
		testing.expect_value(t, m.trackers[0], "udp://h0:1")
	}
}

@(test)
test_select_only_ranges :: proc(t: ^testing.T) {
	uri := magnet_uri("&so=0,2,4-6")
	defer if len(uri) > 0 {
		delete(uri, context.allocator)
	}
	m := magnet_ok(t, uri)
	testing.expect(t, m.has_select_only, "no so")
	if m.has_select_only {
		testing.expect_value(t, len(m.select_only), 5)
		if len(m.select_only) == 5 {
			testing.expect_value(t, m.select_only[0], u32(0))
			testing.expect_value(t, m.select_only[4], u32(6))
		}
	}
	magnet_destroy(&m)
	for bad in ([]string{"&so=", "&so=a", "&so=5-2", "&so=1,,2", "&so=0-4294967295", "&so=-1"}) {
		buri := magnet_uri(bad)
		bm := magnet_ok(t, buri)
		testing.expect(t, !bm.has_select_only, "bad so accepted")
		magnet_destroy(&bm)
		if len(buri) > 0 {
			delete(buri, context.allocator)
		}
	}
	cap_uri := magnet_uri("&so=0-99999")
	defer if len(cap_uri) > 0 {
		delete(cap_uri, context.allocator)
	}
	cm := magnet_ok(t, cap_uri)
	testing.expect(t, cm.has_select_only && len(cm.select_only) == 100_000, "so cap wrong")
	magnet_destroy(&cm)
	over_uri := magnet_uri("&so=0-100000")
	defer if len(over_uri) > 0 {
		delete(over_uri, context.allocator)
	}
	om := magnet_ok(t, over_uri)
	testing.expect(t, !om.has_select_only, "over-cap so accepted")
	magnet_destroy(&om)
}

@(test)
test_to_uri_is_canonical :: proc(t: ^testing.T) {
	m: Magnet
	h, hok := info_hash_from_hex(MAGNET_HEX)
	testing.expect(t, hok, "hex parse")
	m.info_hash = h
	m.has_v1 = true
	name, _ := strings.clone("A & B = C #1 + 100% \u00e9", context.allocator)
	m.display_name = name
	m.exact_length = u64(9)
	tr, _ := strings.clone("udp://t:1/announce?k=v&x=y", context.allocator)
	m.trackers = make([]string, 1, context.allocator)
	m.trackers[0] = tr
	peer, _ := strings.clone("10.0.0.1:6881", context.allocator)
	m.peers = make([]string, 1, context.allocator)
	m.peers[0] = peer
	seed, _ := strings.clone("https://s/f", context.allocator)
	m.web_seeds = make([]string, 1, context.allocator)
	m.web_seeds[0] = seed
	m.select_only = make([]u32, 4, context.allocator)
	m.select_only[0] = 0
	m.select_only[1] = 1
	m.select_only[2] = 2
	m.select_only[3] = 5
	m.has_select_only = true
	defer magnet_destroy(&m)
	text, err := magnet_to_uri(&m)
	if !testing.expect(t, err == .None, "to_uri failed") {
		return
	}
	defer if len(text) > 0 {
		delete(text, context.allocator)
	}
	prefix := strings.concatenate({"magnet:?xt=urn:btih:", MAGNET_HEX, "&dn=A%20%26%20B%20%3D%20C%20%231%20%2B%20100%25%20%C3%A9"}, context.allocator)
	defer if len(prefix) > 0 {
		delete(prefix, context.allocator)
	}
	testing.expect(t, strings.has_prefix(text, prefix), "to_uri prefix wrong")
	testing.expect(t, strings.contains(text, "&tr=udp://t:1/announce%3Fk%3Dv%26x%3Dy"), "tr encoding wrong")
	testing.expect(t, strings.has_suffix(text, "&so=0-2,5"), "so suffix wrong")
	back := magnet_ok(t, text)
	defer magnet_destroy(&back)
	testing.expect_value(t, back.info_hash, m.info_hash)
	testing.expect_value(t, len(back.trackers), 1)
	testing.expect_value(t, len(back.select_only), 4)
}

@(test)
test_round_trip_minimal_and_unordered_selection :: proc(t: ^testing.T) {
	uri := magnet_uri("&so=4-6,0,1")
	defer if len(uri) > 0 {
		delete(uri, context.allocator)
	}
	m := magnet_ok(t, uri)
	testing.expect(t, m.has_select_only && len(m.select_only) == 5, "so wrong")
	if m.has_select_only && len(m.select_only) == 5 {
		testing.expect_value(t, m.select_only[0], u32(4))
		testing.expect_value(t, m.select_only[3], u32(0))
		testing.expect_value(t, m.select_only[4], u32(1))
	}
	text, err := magnet_to_uri(&m)
	testing.expect(t, err == .None, "to_uri failed")
	if err == .None {
		back := magnet_ok(t, text)
		testing.expect_value(t, len(back.select_only), 5)
		magnet_destroy(&back)
		if len(text) > 0 {
			delete(text, context.allocator)
		}
	}
	magnet_destroy(&m)
	bare_uri := magnet_uri("")
	defer if len(bare_uri) > 0 {
		delete(bare_uri, context.allocator)
	}
	bare := magnet_ok(t, bare_uri)
	defer magnet_destroy(&bare)
	btext, berr := magnet_to_uri(&bare)
	testing.expect(t, berr == .None && btext == bare_uri, "bare round trip wrong")
	if berr == .None && len(btext) > 0 {
		delete(btext, context.allocator)
	}
}