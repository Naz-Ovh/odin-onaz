// Assembly helpers for fragment sources: import merging, context selection, and wrapper fallbacks.
package main

import "base:runtime"
import "core:strings"

// write_unique_imports writes import lines not seen before, keyed by effective package name.
@(private)
write_unique_imports :: proc(b: ^strings.Builder, seen: ^[dynamic]string, lines: []string) {
	for line in lines {
		key := import_key_of(line, seen.allocator)
		found := false
		for held in seen {
			if held == key {
				found = true
				break
			}
		}
		if !found {
			append(seen, key)
			strings.write_string(b, line)
			strings.write_byte(b, '\n')
		}
	}
}

// emitted_name_seen reports whether a declaration name was already emitted.
@(private)
emitted_name_seen :: proc(emitted: []string, name: string) -> bool {
	for held in emitted {
		if held == name {
			return true
		}
	}
	return false
}

// write_extra_decls writes setup or context declarations whose names are still free.
@(private)
write_extra_decls :: proc(
	b: ^strings.Builder,
	emitted: ^[dynamic]string,
	segs: []Block_Segment,
	allocator: runtime.Allocator,
) {
	for seg in segs {
		if seg.kind != .Decl {
			continue
		}
		if len(seg.name) > 0 {
			if emitted_name_seen(emitted[:], seg.name) {
				continue
			}
			append(emitted, seg.name)
		}
		strings.write_string(b, join_lines(seg.lines, allocator))
		strings.write_string(b, "\n\n")
	}
}

// collect_identifiers adds every identifier word of text to names once.
@(private)
collect_identifiers :: proc(text: string, names: ^[dynamic]string) {
	i := 0
	for i < len(text) {
		c := text[i]
		start := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
		if !start {
			i += 1
			continue
		}
		j := i + 1
		for j < len(text) {
			d := text[j]
			if (d >= 'a' && d <= 'z') || (d >= 'A' && d <= 'Z') || (d >= '0' && d <= '9') || d == '_' {
				j += 1
			} else {
				break
			}
		}
		word := text[i:j]
		found := false
		for held in names {
			if held == word {
				found = true
				break
			}
		}
		if !found {
			append(names, word)
		}
		i = j
	}
}

// needed_context_decls keeps context declarations the block and setups reference, transitively.
@(private)
needed_context_decls :: proc(
	ctx_decls: []Block_Segment,
	seeds: []string,
	allocator: runtime.Allocator,
) -> []Block_Segment {
	needed: [dynamic]string
	needed.allocator = allocator
	defer delete(needed)
	for seed in seeds {
		collect_identifiers(seed, &needed)
	}
	kept: [dynamic]Block_Segment
	kept.allocator = allocator
	for _ in 0 ..< 64 {
		changed := false
		for seg in ctx_decls {
			if seg.kind != .Decl {
				continue
			}
			already := false
			for held in kept {
				if held.name == seg.name && len(seg.name) > 0 {
					already = true
					break
				}
			}
			if already {
				continue
			}
			wanted := len(seg.name) == 0
			if !wanted {
				for held in needed {
					if held == seg.name {
						wanted = true
						break
					}
				}
			}
			if wanted {
				append(&kept, seg)
				collect_identifiers(join_lines(seg.lines, allocator), &needed)
				changed = true
			}
		}
		if !changed {
			break
		}
	}
	return kept[:]
}

// wrapper_result_arity counts the result values of a wrapper header, or 0 for none.
@(private)
wrapper_result_arity :: proc(header: string) -> int {
	arrow := strings.last_index(header, "->")
	if arrow < 0 {
		return 0
	}
	result := strings.trim_space(header[arrow + 2:])
	result = strings.trim_suffix(result, "{")
	result = strings.trim_space(result)
	if len(result) == 0 {
		return 0
	}
	arity := 1
	depth := 0
	for i in 0 ..< len(result) {
		switch result[i] {
		case '(', '[', '{':
			depth += 1
		case ')', ']', '}':
			depth -= 1
		case ',':
			if depth <= 1 && result[0] == '(' {
				arity += 1
			} else if depth == 0 {
				arity += 1
			}
		}
	}
	return arity
}

// wrapper_fallback returns the closing return a result-bearing wrapper needs, if any.
@(private)
wrapper_fallback :: proc(header: string, segments: []Block_Segment, allocator: runtime.Allocator) -> string {
	arity := wrapper_result_arity(header)
	if arity == 0 {
		return ""
	}
	state: Scan_State
	last_line := ""
	last_depth := 0
	for seg in segments {
		if seg.kind != .Stmts {
			continue
		}
		for line in seg.lines {
			at_zero := scan_at_zero(&state)
			scan_line_depths(&state, line)
			t := strings.trim_left_space(line)
			if len(t) == 0 || strings.has_prefix(t, "//") {
				continue
			}
			last_line = t
			if at_zero {
				last_depth = 0
			} else {
				last_depth = 1
			}
		}
	}
	if last_depth == 0 {
		if last_line == "return" || strings.has_prefix(last_line, "return ") || strings.has_prefix(last_line, "return\t") || strings.has_prefix(last_line, "return{") {
			return ""
		}
	}
	if arity > 8 {
		return "\tpanic(\"docs fragment\")\n"
	}
	b: strings.Builder
	strings.builder_init(&b, allocator)
	strings.write_string(&b, "\treturn ")
	for i in 0 ..< arity {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, "{}")
	}
	strings.write_byte(&b, '\n')
	return strings.to_string(b)
}
