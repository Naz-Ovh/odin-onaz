package session

import "onaz:ono/request"

Skip :: request.Skip

Store :: enum u8 {
	Cookie,
	Memory,
}

Config :: struct {
	store:            Store,
	secret:           []u8,
	secrets:          [][]u8,
	cookie_name:      string,
	path:             string,
	domain:           string,
	same_site:        string,
	insecure:         bool,
	lifetime_seconds: int,
	idle_seconds:     int,
	max_sessions:     int,
	max_bytes:        int,
	skip:             Skip,
}
