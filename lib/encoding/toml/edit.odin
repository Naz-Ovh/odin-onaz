// Format-preserving single-value TOML editor, ported from teptris/edit.c:
// rewrites only the target value byte span, preserving all surrounding
// formatting, comments, ordering, and CRLF line endings.
package toml

import "base:runtime"
import "core:strings"

@(private, require_results)
edit_match_component :: proc(src: string, pos, end: int, comp: string) -> (next_pos: int, ok: bool) {
	p := pos
	if p >= end {
		return 0, false
	}
	if src[p] == '\'' || src[p] == '"' {
		q := src[p]
		p += 1
		ci := 0
		for p < end && src[p] != q {
			c := src[p]
			if c == '\n' {
				return 0, false
			}
			if q == '"' && c == '\\' && p + 1 < end {
				if ci >= len(comp) || comp[ci] != c {
					return 0, false
				}
				ci += 1
				p += 2
				continue
			}
			if ci >= len(comp) || comp[ci] != c {
				return 0, false
			}
			ci += 1
			p += 1
		}
		if p >= end || ci != len(comp) {
			return 0, false
		}
		return p + 1, true
	}
	if len(comp) == 0 || end - p < len(comp) || src[p : p + len(comp)] != comp {
		return 0, false
	}
	p += len(comp)
	if p == end || src[p] == '.' || is_ws(src[p]) || src[p] == '=' || src[p] == ']' {
		return p, true
	}
	return 0, false
}

@(private, require_results)
edit_trim_ws :: proc(s: string) -> string {
	a := 0
	b := len(s)
	for a < b && is_ws(s[a]) {
		a += 1
	}
	for b > a && is_ws(s[b - 1]) {
		b -= 1
	}
	return s[a:b]
}

@(private, require_results)
edit_match_path :: proc(src: string, pos, end: int, path: string) -> (next_pos: int, ok: bool) {
	p := pos
	pi := 0
	for {
		for pi < len(path) && is_ws(path[pi]) {
			pi += 1
		}
		cstart := pi
		quoted := false
		for pi < len(path) {
			c := path[pi]
			if c == '\'' || c == '"' {
				quoted = !quoted
			} else if c == '.' && !quoted {
				break
			}
			pi += 1
		}
		if quoted {
			return 0, false
		}
		comp := edit_trim_ws(path[cstart:pi])
		if len(comp) == 0 {
			return 0, false
		}
		np, mok := edit_match_component(src, p, end, comp)
		if !mok {
			return 0, false
		}
		p = np
		for p < end && is_ws(src[p]) {
			p += 1
		}
		if pi < len(path) && path[pi] == '.' {
			pi += 1
			if p < end && src[p] == '.' {
				p += 1
				for p < end && is_ws(src[p]) {
					p += 1
				}
			}
			continue
		}
		return p, true
	}
}

@(private, require_results)
edit_section_header :: proc(src: string, pos, end: int) -> (hdr: string, ok: bool) {
	p := pos
	for p < end && is_ws(src[p]) {
		p += 1
	}
	if p >= end || src[p] != '[' {
		return "", false
	}
	p += 1
	if p < end && src[p] == '[' {
		p += 1
	}
	start := p
	for p < end && src[p] != ']' {
		if src[p] == '\n' {
			return "", false
		}
		p += 1
	}
	if p >= end {
		return "", false
	}
	return edit_trim_ws(src[start:p]), true
}

@(private, require_results)
edit_skip_string :: proc(src: string, pos, end: int) -> (next_pos: int, ok: bool) {
	p := pos
	q := src[p]
	ml := p + 2 < end && src[p + 1] == q && src[p + 2] == q
	p += 3 if ml else 1
	for p < end {
		c := src[p]
		if q == '"' && c == '\\' {
			if p + 1 >= end {
				return 0, false
			}
			p += 2
			continue
		}
		if c == q {
			run := 0
			for p + run < end && src[p + run] == q {
				run += 1
			}
			if !ml {
				return p + 1, true
			}
			if run >= 3 {
				return p + run, true
			}
			p += run
			continue
		}
		p += 1
	}
	return 0, false
}

@(private, require_results)
edit_value_span :: proc(src: string, pos, end: int) -> (vs, ve: int, verified: bool, ok: bool) {
	p := pos
	for p < end && is_ws(src[p]) {
		p += 1
	}
	if p >= end {
		return 0, 0, false, false
	}
	vs = p
	if src[p] == '\'' || src[p] == '"' {
		np, sok := edit_skip_string(src, p, end)
		if !sok {
			return 0, 0, false, false
		}
		return vs, np, true, true
	}
	if src[p] == '{' || src[p] == '[' {
		depth := 0
		for p < end {
			c := src[p]
			if c == '\'' || c == '"' {
				np, sok := edit_skip_string(src, p, end)
				if !sok {
					return 0, 0, false, false
				}
				p = np
				continue
			}
			if c == '#' {
				for p < end && src[p] != '\n' {
					p += 1
				}
				continue
			}
			if c == '{' || c == '[' {
				depth += 1
			} else if c == '}' || c == ']' {
				depth -= 1
				p += 1
				if depth == 0 {
					return vs, p, true, true
				}
				continue
			}
			p += 1
		}
		return 0, 0, false, false
	}
	for p < end && src[p] != '\n' && src[p] != '#' {
		p += 1
	}
	for p > vs && (is_ws(src[p - 1]) || src[p - 1] == '\r') {
		p -= 1
	}
	return vs, p, false, true
}

