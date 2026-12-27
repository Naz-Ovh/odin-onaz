package middleware

import "core:strings"

// Body_Limit configures the maximum body size.
Body_Limit :: struct {
	max_bytes: u64,
	message:   string,
	skip:      Skip,
}

Body_Limit_Data :: struct {
	max_bytes: u64,
	message:   string,
	skip:      Skip,
}

body_limit_prepare :: proc(cfg: Body_Limit, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Body_Limit_Data)
	if d == nil {
		return p
	}
	message := cfg.message if len(cfg.message) > 0 else "Payload Too Large"
	copy, err := strings.clone(message, env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	d.max_bytes, d.message, d.skip = cfg.max_bytes, copy, cfg.skip
	return p
}

body_limit_run ::  #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	_ = data
	return next(c)
}
