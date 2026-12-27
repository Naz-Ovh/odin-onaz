package metrics

import "onaz:ono/request"

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip

// Config configures the Prometheus metrics middleware. The zero value serves /metrics to
// loopback and Unix socket peers. Settings are copied at registration.
Config :: struct {
	path:        string, // GET path of the scrape endpoint. Empty = "/metrics". Must be an absolute path.
	name_prefix: string, // Prefix for every metric name. Empty adds none.
	buckets:     []f64, // Histogram upper bounds in seconds, increasing. Empty = the standard ladder.
	allow:       []string, // Addresses or networks that may scrape, plus "unix". Empty = loopback and Unix.
	skip:        Skip, // Leaves the request uncounted when true. Nil never skips.
}
