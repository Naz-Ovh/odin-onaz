package middleware

import i18n "onaz:i18n"
import "onaz:ono/request"

Static_Header :: request.Static_Header
value :: request.value

// Internal: the Basic login of the innermost Basic middleware, for basic_user.
Basic_Identity :: struct {
	top: string,
}

// basic_user returns the user name Basic accepted for this request, or "" when none did.
// Memory: points into the request; valid until the request ends. See: Basic
basic_user :: proc(r: ^Request) -> string {
	head, ok := value(r, ^Basic_Identity)
	if !ok || head == nil {
		return ""
	}
	return head.top
}

// request_id returns the ID Request_Id gave this request, or "" when it did not run.
// Memory: lives in the request arena until the request ends. See: Request_Id
request_id :: proc(r: ^Request) -> string {
	if r == nil {
		return ""
	}
	return r._request_id
}

// Internal: the prepared Language state of one registration.
Language_Data :: struct {
	skip:        Skip,
	set:         i18n.Language_Set,
	supported:   []string,
	from:        []Language_Source,
	path_param:  string,
	query_name:  string,
	cookie_name: string,
	remember:    bool,
	content:     []Static_Header,
	vary:        Static_Header,
}

// language returns the tag Language selected for this request, or "" when it did not run.
// Memory: points into the prepared supported list; valid while the app lives. See: Language
language :: proc(r: ^Request) -> string {
	if r == nil || r._language == nil {
		return ""
	}
	idx := r._language_index
	if idx < 0 || idx >= len((cast(^Language_Data)r._language).supported) {
		return ""
	}
	return (cast(^Language_Data)r._language).supported[idx]
}

// language_index returns the place of the selected tag in Language.supported, or 0 when it did not run.
// See: language, Language
language_index :: proc(r: ^Request) -> int {
	if r == nil || r._language == nil {
		return 0
	}
	idx := r._language_index
	if idx < 0 || idx >= len((cast(^Language_Data)r._language).supported) {
		return 0
	}
	return idx
}
