package secure_headers

import "onaz:ono/request"

// Nonce holds the value of a request nonce.
Nonce :: struct {
	value:  string,
	phrase: string,
}

// nonce returns the nonce prepared for the request.
nonce :: proc(r: ^request.Request) -> string {
	if r == nil {
		return ""
	}
	v, found := request.value(r, Nonce)
	return v.value if found else ""
}
