package glob

import "core:mem"
import "core:strings"

@(private)
is_meta :: proc(c: u8, opts: Options) -> bool {
	switch c {
	case '*', '?', '[', ']', '\\':
		return true
	case '{', '}':
		return opts.allow_braces
	case:
		return false
	}
}

@(private)
is_plain_text :: proc(s: string, opts: Options) -> bool {
	for i in 0..<len(s) {
		if is_meta(s[i], opts) {
			return false
		}
	}
	return true
}

@(private)
classify_extension :: proc(p: ^Pattern) -> bool {
	pat := p.pattern
	star := 0
	base_only := true
	if strings.has_prefix(pat, "**/") {
		star = 3
		base_only = false
	}
	if star >= len(pat) || pat[star] != '*' {
		return false
	}
	rest := pat[star + 1:]
	if len(rest) < 2 || rest[0] != '.' {
		return false
	}
	if strings.contains(rest, "/") || !is_plain_text(rest, p.opts) {
		return false
	}
	p.kind = .Extension
	p.literal = rest
	p.base_only = base_only
	return true
}

@(private)
classify_prefix :: proc(p: ^Pattern) -> bool {
	pat := p.pattern
	if len(pat) <= 3 || !strings.has_suffix(pat, "/**") {
		return false
	}
	head := pat[:len(pat) - 3]
	if len(head) == 0 || !is_plain_text(head, p.opts) {
		return false
	}
	p.kind = .Prefix
	p.literal = pat[:len(pat) - 2]
	return true
}

@(private)
classify_contains :: proc(p: ^Pattern) -> bool {
	pat := p.pattern
	if len(pat) <= 6 || !strings.has_prefix(pat, "**/") || !strings.has_suffix(pat, "/**") {
		return false
	}
	middle := pat[3:len(pat) - 3]
	if len(middle) == 0 || !is_plain_text(middle, p.opts) {
		return false
	}
	p.kind = .Contains
	p.literal = pat[3:len(pat) - 2]
	return true
}

@(private)
extract_prefilter :: proc(p: ^Pattern) {
	pat := p.pattern
	prefix_end := 0
	for prefix_end < len(pat) && !is_meta(pat[prefix_end], p.opts) {
		prefix_end += 1
	}
	suffix_start := len(pat)
	for suffix_start > prefix_end && !is_meta(pat[suffix_start - 1], p.opts) {
		suffix_start -= 1
	}
	pre_end := prefix_end
	for pre_end > 0 && pat[pre_end - 1] == '/' {
		pre_end -= 1
	}
	if pre_end > 0 {
		p.pre_prefix = pat[:pre_end]
	}
	suf_start := suffix_start
	for suf_start < len(pat) && pat[suf_start] == '/' {
		suf_start += 1
	}
	if suf_start < len(pat) {
		p.pre_suffix = pat[suf_start:]
	}
}

@(private)
classify_pattern :: proc(p: ^Pattern) {
	pat := p.pattern
	if classify_extension(p) || classify_prefix(p) || classify_contains(p) {
		return
	}
	star := -1
	other_meta := false
	for i in 0..<len(pat) {
		c := pat[i]
		if c == '*' {
			if star >= 0 {
				other_meta = true
			} else {
				star = i
			}
		} else if is_meta(c, p.opts) {
			other_meta = true
		}
	}
	if !other_meta {
		if star < 0 {
			p.kind = .Exact
			p.literal = pat
			return
		}
		p.kind = .General
		p.star_middle = true
		p.pre_prefix = pat[:star]
		p.pre_suffix = pat[star + 1:]
		return
	}
	p.kind = .General
	extract_prefilter(p)
}

// compile validates and compiles a pattern with owned pattern bytes.
compile :: proc(pattern: string, opts := DEFAULT_OPTIONS, allocator := context.allocator) -> (p: Pattern, err: Error) {
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	err = validate(pattern, opts)
	if err != .None {
		return {}, err
	}
	owned, cerr := strings.clone(pattern, alloc)
	if cerr != nil {
		return {}, .Out_Of_Memory
	}
	p = Pattern{
		opts = opts,
		pattern = owned,
		allocator = alloc,
	}
	classify_pattern(&p)
	return p, .None
}

// pattern_destroy releases the compiled pattern's owned bytes.
pattern_destroy :: proc(p: ^Pattern) {
	if p == nil {
		return
	}
	if len(p.pattern) > 0 {
		delete(p.pattern, p.allocator)
	}
	p^ = {}
}

