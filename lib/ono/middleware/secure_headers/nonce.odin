package secure_headers

import "onaz:ono/request"

// Nonce holds the value of a request nonce.
Nonce :: struct {
	value:  string,
	phrase: string,
}

// nonce returns the base64 nonce made for this request, for templates such as
// <script nonce="...">. It is "" when no CSP of Secure_Headers uses CSP_NONCE.
// Memory: valid until the request ends. See: CSP_NONCE, Config
nonce :: proc(r: ^request.Request) -> string {
	if r == nil {
		return ""
	}
	v, found := request.value(r, Nonce)
	return v.value if found else ""
}
