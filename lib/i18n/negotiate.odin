// Language negotiation: prepared supported tags, tag lookup and Accept-Language matching.
package onaz_i18n

import "base:runtime"

// Language_Set_Error reports why language_set_init refused or failed a set.
Language_Set_Error :: enum u8 {
	None,
	Empty,
	Duplicate,
	Invalid_Tag,
	Invalid_Set,
	Out_Of_Memory,
}

// MAX_LANGUAGE_TAG is the longest language tag in bytes.
MAX_LANGUAGE_TAG :: 35

// MAX_LANGUAGE_ENTRIES is the number of Accept-Language entries that are read.
MAX_LANGUAGE_ENTRIES :: 32

@(private)
Language_Entry :: struct {
	tag:         string, // Lowercase, with '_' changed to '-'.
	primary_len: int,
}

// Language_Set holds supported tags prepared once at startup. It is read-only
// after init, so many threads may share it. The first tag is the fallback.
Language_Set :: struct {
	allocator: runtime.Allocator,
	blob:      string,
	entries:   []Language_Entry,
}

@(private, require_results)
is_tag_byte :: #force_inline proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') || c == '-' || c == '_'
}

@(private, require_results)
tag_valid :: proc(tag: string) -> bool {
	if len(tag) < 1 || len(tag) > MAX_LANGUAGE_TAG {
		return false
	}
	for i in 0 ..< len(tag) {
		if !is_tag_byte(tag[i]) {
			return false
		}
	}
	return true
}

// language_set_init copies supported into set. The first tag is the fallback.
@(require_results)
language_set_init :: proc(
	set: ^Language_Set,
	supported: []string,
	allocator := context.allocator,
) -> Language_Set_Error {
	if set == nil {
		return .Invalid_Set
	}
	if len(supported) == 0 {
		return .Empty
	}
	total := 0
	for tag, i in supported {
		if len(tag) == 0 {
			return .Empty
		}
		if !tag_valid(tag) {
			return .Invalid_Tag
		}
		for j in 0 ..< i {
			if code_equal(tag, supported[j]) {
				return .Duplicate
			}
		}
		if total > max(int) - len(tag) {
			return .Out_Of_Memory
		}
		total += len(tag)
	}
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	blob, berr := make([]u8, total, a)
	if berr != nil {
		return .Out_Of_Memory
	}
	entries, eerr := make([]Language_Entry, len(supported), a)
	if eerr != nil {
		delete(blob, a)
		return .Out_Of_Memory
	}
	off := 0
	for tag, i in supported {
		start := off
		for k in 0 ..< len(tag) {
			c := lower_byte(tag[k])
			if c == '_' {
				c = '-'
			}
			blob[off] = c
			off += 1
		}
		norm := string(blob[start:off])
		plen := 0
		for plen < len(norm) && norm[plen] != '-' {
			plen += 1
		}
		entries[i] = Language_Entry{tag = norm, primary_len = plen}
	}
	set.allocator = a
	set.blob = string(blob)
	set.entries = entries
	return .None
}

// language_set_destroy frees the tags owned by set. The zero value is safe.
language_set_destroy :: proc(set: ^Language_Set) {
	if set == nil {
		return
	}
	a := set.allocator
	if a.procedure == nil {
		a = context.allocator
	}
	if len(set.blob) > 0 {
		delete(set.blob, a)
	}
	if set.entries != nil {
		delete(set.entries, a)
	}
	set^ = {}
}

@(private, require_results)
norm_eq :: #force_inline proc(raw, normalized: string) -> bool {
	if len(raw) != len(normalized) {
		return false
	}
	for i in 0 ..< len(raw) {
		c := lower_byte(raw[i])
		if c == '_' {
			c = '-'
		}
		if c != normalized[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
raw_primary_len :: #force_inline proc(tag: string) -> int {
	for i in 0 ..< len(tag) {
		if tag[i] == '-' || tag[i] == '_' {
			return i
		}
	}
	return len(tag)
}

// language_find returns the index of one tag: exact first, then the main language.
@(require_results)
language_find :: proc(set: ^Language_Set, tag: string) -> (index: int, ok: bool) {
	if set == nil || len(tag) == 0 || !tag_valid(tag) {
		return 0, false
	}
	for entry, i in set.entries {
		if norm_eq(tag, entry.tag) {
			return i, true
		}
	}
	plen := raw_primary_len(tag)
	if plen > 0 {
		for entry, i in set.entries {
			if entry.primary_len == plen && norm_eq(tag[:plen], entry.tag[:plen]) {
				return i, true
			}
		}
	}
	return 0, false
}

@(private, require_results)
named_positive :: proc(parsed: []Accept_Entry, tag: string) -> bool {
	for item in parsed {
		if item.q > 0 && item.tag != "*" && norm_eq(item.tag, tag) {
			return true
		}
	}
	return false
}

@(private, require_results)
entry_banned :: proc(parsed: []Accept_Entry, entry: Language_Entry) -> bool {
	for item in parsed {
		if item.q != 0 || item.tag == "*" {
			continue
		}
		if norm_eq(item.tag, entry.tag) {
			return true
		}
		plen := raw_primary_len(item.tag)
		if plen > 0 && plen == len(item.tag) && entry.primary_len == plen &&
		   norm_eq(item.tag[:plen], entry.tag[:plen]) &&
		   !named_positive(parsed, entry.tag) {
			return true
		}
	}
	return false
}

@(private, require_results)
match_language :: proc(set: ^Language_Set, tag: string, parsed: []Accept_Entry, has_q0: bool) -> int {
	for entry, i in set.entries {
		if norm_eq(tag, entry.tag) && !(has_q0 && entry_banned(parsed, entry)) {
			return i
		}
	}
	plen := raw_primary_len(tag)
	if plen > 0 {
		for entry, i in set.entries {
			if entry.primary_len == plen &&
			   norm_eq(tag[:plen], entry.tag[:plen]) &&
			   !(has_q0 && entry_banned(parsed, entry)) {
				return i
			}
		}
	}
	return -1
}

@(private, require_results)
first_free :: proc(set: ^Language_Set, parsed: []Accept_Entry, has_q0: bool) -> int {
	for entry, i in set.entries {
		if !(has_q0 && entry_banned(parsed, entry)) {
			return i
		}
	}
	return -1
}

@(private, require_results)
trim_ows :: proc(s: string) -> string {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '\t') {
		start += 1
	}
	for end > start && (s[end - 1] == ' ' || s[end - 1] == '\t') {
		end -= 1
	}
	return s[start:end]
}

