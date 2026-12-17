package glob

import "core:mem"

GITIGNORE_OPTS :: Options{
	case_insensitive = false,
	normalize_separators = false,
	allow_braces = false,
}

@(private)
trim_trailing_spaces :: proc(line: string) -> string {
	end := len(line)
	for end > 0 && line[end - 1] == ' ' {
		bs := 0
		j := end - 2
		for j >= 0 && line[j] == '\\' {
			bs += 1
			j -= 1
		}
		if bs % 2 == 1 {
			break
		}
		end -= 1
	}
	return line[:end]
}

@(private)
is_escaped_at :: proc(s: string, idx: int) -> bool {
	bs := 0
	j := idx - 1
	for j >= 0 && s[j] == '\\' {
		bs += 1
		j -= 1
	}
	return bs % 2 == 1
}

@(private)
has_unescaped_slash :: proc(s: string) -> bool {
	i := 0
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
			return true
		}
		i += 1
	}
	return false
}

@(private)
add_gitignore_rule :: proc(gi: ^Gitignore, line: string, allocator: mem.Allocator) -> Error {
	raw := line
	negated := false
	if len(raw) > 0 && raw[0] == '!' {
		negated = true
		raw = raw[1:]
	}
	if len(raw) == 0 {
		return .None
	}
	dir_only := false
	for len(raw) > 0 && raw[len(raw) - 1] == '/' && !is_escaped_at(raw, len(raw) - 1) {
		dir_only = true
		raw = raw[:len(raw) - 1]
	}
	if len(raw) == 0 {
		return .None
	}
	anchored := false
	if raw[0] == '/' {
		anchored = true
		raw = raw[1:]
		if len(raw) == 0 {
			return .None
		}
	}
	if !anchored && has_unescaped_slash(raw) {
		anchored = true
	}
	pat, cerr := compile(raw, GITIGNORE_OPTS, allocator)
	if cerr != .None {
		return cerr
	}
	rule := Gitignore_Rule{
		pattern = pat,
		negated = negated,
		dir_only = dir_only,
		anchored = anchored,
	}
	if _, aerr := append(&gi.rules, rule); aerr != nil {
		pattern_destroy(&pat)
		return .Out_Of_Memory
	}
	return .None
}

// gitignore_parse parses a .gitignore source into owned rules.
gitignore_parse :: proc(src: string, allocator := context.allocator) -> (gi: Gitignore, err: Error) {
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	gi.allocator = alloc
	pos := 0
	for pos <= len(src) {
		start := pos
		end := start
		for end < len(src) && src[end] != '\n' {
			end += 1
		}
		line := src[start:end]
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
		line = trim_trailing_spaces(line)
		if len(line) > 0 && line[0] != '#' {
			rerr := add_gitignore_rule(&gi, line, alloc)
			if rerr != .None {
				gitignore_destroy(&gi)
				return {}, rerr
			}
		}
		if end == len(src) {
			break
		}
		pos = end + 1
	}
	return gi, .None
}

// gitignore_destroy frees all parsed rules and their compiled patterns.
gitignore_destroy :: proc(gi: ^Gitignore) {
	if gi == nil {
		return
	}
	for i in 0..<len(gi.rules) {
		pattern_destroy(&gi.rules[i].pattern)
	}
	if len(gi.rules) > 0 {
		delete(gi.rules)
	}
	gi^ = {}
}

@(private)
gitignore_candidate_match :: proc(rule: ^Gitignore_Rule, candidate: string, is_dir: bool) -> bool {
	if rule.dir_only && !is_dir {
		return false
	}
	if rule.anchored {
		return pattern_match(&rule.pattern, candidate)
	}
	base := candidate
	for i := len(candidate) - 1; i >= 0; i -= 1 {
		if candidate[i] == '/' {
			base = candidate[i + 1:]
			break
		}
	}
	return pattern_match(&rule.pattern, base)
}

@(private)
gitignore_rule_matches :: proc(rule: ^Gitignore_Rule, path: string, is_dir: bool) -> bool {
	if gitignore_candidate_match(rule, path, is_dir) {
		return true
	}
	for i in 0..<len(path) {
		if path[i] == '/' && i > 0 {
			if gitignore_candidate_match(rule, path[:i], true) {
				return true
			}
		}
	}
	return false
}

// gitignore_is_ignored reports whether rel_path is ignored by the rules.
gitignore_is_ignored :: proc(gi: ^Gitignore, rel_path: string, is_dir := false) -> bool {
	if gi == nil || len(gi.rules) == 0 {
		return false
	}
	path := rel_path
	for len(path) > 0 && path[0] == '/' {
		path = path[1:]
	}
	dir := is_dir
	for len(path) > 0 && path[len(path) - 1] == '/' {
		dir = true
		path = path[:len(path) - 1]
	}
	if len(path) == 0 {
		return false
	}
	ignored := false
	for i in 0..<len(gi.rules) {
		rule := &gi.rules[i]
		if gitignore_rule_matches(rule, path, dir) {
			ignored = !rule.negated
		}
	}
	return ignored
}
