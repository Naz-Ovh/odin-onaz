#+build linux
package portmap

// Linux gateway discovery: read the kernel routing tables from
// procfs (/proc/net/route and /proc/net/ipv6_route, bounded at
// 1 MiB like the Rust reader) and pick the lowest-metric default
// route per family with the portable parsers in gateway.odin. A
// missing IPv6 table (IPv6 disabled) only leaves has_ipv6 false.

import "core:os"

ROUTE_TABLE_MAX :: 1_048_576

@(require_results)
gateway_discover_impl :: proc(allocator := context.temp_allocator) -> (Gateway_Info, Portmap_Error) {
	info: Gateway_Info
	v4_data, v4_err := os.read_entire_file_from_path("/proc/net/route", allocator)
	if v4_err == nil {
		defer delete(v4_data, allocator)
		if len(v4_data) > ROUTE_TABLE_MAX {
			return {}, malformed_error("route table exceeds 1 MiB")
		}
		gw, metric, ok := parse_linux_ipv4_route(transmute(string)v4_data)
		if ok && ipv4_is_usable(gw) {
			info.ipv4 = gw
			info.ipv4_metric = metric
			info.has_ipv4 = true
		}
	}
	v6_data, v6_err := os.read_entire_file_from_path("/proc/net/ipv6_route", allocator)
	if v6_err == nil {
		defer delete(v6_data, allocator)
		if len(v6_data) <= ROUTE_TABLE_MAX {
			gw6, metric6, ok6 := parse_linux_ipv6_route(transmute(string)v6_data)
			if ok6 && ipv6_is_usable(gw6) {
				info.ipv6 = gw6
				info.ipv6_metric = metric6
				info.has_ipv6 = true
			}
		}
	}
	if !info.has_ipv4 && !info.has_ipv6 {
		if v4_err != nil && v6_err != nil {
			return {}, invalid_error("No IPv4 default gateway")
		}
		return {}, no_gateway_error()
	}
	return info, {}
}
