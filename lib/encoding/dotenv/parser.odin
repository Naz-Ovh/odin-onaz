// Sans-I/O .env scanner, parser, and variable expander.
package dotenv

import "base:runtime"
import "core:strings"

@(private)
Value_Style :: enum u8 {
	Unquoted,
	Single,
	Double,
	Backtick,
}

@(private)
Raw_Entry :: struct {
	key:       string,
	key_off:   int,
	line:      int,
	style:     Value_Style,
	val_start: int,
	val_end:   int,
}

@(private)
Staged_Entry :: struct {
	key:   string,
	value: string,
	line:  int,
}

@(private)
Expansion_Op :: enum u8 {
	Direct,
	Default,
	Alt,
	Require,
}

@(private)
Expand_Context :: struct {
	src:           string,
	line_starts:   []int,
	raw:           []Raw_Entry,
	raw_last:      map[string]int,
	opts:          Options,
	fallback:      Lookup_Proc,
	fallback_data: rawptr,
	allocator:     runtime.Allocator,
	doc:           ^Document,
	staged:        ^[dynamic]Staged_Entry,
	staged_map:    ^map[string]int,
	active:        [dynamic]string,
	memo:          map[int]string,
}

@(private)
build_line_starts :: proc(src: string, bom: int, allocator: runtime.Allocator) -> [dynamic]int {
	starts := make([dynamic]int, 0, 16, allocator)
	append(&starts, bom)
	for i := bom; i < len(src); i += 1 {
		if src[i] == '\n' {
			append(&starts, i + 1)
		}
	}
	return starts
}

@(private)
skip_to_next_line :: proc(src: string, index: int) -> int {
	i := index
	n := len(src)
	for i < n && src[i] != '\n' && src[i] != '\r' {
		i += 1
	}
	if i < n && src[i] == '\r' {
		i += 1
		if i < n && src[i] == '\n' {
			i += 1
		}
	} else if i < n && src[i] == '\n' {
		i += 1
	}
	return i
}

@(private)
parse_value_after_eq :: proc(
	src: string,
	start: int,
	had_leading_space: bool,
	line_starts: []int,
) -> (style: Value_Style, val_start, val_end, next_i: int, err: Parse_Error) {
	n := len(src)
	if start >= n || src[start] == '\n' || src[start] == '\r' {
		return .Unquoted, start, start, skip_to_next_line(src, start), {}
	}
	quote := src[start]
	if quote == '"' || quote == '\'' || quote == '`' {
		if quote == '"' {
			style = .Double
		} else if quote == '\'' {
			style = .Single
		} else {
			style = .Backtick
		}
		j := start + 1
		found := false
		for j < n {
			c := src[j]
			if quote == '"' && c == '\\' {
				if j + 1 < n {
					j += 2
				} else {
					j += 1
				}
				continue
			}
			if c == quote {
				found = true
				break
			}
			j += 1
		}
		if !found {
			return .Unquoted, 0, 0, 0, fail_at(.Unterminated_Quote, start, line_starts, "", "unterminated quoted value")
		}
		after := j + 1
		for after < n && is_hspace(src[after]) {
			after += 1
		}
		if after < n && src[after] == '#' {
			after = skip_to_next_line(src, after)
		} else if after < n && src[after] != '\n' && src[after] != '\r' {
			return .Unquoted, 0, 0, 0, fail_at(.Invalid_Value, after, line_starts, "", "unexpected characters after closing quote")
		} else {
			after = skip_to_next_line(src, after)
		}
		return style, start + 1, j, after, {}
	}
	if quote == '#' && had_leading_space {
		return .Unquoted, start, start, skip_to_next_line(src, start), {}
	}
	j := start
	comment := -1
	for j < n && src[j] != '\n' && src[j] != '\r' {
		if src[j] == '#' && j > start && is_hspace(src[j - 1]) {
			comment = j
			break
		}
		j += 1
	}
	end := j
	if comment >= 0 {
		end = comment
	}
	for end > start && is_hspace(src[end - 1]) {
		end -= 1
	}
	line_end := j
	if comment >= 0 {
		line_end = comment
	}
	next := skip_to_next_line(src, line_end)
	return .Unquoted, start, end, next, {}
}

