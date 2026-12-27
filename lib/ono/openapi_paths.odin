package ono

import "core:fmt"

// Path_Param_Kind tells how much of a path a parameter takes.
@(private)
Path_Param_Kind :: enum u8 {
	One, // A `:name`: one segment.
	Middle_Star, // A `*` in the middle: one segment with no name.
	Rest, // A last `*` or `*name`: the rest of the path, slashes included.
}

// Path_Param is one parameter of an OpenAPI path.
@(private)
Path_Param :: struct {
	name:  string, // The name the route has. It points into the pattern, or into the buffer of path_variant for a star.
	shown: string, // The name in the document: the same, or the name that the first route of the same path shape uses.
	rule:  string, // The rule of the route, or empty.
	kind:  Path_Param_Kind,
}

// wildcard_name makes the name of a `*` that has none. It is "wildcard", "wildcard_2" and so on,
// and it never equals a name of the pattern.
@(private)
wildcard_name :: proc(pattern: string, n: int, buf: []u8) -> string {
	for i := n; ; i += 1 {
		name := fmt.bprintf(buf, "wildcard_%d", i) if i > 1 else fmt.bprintf(buf, "wildcard")
		if !pattern_has_param(pattern, name) {
			return name
		}
	}
}

// path_variant writes the OpenAPI path of a pattern without its last `drop` optional parameters, and
// appends the parameters of that path. Names of stars are written into names, which must not move
// while the parameters are in use, so it is reserved by the caller (512 bytes are enough).
// It returns false when memory ran out.
@(private)
path_variant :: proc(pattern: string, drop: int, out: ^[dynamic]u8, params: ^[dynamic]Path_Param, names: ^[dynamic]u8) -> bool {
	ok := true
	info, _ := validate_pattern(pattern)
	first_dropped := info.optional - drop
	optional_seen := 0
	stars := 0
	start := 1
	has := len(pattern) > 1
	for has {
		text, next, more := advance_segment(pattern, start)
		seg, _ := parse_segment(text, more)
		start = next
		has = more
		if seg.kind == .Param && seg.optional {
			optional_seen += 1
			if optional_seen > first_dropped {
				continue
			}
		}
		put_chr(out, '/', &ok)
		switch seg.kind {
		case .Static:
			put_str(out, text, &ok)
		case .Param:
			put_chr(out, '{', &ok)
			put_str(out, seg.name, &ok)
			put_chr(out, '}', &ok)
			if _, err := append(params, Path_Param{name = seg.name, shown = seg.name, rule = seg.rule, kind = .One}); err != nil {
				ok = false
			}
		case .Star, .Wild:
			name := seg.name
			if seg.kind == .Star || name == "*" {
				stars += 1
				buf: [32]u8
				made := wildcard_name(pattern, stars, buf[:])
				at := len(names^)
				put_str(names, made, &ok)
				name = string(names[at:])
			}
			put_chr(out, '{', &ok)
			put_str(out, name, &ok)
			put_chr(out, '}', &ok)
			kind := Path_Param_Kind.Middle_Star if seg.kind == .Star else .Rest
			if _, err := append(params, Path_Param{name = name, shown = name, kind = kind}); err != nil {
				ok = false
			}
		}
	}
	if len(out^) == 0 {
		put_chr(out, '/', &ok)
	}
	return ok
}

// shape_of writes the shape of a path: the path with every `{name}` turned into `{}`. Two paths
// with the same shape are the same templated path for OpenAPI. It returns the number of parameters.
@(private)
shape_of :: proc(path: string, out: ^[dynamic]u8, ok: ^bool) -> int {
	count := 0
	skipping := false
	for c in transmute([]u8)path {
		switch {
		case c == '{':
			skipping = true
			count += 1
			put_str(out, "{}", ok)
		case c == '}':
			skipping = false
		case !skipping:
			put_chr(out, c, ok)
		}
	}
	return count
}

// shape_fill writes a shape with the names put into its `{}` in order.
@(private)
shape_fill :: proc(shape: string, names: []string, out: ^[dynamic]u8, ok: ^bool) {
	n := 0
	i := 0
	for i < len(shape) {
		if shape[i] == '{' && i + 1 < len(shape) && shape[i + 1] == '}' {
			put_chr(out, '{', ok)
			put_str(out, names[n], ok)
			put_chr(out, '}', ok)
			n += 1
			i += 2
			continue
		}
		put_chr(out, shape[i], ok)
		i += 1
	}
}
