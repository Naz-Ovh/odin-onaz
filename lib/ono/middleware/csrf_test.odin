package middleware

import "onaz:ono/request"
import "core:testing"

@(test)
test_csrf_authorities :: proc(t: ^testing.T) {
	invalid := [?]string{"", "user@x", "x/path", "x:", "x:99999", "x:80:80", "[::1", "[::1]x"}
	for value in invalid {
		testing.expectf(t, !request.authority_valid(value), "%q must be rejected", value)
	}
	valid := [?]string{"x", "X:443", "[::1]", "[::1]:80"}
	for value in valid {
		testing.expectf(t, request.authority_valid(value), "%q must be accepted", value)
	}
}
