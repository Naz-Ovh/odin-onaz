#+build darwin
package portmap

// macOS gateway discovery: sysctl NET_RT_DUMP on CTL_NET/PF_ROUTE
// returns the kernel routing table as a run of rt_msghdr messages,
// each followed by the sockaddrs named in its rtm_addrs bitmap. No
// subprocess is spawned. The walk tries the two header sizes the
// dump can carry (rt_msghdr 80 bytes, rt_msghdr2 92 bytes) and both
// sockaddr padding units (4 and 8), keeping the first layout that
// walks the whole buffer cleanly; the first UP+GATEWAY default route
// per family wins, since rt_msghdr carries no metric.

import "core:c"
import "core:net"

foreign import onaz_libsystem "system:System"

@(default_calling_convention = "c")
foreign onaz_libsystem {
	sysctl :: proc(name: [^]i32, namelen: u32, oldp: rawptr, oldlenp: ^uint, newp: rawptr, newlen: uint) -> c.int ---
}

CTL_NET_DARWIN :: 4
PF_ROUTE_DARWIN :: 17
NET_RT_DUMP_DARWIN :: 1
RTM_VERSION_DARWIN :: 5
RTF_UP_DARWIN :: 0x1
RTF_GATEWAY_DARWIN :: 0x2
RTF_WASCLONED_DARWIN :: 0x20000
AF_INET_DARWIN :: 2
AF_INET6_DARWIN :: 30
ROUTE_DUMP_MAX :: 1_048_576

Darwin_Slot :: struct {
	present: bool,
	family:  u8,
	offset:  int,
	length:  int,
}

get_u16_le :: proc "contextless" (data: []u8, offset: int) -> (u16, bool) {
	if offset < 0 || offset + 2 > len(data) {
		return 0, false
	}
	return u16(data[offset]) | u16(data[offset + 1]) << 8, true
}

get_i32_le :: proc "contextless" (data: []u8, offset: int) -> (i32, bool) {
	if offset < 0 || offset + 4 > len(data) {
		return 0, false
	}
	value := u32(data[offset]) | u32(data[offset + 1]) << 8 | u32(data[offset + 2]) << 16 | u32(data[offset + 3]) << 24
	return i32(value), true
}

darwin_roundup :: proc "contextless" (length: int, unit: int) -> int {
	if length <= 0 {
		return unit
	}
	return ((length + unit - 1) / unit) * unit
}

// darwin_walk_message validates one message at offset and records
// where each present sockaddr starts. It never reads outside the
// message (msglen already bounds it inside data).
darwin_walk_message :: proc(data: []u8, offset: int, header_size: int, unit: int, slots: ^[8]Darwin_Slot) -> (msglen: int, ok: bool) {
	msglen16, lok := get_u16_le(data, offset)
	if !lok {
		return 0, false
	}
	msglen = int(msglen16)
	if msglen < header_size || offset + msglen > len(data) {
		return 0, false
	}
	if data[offset + 2] != RTM_VERSION_DARWIN {
		return 0, false
	}
	addrs, aok := get_i32_le(data, offset + 12)
	if !aok {
		return 0, false
	}
	for i in 0 ..< len(slots) {
		slots[i] = Darwin_Slot{}
	}
	end := offset + msglen
	cursor := offset + header_size
	for i in 0 ..< 8 {
		if addrs & (i32(1) << u32(i)) == 0 {
			continue
		}
		if cursor + 2 > end {
			return 0, false
		}
		sa_len := int(data[cursor])
		slots[i] = Darwin_Slot{present = true, family = data[cursor + 1], offset = cursor, length = sa_len}
		cursor += darwin_roundup(sa_len, unit)
		if cursor > end {
			return 0, false
		}
	}
	if cursor != end {
		return 0, false
	}
	return msglen, true
}

darwin_slot_ipv4 :: proc "contextless" (data: []u8, slot: Darwin_Slot) -> (net.IP4_Address, bool) {
	if !slot.present || slot.family != AF_INET_DARWIN || slot.length < 8 || slot.offset + 8 > len(data) {
		return {}, false
	}
	return net.IP4_Address{data[slot.offset + 4], data[slot.offset + 5], data[slot.offset + 6], data[slot.offset + 7]}, true
}

darwin_slot_ipv6 :: proc "contextless" (data: []u8, slot: Darwin_Slot) -> (net.IP6_Address, bool) {
	if !slot.present || slot.family != AF_INET6_DARWIN || slot.length < 28 || slot.offset + 24 > len(data) {
		return {}, false
	}
	bytes: [16]u8
	copy(bytes[:], data[slot.offset + 8:slot.offset + 24])
	return ip6_from_bytes(bytes), true
}

