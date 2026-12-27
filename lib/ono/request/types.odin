package request

// Header_Pair holds a header name and value.
Header_Pair :: struct {
	name:  string,
	value: string,
}

// Cookie holds the attributes of one Set-Cookie header, for set_cookie.
// Memory: the texts are copied into the answer at set_cookie; the cookie may die after the call.
Cookie :: struct {
	name:      string, // Cookie name. Empty makes set_cookie return false.
	value:     string, // Cookie value, sent as-is.
	path:      string, // Path attribute. Empty leaves it out.
	domain:    string, // Domain attribute. Empty leaves it out.
	max_age:   int, // Seconds to live. 0 leaves it out; a negative value sends Max-Age=0 (delete).
	http_only: bool, // Send HttpOnly when true.
	secure:    bool, // Send Secure when true.
	same_site: string, // SameSite value, such as "Lax", "Strict" or "None". Empty leaves it out.
}