@(private)
scan_raw_entries :: proc(
	src: string,
	bom: int,
	line_starts: []int,
	opts: Options,
	allocator: runtime.Allocator,
) -> (raw: [dynamic]Raw_Entry, err: Parse_Error) {
	raw = make([dynamic]Raw_Entry, 0, 16, allocator)
	i := bom
	n := len(src)
	for i < n {
		for i < n && is_hspace(src[i]) {
			i += 1
		}
		if i >= n {
			break
		}
		if src[i] == '\n' || src[i] == '\r' {
			i = skip_to_next_line(src, i)
			continue
		}
		if src[i] == '#' {
			i = skip_to_next_line(src, i)
			continue
		}
		if i + 6 < n && src[i : i + 6] == "export" && is_hspace(src[i + 6]) {
			k := i + 6
			for k < n && is_hspace(src[k]) {
				k += 1
			}
			if k < n && is_key_start(src[k]) {
				if !opts.allow_export {
					return raw, fail_at(.Export_Not_Allowed, i, line_starts, "export", "export prefix is disabled")
				}
				i = k
			}
		}
		key_start := i
		if !is_key_start(src[i]) {
			return raw, fail_at(.Invalid_Key, i, line_starts, "", "invalid key")
		}
		i += 1
		for i < n && is_key_cont(src[i]) {
			i += 1
		}
		key_end := i
		if i < n && !is_hspace(src[i]) && src[i] != '=' && src[i] != '\r' && src[i] != '\n' {
			return raw, fail_at(.Invalid_Key, i, line_starts, src[key_start:key_end], "invalid key character")
		}
		for i < n && is_hspace(src[i]) {
			i += 1
		}
		if i >= n || src[i] != '=' {
			return raw, fail_at(.Missing_Equals, i, line_starts, src[key_start:key_end], "expected '=' after key")
		}
		i += 1
		after_eq := i
		for i < n && is_hspace(src[i]) {
			i += 1
		}
		style, val_start, val_end, next_i, verr := parse_value_after_eq(src, i, i > after_eq, line_starts)
		if verr.kind != .None {
			return raw, verr
		}
		line, _ := source_line_col(line_starts, key_start)
		append(&raw, Raw_Entry{
			key       = src[key_start:key_end],
			key_off   = key_start,
			line      = line,
			style     = style,
			val_start = val_start,
			val_end   = val_end,
		})
		i = next_i
	}
	return raw, {}
}

@(private)
parse_hex4 :: proc(src: string, start, end: int) -> (code: u32, next_i: int, ok: bool) {
	if start + 4 > end {
		return 0, start, false
	}
	value: u32
	for k := 0; k < 4; k += 1 {
		c := src[start + k]
		digit: u32
		switch c {
		case '0' ..= '9': digit = u32(c - '0')
		case 'a' ..= 'f': digit = u32(c - 'a') + 10
		case 'A' ..= 'F': digit = u32(c - 'A') + 10
		case: return 0, start, false
		}
		value = (value << 4) | digit
	}
	return value, start + 4, true
}

