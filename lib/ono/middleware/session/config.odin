package session

import "onaz:ono/request"
import rstore "onaz:ono/middleware/redis_store"

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip

// Store selects where session data lives. Cookie is the zero value.
Store :: enum u8 {
	Cookie, // Encrypted in the cookie itself. No server memory.
	Memory, // Shared bounded memory per app, keyed by a cookie id.
	Redis, // A redis_store.Store shared between servers.
}

// Config configures sessions. Keys, values and the id are read with get, set, remove, destroy
// and renew in this package. Settings are copied at registration.
// Fails: a missing or wrong-size key (32 bytes), both secret forms, SameSite=None without
// Secure, a bad cookie setting, or a negative or oversized limit becomes an app_error.
Config :: struct {
	store:            Store, // Where data lives. Cookie (0) needs no server state.
	secret:           []u8, // The one 32-byte key. Use secret or secrets, not both. Required.
	secrets:          [][]u8, // Rotation keys, each 32 bytes, the first one signs. 1 to 16 keys. Use one form only.
	cookie_name:      string, // Session cookie name. Empty = "session".
	path:             string, // Cookie Path. Empty = "/".
	domain:           string, // Cookie Domain. Empty leaves it out.
	same_site:        string, // "Lax", "Strict" or "None". Empty = "Lax".
	insecure:         bool, // Sends the cookie without Secure when true. Never with SameSite=None.
	lifetime_seconds: int, // Absolute session life in seconds. 0 = 86400.
	idle_seconds:     int, // Idle expiry in seconds. 0 means no idle expiry.
	max_sessions:     int, // Memory and Redis stores: most sessions kept. 0 = 1024.
	max_bytes:        int, // Memory and Redis stores: most session bytes kept. 0 = 1 MiB.
	skip:             Skip, // Skips sessions for the request when true. Nil never skips.
	redis:            ^rstore.Store, // Shared store for Store.Redis. Nil is an app_error there; set only with Redis.
}
