package ono

// The old names of the built-in middleware. The constants `cors`, `timing` and `zstd` (in their own
// files) are what use, group and the route procedures take. The procedures here are for a middleware
// of your own that calls them. They prepare their settings for each request, so use the constants
// when you can.

// cors_middleware applies the CORS settings of App_Options.cors.
cors_middleware :: proc(c: ^Ctx($S)) -> Res {
	return cors_with(c, cors)
}

// timing_middleware measures the rest of the chain and sets the timing headers.
timing_middleware :: proc(c: ^Ctx($S)) -> Res {
	return timing_with(c, timing)
}

// zstd_middleware compresses Body answers with the settings of App_Options.zstd.
zstd_middleware :: proc(c: ^Ctx($S)) -> Res {
	return zstd_with(c, zstd)
}
