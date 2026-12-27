package session

import "onaz:ono/request"
import rstore "onaz:ono/middleware/redis_store"

Skip :: request.Skip

Store :: enum u8 {
	Cookie,
	Memory,
	Redis,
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
	redis:            ^rstore.Store,
}
