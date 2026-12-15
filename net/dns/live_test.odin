package dns

import "core:testing"

DNS_LIVE :: #config(DNS_LIVE, false)

@(test)
test_live_resolve_example_com :: proc(t: ^testing.T) {
	when DNS_LIVE {
		addrs, err := resolve("example.com")
		testing.expect_value(t, err, Error.None)
		if err == .None {
			testing.expect(t, len(addrs) > 0)
			delete(addrs)
		}
	} else {
		_ = t
	}
}
