package detect

import "core:strings"

Pattern_Kind :: enum {
	Prefix,
	Exact,
	Any_Query,
}

Pattern :: struct {
	kind:  Pattern_Kind,
	value: string,
}

pattern_destroy :: proc(p: Pattern, allocator := context.allocator) {
	free_string(p.value, allocator)
}

patterns_destroy :: proc(list: [dynamic]Pattern, allocator := context.allocator) {
	for p in list {
		pattern_destroy(p, allocator)
	}
	delete(list)
}

pattern_matches :: proc(p: Pattern, url: string, allocator := context.allocator) -> bool {
	switch p.kind {
	case .Prefix:
		return strings.has_prefix(url, p.value)
	case .Exact:
		a := without_signing_params(url, allocator)
		defer free_string(a, allocator)
		b := without_signing_params(p.value, allocator)
		defer free_string(b, allocator)
		return a == b
	case .Any_Query:
		base := without_query_str(url, context.temp_allocator)
		return base == p.value
	}
	return false
}

is_segment_url :: proc(url: string, patterns: []Pattern, allocator := context.allocator) -> bool {
	for p in patterns {
		if pattern_matches(p, url, allocator) {
			return true
		}
	}
	return false
}

directory_of :: proc(url: string) -> string {
	path := url
	if q := strings.index_byte(path, '?'); q >= 0 {
		path = path[:q]
	}
	if slash := strings.last_index_byte(path, '/'); slash >= 0 {
		return path[:slash]
	}
	return ""
}

common_prefix_len :: proc(a, b: string) -> int {
	n := len(a) < len(b) ? len(a) : len(b)
	i := 0
	for i < n && a[i] == b[i] {
		i += 1
	}
	return i
}

segment_patterns :: proc(urls: []string, allocator := context.allocator) -> [dynamic]Pattern {
	out := make([dynamic]Pattern, allocator)
	if len(urls) == 0 {
		return out
	}
	all_same := true
	for u in urls {
		if u != urls[0] {
			all_same = false
			break
		}
	}
	if all_same {
		append(&out, Pattern{kind = .Exact, value = clone_string(urls[0], allocator)})
		return out
	}
	start := 0
	for end := 1; end <= len(urls); end += 1 {
		if end < len(urls) && directory_of(urls[end]) == directory_of(urls[start]) {
			continue
		}
		prefix := urls[start]
		for i := start + 1; i < end; i += 1 {
			prefix = prefix[:common_prefix_len(prefix, urls[i])]
		}
		exists := false
		for p in out {
			if p.kind == .Prefix && p.value == prefix {
				exists = true
				break
			}
		}
		if !exists {
			append(&out, Pattern{kind = .Prefix, value = clone_string(prefix, allocator)})
		}
		start = end
	}
	return out
}

dash_segment_patterns :: proc(mpd: Mpd, allocator := context.allocator) -> [dynamic]Pattern {
	out := make([dynamic]Pattern, allocator)
	add_pattern := proc(out: ^[dynamic]Pattern, p: Pattern, allocator := context.allocator) {
		for existing in out^ {
			if existing.kind == p.kind && existing.value == p.value {
				pattern_destroy(p, allocator)
				return
			}
		}
		append(out, p)
	}
	for period in mpd.periods {
		for set in period.sets {
			for rep in set.representations {
				switch a in rep.addressing {
				case File_Addressing:
					add_pattern(&out, Pattern{kind = .Any_Query, value = without_query_str(a.url, allocator)}, allocator)
				case Indexed_Addressing:
					add_pattern(&out, Pattern{kind = .Any_Query, value = without_query_str(a.url, allocator)}, allocator)
				case Segments_Addressing:
					urls := make([dynamic]string, context.temp_allocator)
					if a.has_init {
						append(&urls, a.init.url)
					}
					for seg in a.media {
						append(&urls, seg.url)
					}
					pats := segment_patterns(urls[:], allocator)
					for p in pats {
						if p.kind == .Exact {
							transformed := Pattern{kind = .Any_Query, value = without_query_str(p.value, allocator)}
							pattern_destroy(p, allocator)
							add_pattern(&out, transformed, allocator)
						} else {
							add_pattern(&out, p, allocator)
						}
					}
					delete(pats)
					delete(urls)
				case nil:
				}
			}
		}
	}
	return out
}