@(private)
edit_split_target :: proc(keypath: string) -> (prefix, last: string) {
	dot := -1
	quoted := false
	for i in 0 ..< len(keypath) {
		c := keypath[i]
		if c == '\'' || c == '"' {
			quoted = !quoted
		} else if c == '.' && !quoted {
			dot = i
		}
	}
	if dot < 0 {
		return "", keypath
	}
	return keypath[:dot], keypath[dot + 1:]
}

@(private, require_results)
edit_match_line_key :: proc(src: string, t, le: int, keypath, sec: string) -> (after: int, matched: bool) {
	if len(sec) == 0 {
		if np, ok := edit_match_path(src, t, le, keypath); ok {
			return np, true
		}
	}
	pfx, lastc := edit_split_target(keypath)
	trimmed_pfx := edit_trim_ws(pfx)
	sec_matches := (len(trimmed_pfx) == 0 && len(sec) == 0) || (len(trimmed_pfx) > 0 && trimmed_pfx == sec)
	if len(lastc) > 0 && sec_matches {
		if np, ok := edit_match_path(src, t, le, lastc); ok {
			return np, true
		}
	}
	if len(sec) > 0 {
		tk := edit_trim_ws(keypath)
		if len(tk) > len(sec) && tk[:len(sec)] == sec && tk[len(sec)] == '.' {
			rest := tk[len(sec) + 1:]
			if len(rest) > 0 {
				if np, ok := edit_match_path(src, t, le, rest); ok {
					return np, true
				}
			}
		}
	}
	return 0, false
}

@(private, require_results)
edit_probe_replacement :: proc(replacement: string, alloc: runtime.Allocator) -> Status {
	if len(replacement) == 0 || len(replacement) > 16384 {
		return .Err_Arg
	}
	probe_buf, perr := make([]u8, len(replacement) + 5, alloc)
	if perr != nil {
		return .Err_Alloc
	}
	defer delete(probe_buf, alloc)
	copy(probe_buf[:4], "k = ")
	copy(probe_buf[4:], replacement)
	probe_buf[4 + len(replacement)] = '\n'
	doc, st := parse(string(probe_buf), {}, alloc)
	valid := st == .Ok && table_len(document_root(&doc)) == 1 && table_get(document_root(&doc), "k") != nil
	document_destroy(&doc)
	if st == .Err_Alloc {
		return .Err_Alloc
	}
	return .Ok if valid else .Err_Arg
}

// edit_scalar replaces the value bytes of keypath inside TOML src with
// replacement while preserving all surrounding comments, ordering, and CRLF.
@(require_results)
edit_scalar :: proc(src, keypath, replacement: string, allocator := context.allocator) -> (string, Status) {
	if len(keypath) == 0 || len(replacement) == 0 {
		return "", .Err_Arg
	}
	src_doc, src_st := parse(src, {}, allocator)
	document_destroy(&src_doc)
	if src_st != .Ok {
		return "", src_st
	}
	if pst := edit_probe_replacement(replacement, allocator); pst != .Ok {
		return "", pst
	}

	sec := ""
	p := 0
	end := len(src)
	for p < end {
		nl := strings.index_byte(src[p:], '\n')
		le := p + nl if nl >= 0 else end
		t := p
		for t < le && is_ws(src[t]) {
			t += 1
		}
		if t < le && src[t] != '#' {
			if hdr, hok := edit_section_header(src, t, le); hok {
				sec = hdr
			} else if after, mok := edit_match_line_key(src, t, le, keypath, sec); mok {
				eq := after
				for eq < le && is_ws(src[eq]) {
					eq += 1
				}
				if eq < le && src[eq] == '=' {
					vs, ve, verified, vok := edit_value_span(src, eq + 1, end)
					if !vok {
						return "", .Err_Arg
					}
					out_len := vs + len(replacement) + (end - ve)
					out, oerr := make([]u8, out_len, allocator)
					if oerr != nil {
						return "", .Err_Alloc
					}
					copy(out[:vs], src[:vs])
					copy(out[vs : vs + len(replacement)], replacement)
					copy(out[vs + len(replacement):], src[ve:end])
					out_str := string(out)
					if verified {
						vdoc, vst := parse(out_str, {}, allocator)
						document_destroy(&vdoc)
						if vst != .Ok {
							delete(out, allocator)
							return "", .Err_Arg
						}
					}
					return out_str, .Ok
				}
			}
		}
		if nl < 0 {
			break
		}
		p = le + 1
	}
	return "", .Err_State
}
