package middleware

import "core:strings"
import "onaz:net/loop"
import "onaz:ono/request"

// Timeout limits late and blocking handlers.
Timeout :: struct {
	seconds: int,
	status:  u16,
	message: string,
	skip:    Skip,
}

// timeout_prepare checks the settings and copies the message into app memory.
timeout_prepare :: proc(cfg: Timeout, env: ^Prepare_Env) -> Prepared {
	if cfg.seconds < 0 {
		return Prepared{problem = "seconds must not be negative"}
	}
	if cfg.status != 0 && (cfg.status < 400 || cfg.status > 599) {
		return Prepared{problem = "status must be a 4xx or 5xx code"}
	}
	d, p := prepared_new(env, request.Timeout_Data)
	if d == nil {
		return p
	}
	seconds := cfg.seconds if cfg.seconds > 0 else 30
	if limit := int(loop.MAX_TIMER_MS / 1000); seconds > limit {
		seconds = limit
	}
	message := cfg.message if len(cfg.message) > 0 else "Gateway Timeout"
	copied, err := strings.clone(message, env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	d.seconds = seconds
	d.status = cfg.status if cfg.status != 0 else 504
	d.message = copied
	d.skip = cfg.skip
	return Prepared{data = d}
}

// timeout_run records the limit for this request. A tighter inner limit wins.
timeout_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^request.Timeout_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if cur := c._timeout; cur == nil || d.seconds <= cur.seconds {
		c._timeout = d
	}
	return next(c)
}
