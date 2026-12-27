package request

// Header_Pair holds a header name and value.
Header_Pair :: struct {
	name:  string,
	value: string,
}

// Cookie holds the attributes of a response cookie.
Cookie :: struct {
	name:      string,
	value:     string,
	path:      string,
	domain:    string,
	max_age:   int,
	http_only: bool,
	secure:    bool,
	same_site: string,
}