@(private)
parse_escape :: proc(ctx: ^Expand_Context, slash, end: int) -> (r: rune, next_i: int, err: Parse_Error) {
	if slash + 1 >= end {
		return 0, slash, fail_at(.Invalid_Escape, slash, ctx.line_starts, "", "dangling backslash")
	}
	c := ctx.src[slash + 1]
	switch c {
	case 'n': return '\n', slash + 2, {}
	case 'r': return '\r', slash + 2, {}
	case 't': return '\t', slash + 2, {}
	case '\\': return '\\', slash + 2, {}
	case '"': return '"', slash + 2, {}
	case '$': return '$', slash + 2, {}
	case 'b': return '\b', slash + 2, {}
	case 'f': return '\f', slash + 2, {}
	case 'v': return '\v', slash + 2, {}
	case 'u':
		code, next, ok := parse_hex4(ctx.src, slash + 2, end)
		if !ok {
			return 0, slash, fail_at(.Invalid_Unicode_Escape, slash, ctx.line_starts, "", "invalid unicode escape")
		}
		if code >= 0xD800 && code <= 0xDBFF {
			if next + 6 <= end && ctx.src[next] == '\\' && ctx.src[next + 1] == 'u' {
				low, low_end, low_ok := parse_hex4(ctx.src, next + 2, end)
				if low_ok && low >= 0xDC00 && low <= 0xDFFF {
					combined := 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
					return rune(combined), low_end, {}
				}
			}
			return 0, slash, fail_at(.Invalid_Unicode_Escape, slash, ctx.line_starts, "", "invalid unicode escape")
		}
		if code >= 0xDC00 && code <= 0xDFFF {
			return 0, slash, fail_at(.Invalid_Unicode_Escape, slash, ctx.line_starts, "", "invalid unicode escape")
		}
		return rune(code), next, {}
	case:
		return 0, slash, fail_at(.Invalid_Escape, slash, ctx.line_starts, "", "unknown escape sequence")
	}
}

@(private)
expand_range :: proc(
	ctx: ^Expand_Context,
	start, end: int,
	decode_escapes: bool,
	allow_expand: bool,
	dst: ^strings.Builder,
	depth: int,
) -> Parse_Error {
	i := start
	for i < end {
		c := ctx.src[i]
		if decode_escapes && c == '\\' {
			r, next_i, err := parse_escape(ctx, i, end)
			if err.kind != .None {
				return err
			}
			strings.write_rune(dst, r)
			i = next_i
			continue
		}
		if allow_expand && c == '$' {
			if i + 1 < end && ctx.src[i + 1] == '{' {
				next_i, err := expand_braced(ctx, i, end, decode_escapes, dst, depth)
				if err.kind != .None {
					return err
				}
				i = next_i
				continue
			}
			if i + 1 < end && is_key_start(ctx.src[i + 1]) {
				j := i + 2
				for j < end && is_key_cont(ctx.src[j]) {
					j += 1
				}
				key := ctx.src[i + 1 : j]
				val, found, err := lookup_var(ctx, key, i, depth)
				if err.kind != .None {
					return err
				}
				if !found {
					return fail_at(.Missing_Variable, i, ctx.line_starts, key, "variable is not set")
				}
				strings.write_string(dst, val)
				i = j
				continue
			}
			strings.write_byte(dst, '$')
			i += 1
			continue
		}
		if c == '\r' && i + 1 < end && ctx.src[i + 1] == '\n' {
			strings.write_byte(dst, '\n')
			i += 2
			continue
		}
		strings.write_byte(dst, c)
		i += 1
	}
	return {}
}

@(private)
find_word_end :: proc(ctx: ^Expand_Context, start, end: int, decode_escapes: bool) -> (word_end: int, ok: bool) {
	k := start
	depth := 0
	for k < end {
		c := ctx.src[k]
		if decode_escapes && c == '\\' {
			k += 2
			continue
		}
		if c == '$' && k + 1 < end && ctx.src[k + 1] == '{' {
			depth += 1
			k += 2
			continue
		}
		if c == '}' {
			if depth == 0 {
				return k, true
			}
			depth -= 1
		}
		k += 1
	}
	return end, false
}

