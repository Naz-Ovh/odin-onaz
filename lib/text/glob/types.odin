package glob

import "core:mem"

// Error reports pattern validation and allocation failures.
Error :: enum u8 {
	None,
	Invalid_Pattern,
	Unclosed_Bracket,
	Unclosed_Brace,
	Too_Many_Braces,
	Out_Of_Memory,
}

// Options tunes matching. DEFAULT_OPTIONS enables brace alternatives.
Options :: struct {
	case_insensitive:    bool,
	normalize_separators: bool,
	allow_braces:        bool,
}

DEFAULT_OPTIONS :: Options{allow_braces = true}

// MAX_BRACE_DEPTH bounds nested brace alternatives in one pattern.
MAX_BRACE_DEPTH :: 8

// MAX_VIEW_PARTS bounds expanded pattern slices held on the stack.
MAX_VIEW_PARTS :: 65

// Pattern_Kind selects the compiled fast path for a pattern.
Pattern_Kind :: enum u8 {
	Exact,
	Extension,
	Prefix,
	Contains,
	General,
}

// Pattern is one compiled glob pattern with owned pattern bytes.
Pattern :: struct {
	kind:        Pattern_Kind,
	opts:        Options,
	pattern:     string,
	literal:     string,
	base_only:   bool,
	star_middle: bool,
	pre_prefix:  string,
	pre_suffix:  string,
	allocator:   mem.Allocator,
}

// Set_Entry links one hash bucket entry back to a compiled rule index.
Set_Entry :: struct {
	key:   string,
	index: int,
	next:  int,
}

// Glob_Set holds compiled rules plus exact and extension hash indexes.
Glob_Set :: struct {
	rules:         [dynamic]Pattern,
	opts:          Options,
	allocator:     mem.Allocator,
	exact_heads:   []int,
	exact_entries: [dynamic]Set_Entry,
	ext_heads:     []int,
	ext_entries:   [dynamic]Set_Entry,
}

// Gitignore_Rule is one parsed .gitignore line.
Gitignore_Rule :: struct {
	pattern:  Pattern,
	negated:  bool,
	dir_only: bool,
	anchored: bool,
}

// Gitignore owns the rules parsed from a .gitignore source.
Gitignore :: struct {
	rules:     [dynamic]Gitignore_Rule,
	allocator: mem.Allocator,
}

// Pattern_View is a small stack-only concatenation of pattern slices.
Pattern_View :: struct {
	parts: [MAX_VIEW_PARTS]string,
	count: int,
	total: int,
}

@(private)
pv_make :: proc(s: string) -> Pattern_View {
	v: Pattern_View = ---
	v.count = 0
	v.total = 0
	if len(s) > 0 {
		v.parts[0] = s
		v.count = 1
		v.total = len(s)
	}
	return v
}

@(private)
pv_at :: #force_inline proc(v: ^Pattern_View, idx: int) -> u8 {
	if v.count == 1 {
		return v.parts[0][idx]
	}
	cur := 0
	for i in 0..<v.count {
		part := v.parts[i]
		if idx < cur + len(part) {
			return part[idx - cur]
		}
		cur += len(part)
	}
	return 0
}

@(private)
pv_append_range :: proc(out: ^Pattern_View, v: ^Pattern_View, start, end: int) -> bool {
	if start < 0 || end < start || end > v.total {
		return false
	}
	if start == end {
		return true
	}
	cur := 0
	for i in 0..<v.count {
		part := v.parts[i]
		part_end := cur + len(part)
		lo := max(start, cur)
		hi := min(end, part_end)
		if lo < hi {
			if out.count >= MAX_VIEW_PARTS {
				return false
			}
			slice := part[lo - cur:hi - cur]
			out.parts[out.count] = slice
			out.count += 1
			out.total += len(slice)
		}
		cur = part_end
	}
	return true
}