@(private, require_results)
parse_qvalue :: proc(s: string) -> (q: int, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	if s[0] != '0' && s[0] != '1' {
		return 0, false
	}
	whole := int(s[0] - '0')
	q = whole * 1000
	if len(s) == 1 {
		return q, true
	}
	if s[1] != '.' {
		return 0, false
	}
	digits := len(s) - 2
	if digits < 1 || digits > 3 {
		return 0, false
	}
	scale := 100
	for i in 0 ..< digits {
		c := s[2 + i]
		if c < '0' || c > '9' {
			return 0, false
		}
		if whole == 1 && c != '0' {
			return 0, false
		}
		q += int(c - '0') * scale
		scale /= 10
	}
	return q, true
}

@(private)
Accept_Entry :: struct {
	tag: string,
	q:   int,
}

@(private, require_results)
parse_accept_entry :: proc(token: string) -> (entry: Accept_Entry, ok: bool) {
	text := trim_ows(token)
	if len(text) == 0 {
		return {}, false
	}
	tag_end := len(text)
	for i in 0 ..< len(text) {
		if text[i] == ';' {
			tag_end = i
			break
		}
	}
	tag := trim_ows(text[:tag_end])
	if tag != "*" && !tag_valid(tag) {
		return {}, false
	}
	q := 1000
	got_q := false
	pos := tag_end
	for pos < len(text) {
		if text[pos] == ';' {
			pos += 1
		}
		param_end := len(text)
		for i in pos ..< len(text) {
			if text[i] == ';' {
				param_end = i
				break
			}
		}
		param := trim_ows(text[pos:param_end])
		pos = param_end
		if len(param) == 0 {
			continue
		}
		eq := -1
		for i in 0 ..< len(param) {
			if param[i] == '=' {
				eq = i
				break
			}
		}
		if eq < 0 {
			continue
		}
		name := trim_ows(param[:eq])
		if len(name) == 1 && (name[0] == 'q' || name[0] == 'Q') && !got_q {
			value := trim_ows(param[eq + 1:])
			qval, qok := parse_qvalue(value)
			if !qok {
				return {}, false
			}
			q = qval
			got_q = true
		}
	}
	return Accept_Entry{tag = tag, q = q}, true
}

// language_negotiate picks the best language for an Accept-Language value.
// It returns index 0 and false when nothing fits.
@(require_results)
language_negotiate :: proc(set: ^Language_Set, accept: string) -> (index: int, matched: bool) {
	if set == nil || len(set.entries) == 0 || len(accept) == 0 {
		return 0, false
	}
	parsed: [MAX_LANGUAGE_ENTRIES]Accept_Entry
	count := 0
	pos := 0
	seen := 0
	for seen < MAX_LANGUAGE_ENTRIES && pos <= len(accept) {
		j := pos
		for j < len(accept) && accept[j] != ',' {
			j += 1
		}
		if entry, ok := parse_accept_entry(accept[pos:j]); ok {
			parsed[count] = entry
			count += 1
		}
		seen += 1
		if j >= len(accept) {
			break
		}
		pos = j + 1
	}
	if count == 0 {
		return 0, false
	}
	has_q0 := false
	for k in 0 ..< count {
		if parsed[k].q == 0 && parsed[k].tag != "*" {
			has_q0 = true
			break
		}
	}
	best_q := -1
	best_idx := 0
	found := false
	for k in 0 ..< count {
		item := parsed[k]
		if item.q <= 0 {
			continue
		}
		candidate := -1
		if item.tag == "*" {
			candidate = first_free(set, parsed[:count], has_q0)
		} else {
			candidate = match_language(set, item.tag, parsed[:count], has_q0)
		}
		if candidate >= 0 && item.q > best_q {
			best_q = item.q
			best_idx = candidate
			found = true
		}
	}
	if !found {
		return 0, false
	}
	return best_idx, true
}
