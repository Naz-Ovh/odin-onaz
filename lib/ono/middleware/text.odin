package middleware

import "onaz:ono/request"

header_token_char :: request.header_token_char

parse_bearer_token :: proc(value, scheme: string) -> (string, bool) {
	v := trim_ows(value)
	use_scheme := scheme if len(scheme) > 0 else "Bearer"
	if len(v) <= len(use_scheme) {
		return "", false
	}
	if !eq_ci_ascii(v[:len(use_scheme)], use_scheme) {
		return "", false
	}
	if v[len(use_scheme)] != ' ' && v[len(use_scheme)] != '\t' {
		return "", false
	}
	token := trim_ows(v[len(use_scheme) + 1:])
	if len(token) == 0 {
		return "", false
	}
	return token, true
}