darwin_is_default_v4 :: proc "contextless" (data: []u8, slots: [8]Darwin_Slot) -> bool {
	dst, dok := darwin_slot_ipv4(data, slots[0])
	if !dok || dst != net.IP4_Any {
		return false
	}
	if !slots[2].present || slots[2].length == 0 {
		return true
	}
	mask, mok := darwin_slot_ipv4(data, slots[2])
	return mok && mask == net.IP4_Any
}

darwin_is_default_v6 :: proc "contextless" (data: []u8, slots: [8]Darwin_Slot) -> bool {
	dst, dok := darwin_slot_ipv6(data, slots[0])
	if !dok || dst != net.IP6_Any {
		return false
	}
	if !slots[2].present || slots[2].length == 0 {
		return true
	}
	mask, mok := darwin_slot_ipv6(data, slots[2])
	return mok && mask == net.IP6_Any
}

darwin_consider_message :: proc(data: []u8, offset: int, slots: [8]Darwin_Slot, info: ^Gateway_Info) {
	flags, fok := get_i32_le(data, offset + 8)
	if !fok || flags & (RTF_UP_DARWIN | RTF_GATEWAY_DARWIN) != (RTF_UP_DARWIN | RTF_GATEWAY_DARWIN) {
		return
	}
	if flags & RTF_WASCLONED_DARWIN != 0 {
		return
	}
	if !info.has_ipv4 && darwin_is_default_v4(data, slots) {
		if gw, gok := darwin_slot_ipv4(data, slots[1]); gok && ipv4_is_usable(gw) {
			info.ipv4 = gw
			info.has_ipv4 = true
		}
	}
	if !info.has_ipv6 && darwin_is_default_v6(data, slots) {
		if gw6, gok := darwin_slot_ipv6(data, slots[1]); gok && ipv6_is_usable(gw6) {
			info.ipv6 = gw6
			info.has_ipv6 = true
		}
	}
}

// darwin_walk_dump walks a whole dump under one layout. With
// collect=true it also fills info; either way it reports whether
// every message was well-formed under that layout.
darwin_walk_dump :: proc(data: []u8, header_size: int, unit: int, info: ^Gateway_Info, collect: bool) -> bool {
	offset := 0
	for offset < len(data) {
		slots: [8]Darwin_Slot
		msglen, ok := darwin_walk_message(data, offset, header_size, unit, &slots)
		if !ok {
			return false
		}
		if collect {
			darwin_consider_message(data, offset, slots, info)
		}
		offset += msglen
	}
	return offset == len(data)
}

parse_darwin_dump :: proc(data: []u8) -> (Gateway_Info, Portmap_Error) {
	layouts := [4][2]int{{80, 4}, {80, 8}, {92, 4}, {92, 8}}
	for layout in layouts {
		info: Gateway_Info
		if darwin_walk_dump(data, layout[0], layout[1], &info, true) {
			if !info.has_ipv4 && !info.has_ipv6 {
				return {}, no_gateway_error()
			}
			return info, {}
		}
	}
	return {}, malformed_error("malformed route dump")
}

darwin_sysctl_error :: proc "contextless" (code: c.int) -> Portmap_Error {
	return Portmap_Error{kind = .Network, message = "darwin sysctl error", code = u32(code), has_code = true}
}

@(require_results)
gateway_discover_impl :: proc(allocator := context.temp_allocator) -> (Gateway_Info, Portmap_Error) {
	mib := [6]i32{CTL_NET_DARWIN, PF_ROUTE_DARWIN, 0, 0, NET_RT_DUMP_DARWIN, 0}
	for attempt in 0 ..< 3 {
		_ = attempt
		needed: uint
		if res := sysctl(raw_data(mib[:]), 6, nil, &needed, nil, 0); res != 0 {
			return {}, darwin_sysctl_error(res)
		}
		if needed == 0 {
			return {}, no_gateway_error()
		}
		if needed > ROUTE_DUMP_MAX {
			return {}, malformed_error("route table exceeds 1 MiB")
		}
		buf := make([]u8, int(needed), allocator)
		got := needed
		res := sysctl(raw_data(mib[:]), 6, rawptr(&buf[0]), &got, nil, 0)
		if res != 0 {
			delete(buf, allocator)
			if attempt == 2 {
				return {}, darwin_sysctl_error(res)
			}
			continue
		}
		if int(got) < len(buf) {
			buf = buf[:got]
		}
		info, perr := parse_darwin_dump(buf)
		delete(buf, allocator)
		return info, perr
	}
	return {}, no_gateway_error()
}
