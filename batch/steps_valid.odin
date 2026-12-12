package batch

// Fast-forward helpers for the token steppers in batch.odin: jumping
// the moving end past runs of invalid scalars instead of stepping
// through them one by one.

// steps_skip_invalid_front / _back jump the moving end past a run of
// invalid scalars (surrogates, below 0 or past U+10FFFF) instead of
// stepping through it one by one: a range starting past U+10FFFF
// would otherwise iterate billions of values before the first valid
// token. The jump clamps to the other end, which the iterator then
// yields once (and marks done), so stepping still terminates exactly
// at the far end.
steps_skip_invalid_front :: proc "contextless" (s: ^Steps, n: i64) {
	if s.done {
		return
	}
	if !s.down {
		target, has := next_valid_after(n)
		if !has || target > s.back {
			s.front = s.back
		} else {
			s.front = target
		}
	} else {
		target, has := prev_valid_before(n)
		if !has || target < s.back {
			s.front = s.back
		} else {
			s.front = target
		}
	}
}

steps_skip_invalid_back :: proc "contextless" (s: ^Steps, n: i64) {
	if s.done {
		return
	}
	if !s.down {
		target, has := prev_valid_before(n)
		if !has || target < s.front {
			s.back = s.front
		} else {
			s.back = target
		}
	} else {
		target, has := next_valid_after(n)
		if !has || target > s.front {
			s.back = s.front
		} else {
			s.back = target
		}
	}
}

// next_valid_after is the smallest valid scalar strictly past n.
next_valid_after :: proc "contextless" (n: i64) -> (i64, bool) {
	if n < 0 {
		return 0, true
	}
	if n >= 0xd800 && n <= 0xdfff {
		return 0xe000, true
	}
	if n > 0x10ffff {
		return 0, false
	}
	return n + 1, true
}

// prev_valid_before is the largest valid scalar strictly below n.
prev_valid_before :: proc "contextless" (n: i64) -> (i64, bool) {
	if n > 0x10ffff {
		return 0x10ffff, true
	}
	if n >= 0xd800 && n <= 0xdfff {
		return 0xd7ff, true
	}
	if n < 0 {
		return 0, false
	}
	return n - 1, true
}

