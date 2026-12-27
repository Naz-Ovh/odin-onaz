package ono

import oa_core "onaz:ono/middleware/openapi"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "onaz:valo"

// code_word maps every valo.Code to its fixed, documented word in an error object.
@(private)
code_word :: proc(code: valo.Code) -> string {
	switch code {
	case .None:
		return "none"
	case .Required:
		return "required"
	case .Null_Not_Allowed:
		return "null_not_allowed"
	case .Wrong_Type:
		return "wrong_type"
	case .Out_Of_Range:
		return "out_of_range"
	case .Too_Short:
		return "too_short"
	case .Too_Long:
		return "too_long"
	case .Exact_Len:
		return "exact_len"
	case .Min:
		return "min"
	case .Max:
		return "max"
	case .Range:
		return "range"
	case .Gt:
		return "gt"
	case .Lt:
		return "lt"
	case .Multiple_Of:
		return "multiple_of"
	case .Not_Finite:
		return "not_finite"
	case .Not_In_Choices:
		return "not_in_choices"
	case .Prefix:
		return "prefix"
	case .Suffix:
		return "suffix"
	case .Contains:
		return "contains"
	case .Invalid_Email:
		return "invalid_email"
	case .Invalid_Url:
		return "invalid_url"
	case .Invalid_Uuid:
		return "invalid_uuid"
	case .Invalid_Ipv4:
		return "invalid_ipv4"
	case .Invalid_Ipv6:
		return "invalid_ipv6"
	case .Invalid_Date:
		return "invalid_date"
	case .Invalid_Datetime:
		return "invalid_datetime"
	case .Invalid_Slug:
		return "invalid_slug"
	case .Invalid_Semver:
		return "invalid_semver"
	case .Invalid_Hex:
		return "invalid_hex"
	case .Invalid_Digits:
		return "invalid_digits"
	case .Invalid_Alpha:
		return "invalid_alpha"
	case .Invalid_Alnum:
		return "invalid_alnum"
	case .Must_Be_True:
		return "must_be_true"
	case .Must_Be_False:
		return "must_be_false"
	case .Too_Few_Items:
		return "too_few_items"
	case .Too_Many_Items:
		return "too_many_items"
	case .Duplicate_Item:
		return "duplicate_item"
	case .Fixed_Len_Mismatch:
		return "fixed_len_mismatch"
	case .Unknown_Field:
		return "unknown_field"
	case .Syntax:
		return "syntax"
	case .Scratch_Too_Small:
		return "scratch_too_small"
	case .Out_Of_Memory:
		return "out_of_memory"
	case .Custom:
		return "custom"
	}
	return "custom"
}

// status_title returns the HTTP reason phrase of a valid_* answer status.
@(private)
status_title :: proc(status: u16) -> string {
	switch status {
	case 400:
		return "Bad Request"
	case 413:
		return "Payload Too Large"
	case 415:
		return "Unsupported Media Type"
	case 422:
		return "Unprocessable Entity"
	case 500:
		return "Internal Server Error"
	case:
		return "Error"
	}
}

