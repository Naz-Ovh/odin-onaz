// String rules: read the steps left to right, then write the schema.
package schema_export

import "core:container/small_array"
import "onaz:valo"

GAP_TRIM :: "Trim is not written; the schema describes the text before it is trimmed"
GAP_CASE :: "Lower and Upper are not written; the schema describes the text before the change"
GAP_AFTER_TRIM :: "rule after Trim is not written; it applies to the trimmed text"
GAP_AFTER_TRIM_MAX :: "maximum length after Trim is not written; it applies to the trimmed text"
GAP_AFTER_CASE :: "rule after Lower or Upper is not written; it applies to the changed text"
GAP_BYTES :: "length counts bytes, JSON Schema counts characters; the limit is widened"
GAP_CHECK :: "custom check procs cannot be written in JSON Schema"
GAP_TOO_MANY :: "too many rules of one kind on a field; the extra ones are not written"
GAP_DEFAULT :: "default value does not fit the type; not written"

// MAX_RULES is the number of formats, patterns, choice lists and factors kept per field.
MAX_RULES :: 16

// Str_Format is a JSON Schema `format` name for a text rule.
Str_Format :: enum u8 {
	Email,
	Uri,
	Uuid,
	Ipv4,
	Ipv6,
	Date,
	Date_Time,
}

// Str_Info collects what the steps of one text pipe say.
Str_Info :: struct {
	min_len:     i64,
	max_len:     i64,
	has_max:     bool,
	formats:     [MAX_RULES]Str_Format,
	n_formats:   int,
	patterns:    [MAX_RULES]Pattern,
	n_patterns:  int,
	choices:     [MAX_RULES][]string,
	n_choices:   int,
	has_default: bool,
	default:     string,
	trimmed:     bool,
	cased:       bool,
	pres:        Presence,
}

// write_str_field writes a text field and returns its key rules.
write_str_field :: proc(s: ^State, spec: ^valo.Str_Spec) -> Presence {
	info: Str_Info
	analyze_str(s, small_array.slice(&spec.steps), &info)
	render_str(s, &info, true)
	return Presence{required = info.pres.required && !info.has_default, nullable = info.pres.nullable}
}

// analyze_str reads text steps in order; steps after Trim or a case change may be left out.
analyze_str :: proc(s: ^State, steps: []valo.Str_Step, info: ^Str_Info) {
	for step in steps {
		switch st in step {
		case valo.Str_Action:
			analyze_str_action(s, info, st)
		case valo.Step_Msg, valo.Type_Msg:
		case valo.Required_Msg:
			info.pres.required = true
			info.min_len = max(info.min_len, 1)
		case valo.Email_Msg:
			str_format(s, info, .Email)
		case valo.Url_Msg:
			str_format(s, info, .Uri)
		case valo.Uuid_Msg:
			str_format(s, info, .Uuid)
		case valo.Min_I64:
			str_length(s, info, st.value, 0, true, false)
		case valo.Max_I64:
			str_length(s, info, 0, st.value, false, true)
		case valo.Range_I64:
			str_length(s, info, st.min, st.max, true, true)
		case valo.Exact_Len:
			str_length(s, info, i64(st.value), i64(st.value), true, true)
		case valo.Prefix:
			str_pattern(s, info, Pattern{kind = .Prefix, text = st.value})
		case valo.Suffix:
			str_pattern(s, info, Pattern{kind = .Suffix, text = st.value})
		case valo.Contains:
			str_pattern(s, info, Pattern{kind = .Contains, text = st.value})
		case valo.One_Of:
			str_choices(s, info, st.choices)
		case valo.Default_Str:
			if !info.has_default {
				info.has_default = true
				info.default = st.value
			}
		case valo.Check_Str:
			add_gap(s, GAP_CHECK)
		}
	}
}

