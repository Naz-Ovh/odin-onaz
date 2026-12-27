package middleware

import "core:testing"
import "core:strings"

@(test)
test_token_bytes_printable :: proc(t: ^testing.T) {
	good := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~+/="
	testing.expect(t, token_bytes_printable(good), "all printable token lengths")
	testing.expect(t, token_bytes_printable(""), "empty token bytes")
	bad_chars := [?]string{"\x00", "\x20", "\x7f", "\xff"}
	prefixes := [?]string{"", "a", "ab", "abc", "abcd", "abcde", "abcdef", "abcdefg", "abcdefgh", "abcdefghi"}
	for prefix in prefixes {
		for bad in bad_chars {
			probe, err := strings.concatenate({prefix, bad, "token"})
			if !testing.expect(t, err == nil, "build probe") {
				return
			}
			testing.expect(t, !token_bytes_printable(probe), "invalid byte is refused")
			delete(probe)
		}
	}
}
