package middleware

import "core:strings"

// Body_Limit refuses a request whose body is over max_bytes, before the body is read. The
// innermost limit wins, also across a mounted app. Put it outside some().
// Fails: 413 with message for an oversized body. Settings are copied at registration.
Body_Limit :: struct {
	max_bytes: u64, // Largest accepted body in bytes. 0 permits only an empty body.
	message:   string, // Refusal text. Empty = "Payload Too Large".
	skip:      Skip, // Skips this limit for a request when true (read at head time). Nil never skips.
}

// Internal: the prepared Body_Limit of one registration.
Body_Limit_Data :: struct {
	max_bytes: u64,
	message:   string,
	skip:      Skip,
}

// Internal: prepares a Body_Limit: copies the message into app memory.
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

// Internal: the chain step of a Body_Limit. The limit itself is enforced before the body arrives.
body_limit_run ::  #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	_ = data
	return next(c)
}