// analyze_str_action reads one built-in text action.
analyze_str_action :: proc(s: ^State, info: ^Str_Info, action: valo.Str_Action) {
	switch action {
	case .Required:
		info.pres.required = true
		info.min_len = max(info.min_len, 1)
	case .Optional:
	case .Nullable:
		info.pres.nullable = true
	case .Trim:
		add_gap(s, GAP_TRIM)
		info.trimmed = true
	case .Lower, .Upper:
		add_gap(s, GAP_CASE)
		info.cased = true
	case .Non_Empty:
		info.min_len = max(info.min_len, 1)
	case .Email:
		str_format(s, info, .Email)
	case .Url:
		str_format(s, info, .Uri)
	case .Uuid:
		str_format(s, info, .Uuid)
	case .Ipv4:
		str_format(s, info, .Ipv4)
	case .Ipv6:
		str_format(s, info, .Ipv6)
	case .Date_Iso:
		str_format(s, info, .Date)
	case .Rfc3339:
		str_format(s, info, .Date_Time)
	case .Slug:
		str_pattern(s, info, Pattern{kind = .Slug})
	case .Semver:
		str_pattern(s, info, Pattern{kind = .Semver})
	case .Hex:
		str_pattern(s, info, Pattern{kind = .Hex})
	case .Digits:
		str_pattern(s, info, Pattern{kind = .Digits})
	case .Alpha:
		str_pattern(s, info, Pattern{kind = .Alpha})
	case .Alnum:
		str_pattern(s, info, Pattern{kind = .Alnum})
	}
}

// str_allowed tells whether a rule can still be checked on the raw input.
// After Trim nothing but a minimum length survives. After Lower or Upper only rules
// that read letters in both cases the same way survive; `same_in_both_cases` says which.
str_allowed :: proc(s: ^State, info: ^Str_Info, same_in_both_cases: bool) -> bool {
	if info.trimmed {
		add_gap(s, GAP_AFTER_TRIM)
		return false
	}
	if info.cased && !same_in_both_cases {
		add_gap(s, GAP_AFTER_CASE)
		return false
	}
	return true
}

// str_format adds a format name once.
str_format :: proc(s: ^State, info: ^Str_Info, format: Str_Format) {
	if !str_allowed(s, info, true) {
		return
	}
	for i in 0 ..< info.n_formats {
		if info.formats[i] == format {
			return
		}
	}
	if info.n_formats == MAX_RULES {
		add_gap(s, GAP_TOO_MANY)
		return
	}
	info.formats[info.n_formats] = format
	info.n_formats += 1
}

// str_pattern adds a pattern once. Slug, Prefix, Suffix and Contains read letter case.
str_pattern :: proc(s: ^State, info: ^Str_Info, pattern: Pattern) {
	case_free := pattern.kind != .Slug && pattern.kind != .Prefix && pattern.kind != .Suffix && pattern.kind != .Contains
	if !str_allowed(s, info, case_free) {
		return
	}
	// An empty prefix, suffix or text is found in every string.
	if len(pattern.text) == 0 && pattern.kind >= .Prefix {
		return
	}
	for i in 0 ..< info.n_patterns {
		if info.patterns[i] == pattern {
			return
		}
	}
	if info.n_patterns == MAX_RULES {
		add_gap(s, GAP_TOO_MANY)
		return
	}
	info.patterns[info.n_patterns] = pattern
	info.n_patterns += 1
}

// str_choices adds a list of allowed texts; several lists must all hold.
str_choices :: proc(s: ^State, info: ^Str_Info, choices: []string) {
	if !str_allowed(s, info, false) {
		return
	}
	if info.n_choices == MAX_RULES {
		add_gap(s, GAP_TOO_MANY)
		return
	}
	info.choices[info.n_choices] = choices
	info.n_choices += 1
}

