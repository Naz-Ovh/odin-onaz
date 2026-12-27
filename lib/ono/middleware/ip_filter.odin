package middleware


import "core:net"
import "core:sort"
import "core:strings"

// Ip_Filter allows or refuses requests by client address (client_address). Deny wins over allow.
// Fails: 403 with message for a missing, denied or unlisted address. A bad entry is an app_error.
Ip_Filter :: struct {
	allow:   []string, // Addresses, CIDR networks or inclusive a-b ranges to allow. Empty allows all not denied.
	deny:    []string, // Addresses, networks or ranges to refuse. Checked first.
	message: string, // Refusal text. Empty = "Forbidden".
	skip:    Skip, // Skips the filter when true. Nil never skips.
}

@(private)
Ip_Interval :: struct {
	first, last: u128,
	v6:          bool,
}

@(private)
Ip_Filter_Data :: struct {
	allow, deny: []Ip_Interval,
	message:     string,
	skip:        Skip,
}

// ip_filter_value converts an address to its family and unsigned value.
@(private)
ip_filter_value :: proc(addr: net.Address) -> (value: u128, v6: bool) {
	bytes: [16]u8
	bytes, v6 = ip_bytes(addr)
	count := 16 if v6 else 4
	for b in bytes[:count] {
		value = value << 8 | u128(b)
	}
	return value, v6
}

// ip_filter_parse converts a CIDR, address, or inclusive range to an interval.
@(private)
ip_filter_parse :: proc(text: string) -> (result: Ip_Interval, ok: bool) {
	if dash := strings.index_byte(text, '-'); dash >= 0 {
		first, first_ok := ip_parse(text[:dash])
		last, last_ok := ip_parse(text[dash + 1:])
		if !first_ok || !last_ok {
			return {}, false
		}
		low, v6 := ip_filter_value(first)
		high, end_v6 := ip_filter_value(last)
		return Ip_Interval{low, high, v6}, v6 == end_v6 && low <= high
	}
	r, unix, valid := trusted_parse(text)
	if !valid || unix {
		return {}, false
	}
	count := 16 if r.v6 else 4
	value: u128
	for b in r.bytes[:count] {
		value = value << 8 | u128(b)
	}
	host_bits := count * 8 - int(r.bits)
	mask := ~u128(0) if host_bits == 128 else (u128(1) << uint(host_bits)) - 1
	return Ip_Interval{value & ~mask, value | mask, r.v6}, true
}

// ip_filter_compare orders intervals by family and start.
@(private)
ip_filter_compare :: proc(a, b: Ip_Interval) -> int {
	if a.v6 != b.v6 {
		return 1 if a.v6 else -1
	}
	if a.first < b.first {
		return -1
	}
	if a.first > b.first {
		return 1
	}
	return 0
}

// ip_filter_prepare_list sorts and merges overlapping intervals for binary search.
@(private)
ip_filter_prepare_list :: proc(input: []string, env: ^Prepare_Env) -> ([]Ip_Interval, bool) {
	if len(input) == 0 {
		return nil, true
	}
	list, err := make([]Ip_Interval, len(input), env.allocator)
	if err != nil {
		return nil, false
	}
	for text, i in input {
		entry, ok := ip_filter_parse(text)
		if !ok {
			return nil, false
		}
		list[i] = entry
	}
	sort.quick_sort_proc(list, ip_filter_compare)
	count := 0
	for entry in list {
		if count > 0 && list[count - 1].v6 == entry.v6 && entry.first <= list[count - 1].last {
			list[count - 1].last = max(list[count - 1].last, entry.last)
		} else {
			list[count] = entry
			count += 1
		}
	}
	return list[:count], true
}

// ip_filter_prepare validates the lists and builds their search tables.
ip_filter_prepare :: proc(cfg: Ip_Filter, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Ip_Filter_Data)
	if d == nil {
		return p
	}
	allow, ok_allow := ip_filter_prepare_list(cfg.allow, env)
	deny, ok_deny := ip_filter_prepare_list(cfg.deny, env)
	if !ok_allow || !ok_deny {
		return Prepared{problem = "invalid address or range, or out of memory"}
	}
	message, err := strings.clone(cfg.message if len(cfg.message) > 0 else "Forbidden", env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	d.allow, d.deny, d.skip, d.message = allow, deny, cfg.skip, message
	return p
}

// ip_filter_contains searches the disjoint intervals in logarithmic time.
@(private)
ip_filter_contains :: proc(list: []Ip_Interval, value: u128, v6: bool) -> bool {
	lo, hi := 0, len(list)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		entry := list[mid]
		if (!entry.v6 && v6) || (entry.v6 == v6 && entry.first <= value) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo > 0 && list[lo - 1].v6 == v6 && value <= list[lo - 1].last
}

// ip_filter_run refuses a missing, denied, or unlisted client address.
ip_filter_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Ip_Filter_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	address, ok := client_address(c)
	if ok {
		value, v6 := ip_filter_value(address)
		if !ip_filter_contains(d.deny, value, v6) && (len(d.allow) == 0 || ip_filter_contains(d.allow, value, v6)) {
			return next(c)
		}
	}
	return Http_Error{status = 403, message = d.message}
}
