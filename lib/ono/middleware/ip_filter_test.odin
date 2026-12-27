package middleware

import "core:testing"

@(test)
test_ip_filter_ranges :: proc(t: ^testing.T) {
	inputs := [?]string{"10.1.0.0/16", "10.0.0.0/8", "2001:db8::/32", "192.0.2.1-192.0.2.9"}
	env := Prepare_Env{allocator = context.allocator}
	list, ok := ip_filter_prepare_list(inputs[:], &env)
	testing.expect(t, ok, "ranges prepare")
	defer delete(list)
	values := [?]struct {address: string, contains: bool}{
		{"10.2.3.4", true}, {"11.0.0.1", false}, {"192.0.2.9", true}, {"192.0.2.10", false},
		{"2001:db8::1", true}, {"2001:db9::1", false},
	}
	for item in values {
		addr, valid := ip_parse(item.address)
		value, v6 := ip_filter_value(addr)
		testing.expectf(t, valid && ip_filter_contains(list, value, v6) == item.contains, "address %s", item.address)
	}
}