@(private)
expand_braced :: proc(
	ctx: ^Expand_Context,
	dollar_off, end: int,
	decode_escapes: bool,
	dst: ^strings.Builder,
	depth: int,
) -> (next_i: int, err: Parse_Error) {
	j := dollar_off + 2
	if j >= end || !is_key_start(ctx.src[j]) {
		return 0, fail_at(.Invalid_Expansion, j, ctx.line_starts, "", "invalid variable name in expansion")
	}
	name_start := j
	j += 1
	for j < end && is_key_cont(ctx.src[j]) {
		j += 1
	}
	key := ctx.src[name_start:j]
	if j >= end {
		return 0, fail_at(.Unterminated_Expansion, dollar_off, ctx.line_starts, key, "unterminated variable expansion")
	}
	op := Expansion_Op.Direct
	colon := false
	word_start := j
	word_end := j
	if ctx.src[j] == '}' {
		next_i = j + 1
	} else {
		if ctx.src[j] == ':' {
			colon = true
			j += 1
			if j >= end {
				return 0, fail_at(.Unterminated_Expansion, dollar_off, ctx.line_starts, key, "unterminated variable expansion")
			}
		}
		switch ctx.src[j] {
		case '-': op = .Default
		case '+': op = .Alt
		case '?': op = .Require
		case:
			return 0, fail_at(.Invalid_Expansion, j, ctx.line_starts, key, "invalid expansion operator")
		}
		j += 1
		word_start = j
		w_end, closed := find_word_end(ctx, j, end, decode_escapes)
		if !closed {
			return 0, fail_at(.Unterminated_Expansion, dollar_off, ctx.line_starts, key, "unterminated variable expansion")
		}
		word_end = w_end
		next_i = w_end + 1
	}
	val, found, lerr := lookup_var(ctx, key, dollar_off, depth)
	if lerr.kind != .None {
		return 0, lerr
	}
	use_word := false
	bad_require := false
	switch op {
	case .Direct:
		if !found {
			return 0, fail_at(.Missing_Variable, dollar_off, ctx.line_starts, key, "variable is not set")
		}
		strings.write_string(dst, val)
	case .Default:
		use_word = !found || (colon && len(val) == 0)
		if !use_word {
			strings.write_string(dst, val)
		}
	case .Alt:
		use_word = found && (!colon || len(val) > 0)
	case .Require:
		bad_require = !found || (colon && len(val) == 0)
		if !bad_require {
			strings.write_string(dst, val)
		}
	}
	if bad_require {
		return 0, fail_at(.Missing_Variable, dollar_off, ctx.line_starts, key, "required variable is missing")
	}
	if use_word {
		if depth + 1 > ctx.opts.max_expand_depth {
			return 0, fail_at(.Expansion_Depth, dollar_off, ctx.line_starts, key, "expansion depth exceeded")
		}
		werr := expand_range(ctx, word_start, word_end, decode_escapes, true, dst, depth + 1)
		if werr.kind != .None {
			return 0, werr
		}
	}
	return next_i, {}
}

@(private)
key_in_active :: proc(active: []string, key: string) -> bool {
	for a in active {
		if a == key {
			return true
		}
	}
	return false
}

@(private)
lookup_var :: proc(
	ctx: ^Expand_Context,
	key: string,
	ref_off, depth: int,
) -> (value: string, found: bool, err: Parse_Error) {
	if idx, ok := ctx.staged_map^[key]; ok {
		return ctx.staged^[idx].value, true, {}
	}
	if idx, ok := ctx.doc.index[key]; ok {
		return ctx.doc.entries[idx].value, true, {}
	}
	if key_in_active(ctx.active[:], key) {
		if len(ctx.active) > 0 && ctx.active[len(ctx.active) - 1] == key && ctx.fallback != nil {
			if v, ok := ctx.fallback(ctx.fallback_data, key); ok {
				return v, true, {}
			}
		}
		return "", false, fail_at(.Expansion_Cycle, ref_off, ctx.line_starts, key, "cyclic variable reference")
	}
	if ctx.fallback != nil {
		if v, ok := ctx.fallback(ctx.fallback_data, key); ok {
			return v, true, {}
		}
	}
	if idx, ok := ctx.raw_last[key]; ok {
		if depth + 1 > ctx.opts.max_expand_depth {
			return "", false, fail_at(.Expansion_Depth, ref_off, ctx.line_starts, key, "expansion depth exceeded")
		}
		v, rerr := expand_entry_value(ctx, idx, ref_off, depth + 1)
		if rerr.kind != .None {
			return "", false, rerr
		}
		return v, true, {}
	}
	return "", false, {}
}