@(private)
pv_skip_class :: proc(v: ^Pattern_View, open, end: int) -> int {
	i := open + 1
	if i < end && (pv_at(v, i) == '!' || pv_at(v, i) == '^') {
		i += 1
	}
	first := true
	for i < end {
		c := pv_at(v, i)
		if c == '\\' {
			i += 2
			continue
		}
		if c == ']' && !first {
			return i + 1
		}
		first = false
		i += 1
	}
	return end
}

@(private)
Seg :: struct {
	start: int,
	end:   int,
	next:  int,
	ok:    bool,
}

@(private)
pv_next_seg :: proc(v: ^Pattern_View, pos: int) -> Seg {
	if pos < 0 || pos > v.total {
		return {}
	}
	if v.count == 1 {
		s := v.parts[0]
		i := pos
		for i < len(s) {
			c := s[i]
			if c == '\\' {
				i += 2
				continue
			}
			if c == '[' {
				i += 1
				if i < len(s) && (s[i] == '!' || s[i] == '^') {
					i += 1
				}
				first := true
				for i < len(s) {
					if s[i] == '\\' {
						i += 2
						continue
					}
					if s[i] == ']' && !first {
						i += 1
						break
					}
					first = false
					i += 1
				}
				continue
			}
			if c == '/' {
				return Seg{start = pos, end = i, next = i + 1, ok = true}
			}
			i += 1
		}
		return Seg{start = pos, end = len(s), next = -1, ok = true}
	}
	i := pos
	for i < v.total {
		c := pv_at(v, i)
		if c == '\\' {
			i += 2
			continue
		}
		if c == '[' {
			i = pv_skip_class(v, i, v.total)
			continue
		}
		if c == '/' {
			return Seg{start = pos, end = i, next = i + 1, ok = true}
		}
		i += 1
	}
	return Seg{start = pos, end = v.total, next = -1, ok = true}
}

@(private)
path_is_sep :: #force_inline proc(c: u8, opts: Options) -> bool {
	return c == '/' || (opts.normalize_separators && c == '\\')
}

@(private)
path_next_seg :: proc(path: string, pos: int, opts: Options) -> Seg {
	if pos < 0 || pos > len(path) {
		return {}
	}
	i := pos
	for i < len(path) {
		if path_is_sep(path[i], opts) {
			return Seg{start = pos, end = i, next = i + 1, ok = true}
		}
		i += 1
	}
	return Seg{start = pos, end = len(path), next = -1, ok = true}
}

@(private)
validate_class :: proc(s: string, open: int) -> (next: int, err: Error) {
	i := open + 1
	n := len(s)
	if i < n && (s[i] == '!' || s[i] == '^') {
		i += 1
	}
	first := true
	for i < n {
		c := s[i]
		if c == '\\' {
			if i + 1 >= n {
				return n, .Unclosed_Bracket
			}
			i += 2
			continue
		}
		if c == ']' && !first {
			return i + 1, .None
		}
		first = false
		i += 1
	}
	return n, .Unclosed_Bracket
}

// validate checks glob syntax without allocating.
validate :: proc(pattern: string, opts := DEFAULT_OPTIONS) -> Error {
	depth := 0
	i := 0
	n := len(pattern)
	for i < n {
		c := pattern[i]
		switch c {
		case '\\':
			if i + 1 >= n {
				return .Invalid_Pattern
			}
			i += 2
		case '[':
			next, err := validate_class(pattern, i)
			if err != .None {
				return err
			}
			i = next
		case '{':
			if opts.allow_braces {
				depth += 1
				if depth > MAX_BRACE_DEPTH {
					return .Too_Many_Braces
				}
			}
			i += 1
		case '}':
			if opts.allow_braces && depth > 0 {
				depth -= 1
			}
			i += 1
		case:
			i += 1
		}
	}
	if opts.allow_braces && depth > 0 {
		return .Unclosed_Brace
	}
	return .None
}
