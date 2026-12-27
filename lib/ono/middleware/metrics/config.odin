package metrics

import "onaz:ono/request"

Skip :: request.Skip

Config :: struct {
	path:        string,
	name_prefix: string,
	buckets:     []f64,
	allow:       []string,
	skip:        Skip,
}