@(private)
expand_raw_value :: proc(ctx: ^Expand_Context, index: int, dst: ^strings.Builder, depth: int) -> Parse_Error {
	r := ctx.raw[index]
	switch r.style {
	case .Single, .Backtick:
		i := r.val_start
		for i < r.val_end {
			c := ctx.src[i]
			if c == '\r' && i + 1 < r.val_end && ctx.src[i + 1] == '\n' {
				strings.write_byte(dst, '\n')
				i += 2
				continue
			}
			strings.write_byte(dst, c)
			i += 1
		}
		return {}
	case .Double:
		return expand_range(ctx, r.val_start, r.val_end, true, ctx.opts.expand, dst, depth)
	case .Unquoted:
		return expand_range(ctx, r.val_start, r.val_end, false, ctx.opts.expand, dst, depth)
	}
	return {}
}

@(private)
expand_entry_value :: proc(
	ctx: ^Expand_Context,
	index: int,
	ref_off: int,
	depth: int,
) -> (value: string, err: Parse_Error) {
	if v, ok := ctx.memo[index]; ok {
		return v, {}
	}
	r := ctx.raw[index]
	append(&ctx.active, r.key)
	defer pop(&ctx.active)
	b: strings.Builder
	strings.builder_init(&b, ctx.allocator)
	defer strings.builder_destroy(&b)
	err = expand_raw_value(ctx, index, &b, depth)
	if err.kind != .None {
		return "", err
	}
	cloned, cerr := strings.clone(strings.to_string(b), ctx.allocator)
	if cerr != nil {
		return "", fail_at(.Alloc_Error, ref_off, ctx.line_starts, r.key, "out of memory")
	}
	ctx.memo[index] = cloned
	return cloned, {}
}

@(private)
cleanup_memo :: proc(ctx: ^Expand_Context) {
	for _, v in ctx.memo {
		delete(v, ctx.allocator)
	}
	delete(ctx.memo)
}

@(private)
cleanup_staged :: proc(staged: ^[dynamic]Staged_Entry, allocator: runtime.Allocator, committed: ^bool) {
	if !committed^ {
		for s in staged^ {
			delete(s.key, allocator)
			delete(s.value, allocator)
		}
	}
	delete(staged^)
}

@(private)
commit_staged :: proc(doc: ^Document, staged: []Staged_Entry, allocator: runtime.Allocator) {
	for s in staged {
		if didx, ok := doc.index[s.key]; ok {
			delete(doc.entries[didx].value, allocator)
			doc.entries[didx].value = s.value
			doc.entries[didx].line = s.line
			delete(s.key, allocator)
		} else {
			append(&doc.entries, Entry{key = s.key, value = s.value, line = s.line})
			doc.index[s.key] = len(doc.entries) - 1
		}
	}
}

@(private)
normalize_options :: proc(opts: Options) -> Options {
	out := opts
	if out.max_bytes <= 0 {
		out.max_bytes = DEFAULT_OPTIONS.max_bytes
	}
	if out.max_entries <= 0 {
		out.max_entries = DEFAULT_OPTIONS.max_entries
	}
	if out.max_expand_depth <= 0 {
		out.max_expand_depth = DEFAULT_OPTIONS.max_expand_depth
	}
	return out
}