@(private)
contains_delimited :: proc(path, needle: string) -> bool {
	if len(needle) == 0 || len(path) < len(needle) {
		return false
	}
	limit := len(path) - len(needle)
	for i := 0; i <= limit; i += 1 {
		if i > 0 && path[i - 1] != '/' {
			continue
		}
		if path[i] == needle[0] && path[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

// #no_bounds_check proof: plen + slen <= total guarantees suffix indexes and
// the middle scan stay within path, and prefix/suffix slices match their lengths.
@(private)
star_middle_match :: proc(p: ^Pattern, path: string) -> bool #no_bounds_check {
	pre := p.pre_prefix
	suf := p.pre_suffix
	plen := len(pre)
	slen := len(suf)
	total := len(path)
	if plen + slen > total {
		return false
	}
	for i in 0..<plen {
		if path[i] != pre[i] {
			return false
		}
	}
	suf_start := total - slen
	for i in 0..<slen {
		if path[suf_start + i] != suf[i] {
			return false
		}
	}
	for i in plen..<suf_start {
		if path[i] == '/' {
			return false
		}
	}
	return true
}

@(private)
general_prefilter_ok :: proc(p: ^Pattern, path: string) -> bool {
	if p.opts.case_insensitive || p.opts.normalize_separators {
		return true
	}
	pre := p.pre_prefix
	suf := p.pre_suffix
	if len(pre) + len(suf) > len(path) {
		return false
	}
	if len(pre) > 0 && path[:len(pre)] != pre {
		return false
	}
	if len(suf) > 0 && path[len(path) - len(suf):] != suf {
		return false
	}
	return true
}

// pattern_match reports whether path matches the compiled pattern, allocating nothing.
pattern_match :: proc(p: ^Pattern, path: string) -> bool {
	if p == nil {
		return false
	}
	if p.opts.case_insensitive || p.opts.normalize_separators {
		matched, _ := match_validated(p.pattern, path, p.opts)
		return matched
	}
	switch p.kind {
	case .Exact:
		return path == p.literal
	case .Extension:
		if !strings.has_suffix(path, p.literal) {
			return false
		}
		if p.base_only {
			for i in 0..<len(path) {
				if path[i] == '/' {
					return false
				}
			}
		}
		return true
	case .Prefix:
		return strings.has_prefix(path, p.literal)
	case .Contains:
		return contains_delimited(path, p.literal)
	case .General:
		if p.star_middle {
			return star_middle_match(p, path)
		}
		if !general_prefilter_ok(p, path) {
			return false
		}
		matched, _ := match_validated(p.pattern, path, p.opts)
		return matched
	}
	return false
}

@(private)
hash_string :: proc(s: string) -> u64 {
	h := u64(14695981039346656037)
	for i in 0..<len(s) {
		h = (h ~ u64(s[i])) * u64(1099511628211)
	}
	return h
}

@(private)
set_map_rehash :: proc(heads: ^[]int, entries: ^[dynamic]Set_Entry, allocator: mem.Allocator) -> bool {
	new_cap := 16
	if len(heads^) > 0 {
		new_cap = len(heads^) * 2
	}
	new_heads, merr := make([]int, new_cap, allocator)
	if merr != nil {
		return false
	}
	for i in 0..<new_cap {
		new_heads[i] = -1
	}
	mask := u64(new_cap - 1)
	for i in 0..<len(entries^) {
		slot := int(hash_string(entries[i].key) & mask)
		entries[i].next = new_heads[slot]
		new_heads[slot] = i
	}
	if len(heads^) > 0 {
		delete(heads^, allocator)
	}
	heads^ = new_heads
	return true
}

@(private)
set_map_insert :: proc(heads: ^[]int, entries: ^[dynamic]Set_Entry, key: string, index: int, allocator: mem.Allocator) -> bool {
	if len(heads^) == 0 || (len(entries^) + 1) * 2 >= len(heads^) {
		if !set_map_rehash(heads, entries, allocator) {
			return false
		}
	}
	eidx := len(entries^)
	if _, aerr := append(entries, Set_Entry{key = key, index = index, next = -1}); aerr != nil {
		return false
	}
	mask := u64(len(heads^) - 1)
	slot := int(hash_string(key) & mask)
	entries[eidx].next = heads^[slot]
	heads^[slot] = eidx
	return true
}

@(private)
set_map_lookup :: proc(heads: []int, entries: []Set_Entry, key: string) -> int {
	if len(heads) == 0 {
		return -1
	}
	mask := u64(len(heads) - 1)
	slot := int(hash_string(key) & mask)
	for idx := heads[slot]; idx >= 0; idx = entries[idx].next {
		if entries[idx].key == key {
			return idx
		}
	}
	return -1
}

// set_init initializes an empty Glob_Set with options and allocator.
set_init :: proc(s: ^Glob_Set, opts := DEFAULT_OPTIONS, allocator := context.allocator) {
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	s^ = {}
	s.opts = opts
	s.allocator = alloc
}

// set_destroy frees all compiled rules and hash indexes in a Glob_Set.
set_destroy :: proc(s: ^Glob_Set) {
	if s == nil {
		return
	}
	for i in 0..<len(s.rules) {
		pattern_destroy(&s.rules[i])
	}
	if len(s.rules) > 0 {
		delete(s.rules)
	}
	if len(s.exact_entries) > 0 {
		delete(s.exact_entries)
	}
	if len(s.ext_entries) > 0 {
		delete(s.ext_entries)
	}
	if len(s.exact_heads) > 0 {
		delete(s.exact_heads, s.allocator)
	}
	if len(s.ext_heads) > 0 {
		delete(s.ext_heads, s.allocator)
	}
	s^ = {}
}

// set_add compiles and appends one pattern, returning its rule index.
set_add :: proc(s: ^Glob_Set, pattern: string) -> (index: int, err: Error) {
	if s.allocator.procedure == nil {
		s.allocator = context.allocator
	}
	p, cerr := compile(pattern, s.opts, s.allocator)
	if cerr != .None {
		return -1, cerr
	}
	index = len(s.rules)
	if _, aerr := append(&s.rules, p); aerr != nil {
		pattern_destroy(&p)
		return -1, .Out_Of_Memory
	}
	fast := !s.opts.case_insensitive && !s.opts.normalize_separators
	ok := true
	if fast && p.kind == .Exact {
		ok = set_map_insert(&s.exact_heads, &s.exact_entries, p.literal, index, s.allocator)
	} else if fast && p.kind == .Extension {
		ok = set_map_insert(&s.ext_heads, &s.ext_entries, p.literal, index, s.allocator)
	}
	if !ok {
		pop(&s.rules)
		pattern_destroy(&p)
		return -1, .Out_Of_Memory
	}
	return index, .None
}

@(private)
set_ext_matches :: proc(s: ^Glob_Set, suffix: string, path_has_sep: bool) -> bool {
	if len(s.ext_heads) == 0 {
		return false
	}
	mask := u64(len(s.ext_heads) - 1)
	slot := int(hash_string(suffix) & mask)
	for idx := s.ext_heads[slot]; idx >= 0; idx = s.ext_entries[idx].next {
		entry := s.ext_entries[idx]
		if entry.key != suffix {
			continue
		}
		rule := &s.rules[entry.index]
		if !rule.base_only || !path_has_sep {
			return true
		}
	}
	return false
}

// set_match_any reports whether any rule in the set matches path.
set_match_any :: proc(s: ^Glob_Set, path: string) -> bool {
	if s == nil || len(s.rules) == 0 {
		return false
	}
	fast := !s.opts.case_insensitive && !s.opts.normalize_separators
	if fast {
		if set_map_lookup(s.exact_heads, s.exact_entries[:], path) >= 0 {
			return true
		}
		if len(s.ext_entries) > 0 {
			has_sep := false
			for i in 0..<len(path) {
				if path[i] == '/' {
					has_sep = true
					break
				}
			}
			for i := len(path) - 1; i >= 0; i -= 1 {
				if path[i] == '.' && set_ext_matches(s, path[i:], has_sep) {
					return true
				}
			}
		}
	}
	for i in 0..<len(s.rules) {
		rule := &s.rules[i]
		if fast && (rule.kind == .Exact || rule.kind == .Extension) {
			continue
		}
		if pattern_match(rule, path) {
			return true
		}
	}
	return false
}

// set_match_indices writes matching rule indices in ascending order into out.
set_match_indices :: proc(s: ^Glob_Set, path: string, out: []int) -> int {
	if s == nil || len(out) == 0 {
		return 0
	}
	written := 0
	for i in 0..<len(s.rules) {
		if written >= len(out) {
			break
		}
		if pattern_match(&s.rules[i], path) {
			out[written] = i
			written += 1
		}
	}
	return written
}