// str_length applies length limits. valo counts bytes unless the parser runs with `.Rune_Len`,
// JSON Schema counts characters. A character takes 1 to 4 bytes, so a byte minimum of n
// means at least ceil(n / 4) characters, and a byte maximum of n means at most n characters.
str_length :: proc(s: ^State, info: ^Str_Info, lo, hi: i64, has_lo, has_hi: bool) {
	widened := false
	if has_lo && lo > 0 {
		chars := lo
		if !s.opts.rune_len {
			chars = lo / 4
			if lo % 4 != 0 {
				chars += 1
			}
			widened = lo >= 2
		}
		info.min_len = max(info.min_len, chars)
	}
	if has_hi {
		switch {
		case hi < 0:
			// No length is below zero: nothing can pass.
			info.min_len = max(info.min_len, 1)
			info.has_max = true
			info.max_len = 0
		case info.trimmed:
			add_gap(s, GAP_AFTER_TRIM_MAX)
		case:
			info.max_len = min(info.max_len, hi) if info.has_max else hi
			info.has_max = true
			widened = widened || (!s.opts.rune_len && hi >= 1)
		}
	}
	if widened {
		add_gap(s, GAP_BYTES)
	}
}

// render_str writes the schema object of a text pipe.
render_str :: proc(s: ^State, info: ^Str_Info, with_default: bool) {
	first := true
	put_byte(s, '{')
	put_type_kw(s, &first, "string", info.pres.nullable)
	if info.n_formats > 0 {
		put_key(s, &first, "format")
		put_format(s, info.formats[0])
	}
	if info.min_len > 0 {
		put_key(s, &first, "minLength")
		put_i128(s, i128(info.min_len))
	}
	if info.has_max {
		put_key(s, &first, "maxLength")
		put_i128(s, i128(info.max_len))
	}
	if info.n_patterns > 0 {
		put_key(s, &first, "pattern")
		put_pattern(s, info.patterns[0])
	}
	if info.n_choices > 0 {
		put_key(s, &first, "enum")
		put_choices(s, info)
	}
	if info.n_formats > 1 || info.n_patterns > 1 {
		put_key(s, &first, "allOf")
		put_str_extras(s, info)
	}
	if with_default && info.has_default {
		put_key(s, &first, "default")
		put_json_string(s, info.default)
	}
	put_byte(s, '}')
}

// put_format appends a quoted format name.
put_format :: proc(s: ^State, format: Str_Format) {
	switch format {
	case .Email:
		put(s, `"email"`)
	case .Uri:
		put(s, `"uri"`)
	case .Uuid:
		put(s, `"uuid"`)
	case .Ipv4:
		put(s, `"ipv4"`)
	case .Ipv6:
		put(s, `"ipv6"`)
	case .Date:
		put(s, `"date"`)
	case .Date_Time:
		put(s, `"date-time"`)
	}
}

// put_choices appends the texts found in every choice list; null is allowed for a nullable field.
put_choices :: proc(s: ^State, info: ^Str_Info) {
	put_byte(s, '[')
	count := 0
	list := info.choices[0]
	for choice, i in list {
		if !choice_in_all(info, choice) || choice_seen(list[:i], choice) {
			continue
		}
		if count > 0 {
			put_byte(s, ',')
		}
		put_json_string(s, choice)
		count += 1
	}
	if info.pres.nullable {
		if count > 0 {
			put_byte(s, ',')
		}
		put(s, "null")
	}
	put_byte(s, ']')
}

// choice_in_all reports whether every choice list holds the text.
choice_in_all :: proc(info: ^Str_Info, choice: string) -> bool {
	for n in 1 ..< info.n_choices {
		if !choice_seen(info.choices[n], choice) {
			return false
		}
	}
	return true
}

// choice_seen reports whether the list holds the text.
choice_seen :: proc(list: []string, choice: string) -> bool {
	for item in list {
		if item == choice {
			return true
		}
	}
	return false
}

// put_str_extras appends the second and later formats and patterns as `allOf` entries.
put_str_extras :: proc(s: ^State, info: ^Str_Info) {
	put_byte(s, '[')
	first := true
	for i in 1 ..< info.n_formats {
		if !first {
			put_byte(s, ',')
		}
		first = false
		put(s, `{"format":`)
		put_format(s, info.formats[i])
		put_byte(s, '}')
	}
	for i in 1 ..< info.n_patterns {
		if !first {
			put_byte(s, ',')
		}
		first = false
		put(s, `{"pattern":`)
		put_pattern(s, info.patterns[i])
		put_byte(s, '}')
	}
	put_byte(s, ']')
}