@(private)
parse_core :: proc(
	doc: ^Document,
	src: string,
	raw_opts: Options,
	fallback: Lookup_Proc,
	fallback_data: rawptr,
) -> Parse_Error {
	opts := normalize_options(raw_opts)
	allocator := doc.allocator
	if len(src) > opts.max_bytes {
		return fail_at(.Too_Large, 0, []int{0}, "", "input exceeds max_bytes")
	}
	bom := bom_length(src)
	line_starts := build_line_starts(src, bom, allocator)
	defer delete(line_starts)
	raw, scan_err := scan_raw_entries(src, bom, line_starts[:], opts, allocator)
	defer delete(raw)
	if scan_err.kind != .None {
		return scan_err
	}
	raw_last := make(map[string]int, 0, allocator)
	defer delete(raw_last)
	for r, idx in raw {
		raw_last[r.key] = idx
	}
	staged := make([dynamic]Staged_Entry, 0, 16, allocator)
	committed := false
	defer cleanup_staged(&staged, allocator, &committed)
	staged_map := make(map[string]int, 0, allocator)
	defer delete(staged_map)
	ctx := Expand_Context{
		src           = src,
		line_starts   = line_starts[:],
		raw           = raw[:],
		raw_last      = raw_last,
		opts          = opts,
		fallback      = fallback,
		fallback_data = fallback_data,
		allocator     = allocator,
		doc           = doc,
		staged        = &staged,
		staged_map    = &staged_map,
		active        = make([dynamic]string, 0, 8, allocator),
		memo          = make(map[int]string, 0, allocator),
	}
	defer {
		cleanup_memo(&ctx)
		delete(ctx.active)
	}
	new_count := 0
	for r, idx in raw {
		if opts.reject_duplicates {
			if _, ok := staged_map[r.key]; ok {
				return fail_at(.Duplicate_Key, r.key_off, line_starts[:], r.key, "duplicate key")
			}
			if _, ok := doc.index[r.key]; ok {
				return fail_at(.Duplicate_Key, r.key_off, line_starts[:], r.key, "duplicate key")
			}
		}
		sidx, exists_staged := staged_map[r.key]
		_, exists_doc := doc.index[r.key]
		if !exists_staged && !exists_doc {
			if len(doc.entries) + new_count >= opts.max_entries {
				return fail_at(.Too_Many_Entries, r.key_off, line_starts[:], r.key, "too many entries")
			}
			new_count += 1
		}
		val: string
		if mv, ok := ctx.memo[idx]; ok {
			delete_key(&ctx.memo, idx)
			val = mv
		} else {
			v, e := expand_entry_value(&ctx, idx, r.val_start, 0)
			if e.kind != .None {
				return e
			}
			delete_key(&ctx.memo, idx)
			val = v
		}
		if exists_staged {
			delete(staged[sidx].value, allocator)
			staged[sidx].value = val
			staged[sidx].line = r.line
			continue
		}
		key_clone, kerr := strings.clone(r.key, allocator)
		if kerr != nil {
			delete(val, allocator)
			return fail_at(.Alloc_Error, r.key_off, line_starts[:], r.key, "out of memory")
		}
		append(&staged, Staged_Entry{key = key_clone, value = val, line = r.line})
		staged_map[key_clone] = len(staged) - 1
	}
	commit_staged(doc, staged[:], allocator)
	committed = true
	return {}
}

// parse_bytes parses a UTF-8 .env byte slice into a newly allocated Document.
@(require_results)
parse_bytes :: proc(
	data: []u8,
	opts := DEFAULT_OPTIONS,
	fallback: Lookup_Proc = nil,
	fallback_data: rawptr = nil,
	allocator := context.allocator,
) -> (doc: Document, err: Parse_Error) {
	document_init(&doc, allocator)
	err = parse_core(&doc, string(data), opts, fallback, fallback_data)
	finalize_error(&doc, &err)
	return doc, err
}

// parse_string parses a UTF-8 .env string into a newly allocated Document.
@(require_results)
parse_string :: proc(
	src: string,
	opts := DEFAULT_OPTIONS,
	fallback: Lookup_Proc = nil,
	fallback_data: rawptr = nil,
	allocator := context.allocator,
) -> (doc: Document, err: Parse_Error) {
	document_init(&doc, allocator)
	err = parse_core(&doc, src, opts, fallback, fallback_data)
	finalize_error(&doc, &err)
	return doc, err
}

// parse_into layers src onto an existing Document; later keys replace earlier values.
@(require_results)
parse_into :: proc(
	doc: ^Document,
	src: string,
	opts := DEFAULT_OPTIONS,
	fallback: Lookup_Proc = nil,
	fallback_data: rawptr = nil,
) -> Parse_Error {
	if doc == nil {
		return Parse_Error{
			kind    = .Invalid_Value,
			line    = 1,
			column  = 1,
			message = "nil document",
		}
	}
	if doc.allocator.procedure == nil {
		document_init(doc, context.allocator)
	}
	err := parse_core(doc, src, opts, fallback, fallback_data)
	finalize_error(doc, &err)
	return err
}
