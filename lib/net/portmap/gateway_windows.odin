#+build windows
package portmap

// Windows gateway discovery: GetIpForwardTable2 (iphlpapi) is asked
// for the forwarding table (size query first, bounded at 1 MiB,
// retried when the table changes under us), and the lowest-metric
// row with a zero-length destination prefix wins per family, as
// GetBestRoute2 would pick for 0.0.0.0 / ::. Row bytes are copied
// out and decoded field by field; no table pointer is retained.

import "core:net"

foreign import onaz_iphlpapi "system:iphlpapi.lib"

@(default_calling_convention = "system")
foreign onaz_iphlpapi {
	GetIpForwardTable2 :: proc(table: rawptr, size: ^u32, order: u8) -> u32 ---
}

ERROR_INSUFFICIENT_BUFFER_2 :: u32(122)
FORWARD_TABLE_MAX :: 1_048_576
FORWARD_ROWS_OFFSET :: 8

// Forward_Row2 mirrors MIB_IPFORWARD_ROW2 from iphlpapi.h. NextHop is
// kept as raw SOCKADDR_INET bytes (28 bytes: the sockaddr_in6 size)
// and decoded by hand below.
Forward_Row2 :: struct {
	interface_luid:     u64,
	interface_index:    u32,
	dest_prefix_family: u16,
	dest_prefix_length: u8,
	dest_prefix_pad:    u8,
	metric:             u32,
	protocol:           u32,
	loopback:           u32,
	autoconfigure:      u8,
	autoconfigure_pad:  [3]u8,
	origin:             u32,
	immortal:           u8,
	immortal_pad:       [3]u8,
	nfl_mtu:            u32,
	wake_up_id:         u32,
	next_hop:           [28]u8,
	published_time:     u64,
}

forward_u32_le :: proc "contextless" (data: []u8, offset: int) -> (u32, bool) {
	if offset < 0 || offset + 4 > len(data) {
		return 0, false
	}
	return u32(data[offset]) | u32(data[offset + 1]) << 8 | u32(data[offset + 2]) << 16 | u32(data[offset + 3]) << 24, true
}

forward_hop_family :: proc "contextless" (hop: [28]u8) -> u16 {
	return u16(hop[0]) | u16(hop[1]) << 8
}

windows_route_error :: proc "contextless" (code: u32) -> Portmap_Error {
	return Portmap_Error{kind = .Network, message = "windows route error", code = code, has_code = true}
}

parse_forward_table :: proc(data: []u8, returned: int, info: ^Gateway_Info) -> Portmap_Error {
	count32, ok := forward_u32_le(data, 0)
	if !ok {
		return malformed_error("truncated route table")
	}
	count := u64(count32)
	row_size := u64(size_of(Forward_Row2))
	end := u64(FORWARD_ROWS_OFFSET) + count * row_size
	if count * row_size / max(1, row_size) != count || end > u64(returned) || end > u64(len(data)) {
		return malformed_error("truncated route table")
	}
	for i in 0 ..< int(count) {
		offset := FORWARD_ROWS_OFFSET + i * size_of(Forward_Row2)
		// Bounds proven by the end check above; the row is copied out
		// of the owned buffer, never referenced afterwards.
		row := (^Forward_Row2)(rawptr(&data[offset]))^
		if row.dest_prefix_length != 0 || row.loopback != 0 {
			continue
		}
		hop_family := forward_hop_family(row.next_hop)
		if hop_family != row.dest_prefix_family {
			continue
		}
		switch row.dest_prefix_family {
		case 2:
			addr := net.IP4_Address{row.next_hop[4], row.next_hop[5], row.next_hop[6], row.next_hop[7]}
			if ipv4_is_usable(addr) && (!info.has_ipv4 || row.metric < info.ipv4_metric) {
				info.ipv4 = addr
				info.ipv4_metric = row.metric
				info.has_ipv4 = true
			}
		case 23:
			addr_bytes: [16]u8
			copy(addr_bytes[:], row.next_hop[8:24])
			addr6 := ip6_from_bytes(addr_bytes)
			if ipv6_is_usable(addr6) && (!info.has_ipv6 || row.metric < info.ipv6_metric) {
				info.ipv6 = addr6
				info.ipv6_metric = row.metric
				info.has_ipv6 = true
			}
		}
	}
	return {}
}

@(require_results)
gateway_discover_impl :: proc(allocator := context.temp_allocator) -> (Gateway_Info, Portmap_Error) {
	size: u32
	res := GetIpForwardTable2(nil, &size, 0)
	if res != ERROR_INSUFFICIENT_BUFFER_2 {
		if res == 0 {
			return {}, no_gateway_error()
		}
		return {}, windows_route_error(res)
	}
	for attempt in 0 ..< 3 {
		_ = attempt
		if size == 0 || size > FORWARD_TABLE_MAX {
			return {}, malformed_error("invalid route table size")
		}
		words := (int(size) + 7) / 8
		storage := make([]u64, words, allocator)
		data := transmute([]u8)storage
		capacity := size
		res = GetIpForwardTable2(rawptr(&storage[0]), &capacity, 0)
		if res == ERROR_INSUFFICIENT_BUFFER_2 {
			delete(storage, allocator)
			size = capacity
			continue
		}
		if res != 0 {
			delete(storage, allocator)
			return {}, windows_route_error(res)
		}
		info: Gateway_Info
		perr := parse_forward_table(data, int(capacity), &info)
		delete(storage, allocator)
		if perr.kind != .None {
			return {}, perr
		}
		if !info.has_ipv4 && !info.has_ipv6 {
			return {}, no_gateway_error()
		}
		return info, {}
	}
	return {}, malformed_error("route table changed repeatedly")
}