// write_json_string writes a JSON string and escapes quotes, backslashes and control bytes. Bytes that
// are not UTF-8 become U+FFFD, because the text may come from a client.
@(private)
write_json_string :: proc(b: ^strings.Builder, text: string) {
	s := text
	if !utf8.valid_string(s) {
		clean, err := strings.to_valid_utf8(s, "\uFFFD", b.buf.allocator)
		s = clean if err == nil else ""
	}
	strings.write_byte(b, '"')
	for ch in transmute([]u8)s {
		switch ch {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\b':
			strings.write_string(b, `\b`)
		case '\f':
			strings.write_string(b, `\f`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				hex := "0123456789abcdef"
				strings.write_string(b, `\u00`)
				strings.write_byte(b, hex[ch >> 4])
				strings.write_byte(b, hex[ch & 0x0f])
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

// limit_kind picks the storage class of a numeric issue limit: 0 = i64, 1 = u64, 2 = f64.
@(private)
limit_kind :: proc(issue: valo.Issue) -> int {
	if issue.limit_u64 != 0 || issue.limit_hi_u64 != 0 {
		return 1
	}
	if issue.limit_f64 != 0 || issue.limit_hi_f64 != 0 {
		return 2
	}
	return 0
}

// write_primary_limit writes the main numeric limit of an issue (min, or the single max).
@(private)
write_primary_limit :: proc(b: ^strings.Builder, issue: valo.Issue) {
	switch limit_kind(issue) {
	case 1:
		buf: [32]u8
		text := strconv.write_uint(buf[:], issue.limit_u64, 10)
		strings.write_string(b, text)
	case 2:
		buf: [64]u8
		text, ok := strconv.write_float(buf[:], issue.limit_f64, 'g', -1, 64, {})
		if ok {
			strings.write_string(b, text)
		} else {
			strings.write_string(b, "0")
		}
	case:
		buf: [32]u8
		text := strconv.write_int(buf[:], issue.limit_i64, 10)
		strings.write_string(b, text)
	}
}

// write_high_limit writes the upper numeric limit of a range issue.
@(private)
write_high_limit :: proc(b: ^strings.Builder, issue: valo.Issue) {
	switch limit_kind(issue) {
	case 1:
		buf: [32]u8
		text := strconv.write_uint(buf[:], issue.limit_hi_u64, 10)
		strings.write_string(b, text)
	case 2:
		buf: [64]u8
		text, ok := strconv.write_float(buf[:], issue.limit_hi_f64, 'g', -1, 64, {})
		if ok {
			strings.write_string(b, text)
		} else {
			strings.write_string(b, "0")
		}
	case:
		buf: [32]u8
		text := strconv.write_int(buf[:], issue.limit_hi_i64, 10)
		strings.write_string(b, text)
	}
}

// write_issue_limits appends the min and max numbers of an issue, when its code has a limit.
@(private)
write_issue_limits :: proc(b: ^strings.Builder, issue: valo.Issue) {
	switch issue.code {
	case .Too_Short, .Min, .Gt, .Too_Few_Items:
		strings.write_string(b, `,"min":`)
		write_primary_limit(b, issue)
	case .Too_Long, .Max, .Lt, .Too_Many_Items:
		strings.write_string(b, `,"max":`)
		write_primary_limit(b, issue)
	case .Range:
		strings.write_string(b, `,"min":`)
		write_primary_limit(b, issue)
		strings.write_string(b, `,"max":`)
		write_high_limit(b, issue)
	case .Exact_Len, .Fixed_Len_Mismatch:
		strings.write_string(b, `,"min":`)
		write_primary_limit(b, issue)
		strings.write_string(b, `,"max":`)
		write_primary_limit(b, issue)
	case .None, .Required, .Null_Not_Allowed, .Wrong_Type, .Out_Of_Range,
		.Multiple_Of, .Not_Finite, .Not_In_Choices, .Prefix, .Suffix, .Contains,
		.Invalid_Email, .Invalid_Url, .Invalid_Uuid, .Invalid_Ipv4, .Invalid_Ipv6,
		.Invalid_Date, .Invalid_Datetime, .Invalid_Slug, .Invalid_Semver, .Invalid_Hex,
		.Invalid_Digits, .Invalid_Alpha, .Invalid_Alnum, .Must_Be_True, .Must_Be_False,
		.Duplicate_Item, .Unknown_Field, .Syntax, .Scratch_Too_Small, .Out_Of_Memory, .Custom:
	}
}

// problem_from_issues builds an application/problem+json answer in the request arena.
@(private)
problem_from_issues :: proc(c: ^Ctx($S), status: u16, issues: []valo.Issue) -> Res {
	b := strings.builder_make(c.arena)
	strings.write_string(&b, `{"title":`)
	write_json_string(&b, status_title(status))
	strings.write_string(&b, `,"status":`)
	buf: [16]u8
	strings.write_string(&b, strconv.write_int(buf[:], i64(status), 10))
	strings.write_string(&b, `,"errors":[`)
	for issue, i in issues {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, `{"path":`)
		write_json_string(&b, issue.path)
		strings.write_string(&b, `,"code":`)
		write_json_string(&b, code_word(issue.code))
		strings.write_string(&b, `,"message":`)
		message := issue.message
		if len(message) == 0 {
			message = valo.default_message(issue.code)
		}
		write_json_string(&b, message)
		write_issue_limits(&b, issue)
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, "]}")
	return Body{status = status, content_type = oa_core.PROBLEM_TYPE, data = transmute([]u8)strings.to_string(b)}
}

// valid_issue_answer calls on_invalid, then builds the problem+json answer for these issues.
@(private)
valid_issue_answer :: proc(c: ^Ctx($S), status: u16, issues: []valo.Issue, opts: Valid_Options, max_errors: int) -> Res {
	shown := issues
	if max_errors > 0 && len(shown) > max_errors {
		shown = shown[:max_errors]
	}
	if opts.on_invalid != nil {
		if custom := opts.on_invalid(c, shown); custom != nil {
			return custom
		}
	}
	return problem_from_issues(c, status, shown)
}

// valid_report_answer turns a valo report into nil or a problem+json answer.
@(private)
valid_report_answer :: proc(c: ^Ctx($S), ok: bool, issues: []valo.Issue, opts: Valid_Options, max_errors: int) -> Res {
	if ok {
		return nil
	}
	count := len(issues)
	if count > max_errors {
		count = max_errors
	}
	shown := issues[:count]
	status: u16 = 422
	for issue in shown {
		if issue.code == .Syntax {
			status = 400
			break
		}
		if issue.code == .Out_Of_Memory || issue.code == .Scratch_Too_Small {
			status = 500
		}
	}
	if len(shown) == 0 {
		code: valo.Code = .Custom if status == 422 else .Syntax
		fallback := [1]valo.Issue{{code = code, message = "invalid input"}}
		return valid_issue_answer(c, status, fallback[:], opts, max_errors)
	}
	return valid_issue_answer(c, status, shown, opts, max_errors)
}

// valid_oom_answer returns a problem+json answer for allocation failure.
@(private)
valid_oom_answer :: proc(c: ^Ctx($S), opts: Valid_Options, max_errors: int) -> Res {
	issue := [1]valo.Issue{{code = .Out_Of_Memory, message = "out of memory"}}
	return valid_issue_answer(c, 500, issue[:], opts, max_errors)
}
