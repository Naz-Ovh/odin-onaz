package portmap

// Default-gateway discovery: the portable half. Gateway_Info and
// discover_gateways are the API callers use; the per-OS backends
// (gateway_linux.odin, gateway_windows.odin, gateway_darwin.odin,
// gateway_fallback.odin) supply gateway_discover_impl, selected at
// compile time. This file also holds the allocation-free Linux
// /proc/net/route and /proc/net/ipv6_route parsers, so they are
// testable from fixtures on every OS; the Linux backend feeds them
// the live procfs tables.

import "core:net"

// Gateway_Info is the preferred default gateway per family. The zero
// value (both has_* false) is valid and means "no default route was
// found on either family"; discover_gateways reports an error instead
// of returning it.
Gateway_Info :: struct {
	ipv4:        net.IP4_Address,
	has_ipv4:    bool,
	ipv4_metric: u32,
	ipv6:        net.IP6_Address,
	has_ipv6:    bool,
	ipv6_metric: u32,
}

// discover_gateways reads the OS routing table (no subprocesses) and
// returns the lowest-metric default gateway of each family that has
// one. Buffer space for the raw table comes from allocator and is
// released before returning; nothing is retained.
@(require_results)
discover_gateways :: proc(allocator := context.temp_allocator) -> (Gateway_Info, Portmap_Error) {
	return gateway_discover_impl(allocator)
}

// discover_gateway_ipv4 is the IPv4-only convenience the Rust crate
// exposed as gateway::discover.
@(require_results)
discover_gateway_ipv4 :: proc(allocator := context.temp_allocator) -> (net.IP4_Address, Portmap_Error) {
	info, err := discover_gateways(allocator)
	if err.kind != .None {
		return {}, err
	}
	if !info.has_ipv4 {
		return {}, invalid_error("No IPv4 default gateway")
	}
	return info.ipv4, {}
}

// no_gateway_error is the shared "nothing found" result for backends.
no_gateway_error :: proc "contextless" () -> Portmap_Error {
	return invalid_error("no default gateway")
}

// ---- Linux /proc/net/route parsers (allocation-free) ----

route_field :: proc(line: string, pos: ^int) -> (string, bool) {
	for pos^ < len(line) && (line[pos^] == ' ' || line[pos^] == '\t') {
		pos^ += 1
	}
	if pos^ >= len(line) {
		return "", false
	}
	start := pos^
	for pos^ < len(line) && line[pos^] != ' ' && line[pos^] != '\t' {
		pos^ += 1
	}
	return line[start:pos^], true
}

route_fields :: proc(line: string, fields: []string) -> int {
	count: int
	pos: int
	for count < len(fields) {
		field, ok := route_field(line, &pos)
		if !ok {
			break
		}
		fields[count] = field
		count += 1
	}
	return count
}

parse_u32_hex :: proc "contextless" (s: string) -> (u32, bool) {
	if len(s) == 0 || len(s) > 8 {
		return 0, false
	}
	value: u64
	for i in 0 ..< len(s) {
		c := s[i]
		digit: u64
		switch {
		case c >= '0' && c <= '9':
			digit = u64(c - '0')
		case c >= 'a' && c <= 'f':
			digit = u64(c - 'a') + 10
		case c >= 'A' && c <= 'F':
			digit = u64(c - 'A') + 10
		case:
			return 0, false
		}
		value = value * 16 + digit
	}
	if value > u64(max(u32)) {
		return 0, false
	}
	return u32(value), true
}

parse_ip6_hex :: proc "contextless" (s: string) -> (net.IP6_Address, bool) {
	if len(s) != 32 {
		return {}, false
	}
	bytes: [16]u8
	for i in 0 ..< 16 {
		hi, ok_hi := parse_u32_hex(s[i * 2:i * 2 + 1])
		lo, ok_lo := parse_u32_hex(s[i * 2 + 1:i * 2 + 2])
		if !ok_hi || !ok_lo {
			return {}, false
		}
		bytes[i] = u8(hi << 4 | lo)
	}
	return ip6_from_bytes(bytes), true
}

// parse_linux_ipv4_route scans /proc/net/route contents (header line
// first) for the lowest-metric enabled default route: destination and
// mask zero, flags with both RTF_UP and RTF_GATEWAY set, nonzero
// gateway. Malformed lines are skipped, matching the Rust parser.
// The gateway field is a little-endian hex u32, so 0100A8C0 is
// 192.168.0.1. ok is false when no default route is present.
parse_linux_ipv4_route :: proc(table: string) -> (gateway: net.IP4_Address, metric: u32, ok: bool) {
	best_metric: u32
	pos := 0
	first := true
	for pos <= len(table) {
		line_end := pos
		for line_end < len(table) && table[line_end] != '\n' {
			line_end += 1
		}
		line := table[pos:line_end]
		next := line_end + 1
		if first {
			first = false
			pos = next
			if line_end >= len(table) {
				break
			}
			continue
		}
		fields: [8]string
		if route_fields(line, fields[:]) >= 8 {
			if dest, dok := parse_u32_hex(fields[1]); dok && dest == 0 {
				if mask, mok := parse_u32_hex(fields[7]); mok && mask == 0 {
					if gw, gok := parse_u32_hex(fields[2]); gok && gw != 0 {
						if flags, fok := parse_u32_hex(fields[3]); fok && flags & 3 == 3 {
							if met, tok := parse_u32_decimal(fields[6]); tok {
								if !ok || met < best_metric {
									best_metric = met
									gateway = net.IP4_Address{u8(gw), u8(gw >> 8), u8(gw >> 16), u8(gw >> 24)}
									ok = true
								}
							}
						}
					}
				}
			}
		}
		if line_end >= len(table) {
			break
		}
		pos = next
	}
	return gateway, best_metric, ok
}

// parse_linux_ipv6_route scans /proc/net/ipv6_route contents (no
// header line) for the lowest-metric default route: destination and
// prefix length zero, RTF_GATEWAY set, nonzero next hop. Addresses are
// 32 hex characters in network order; the prefix length and metric
// fields are hex. Malformed lines are skipped. ok is false when no
// default route is present.
parse_linux_ipv6_route :: proc(table: string) -> (gateway: net.IP6_Address, metric: u32, ok: bool) {
	best_metric: u32
	pos := 0
	for pos <= len(table) {
		line_end := pos
		for line_end < len(table) && table[line_end] != '\n' {
			line_end += 1
		}
		line := table[pos:line_end]
		fields: [10]string
		if route_fields(line, fields[:]) >= 10 {
			if dest, dok := parse_ip6_hex(fields[0]); dok && dest == net.IP6_Any {
				if prefix, pok := parse_u32_hex(fields[1]); pok && prefix == 0 {
					if flags, fok := parse_u32_hex(fields[8]); fok && flags & 2 != 0 {
						if hop, hok := parse_ip6_hex(fields[4]); hok && hop != net.IP6_Any {
							if met, tok := parse_u32_hex(fields[5]); tok {
								if !ok || met < best_metric {
									best_metric = met
									gateway = hop
									ok = true
								}
							}
						}
					}
				}
			}
		}
		if line_end >= len(table) {
			break
		}
		pos = line_end + 1
	}
	return gateway, best_metric, ok
}
