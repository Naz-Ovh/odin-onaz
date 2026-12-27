package middleware

import i18n "onaz:i18n"
import "onaz:ono/request"

Static_Header :: request.Static_Header
value :: request.value

Basic_Identity :: struct {
	top: string,
}

basic_user :: proc(r: ^Request) -> string {
	head, ok := value(r, ^Basic_Identity)
	if !ok || head == nil {
		return ""
	}
	return head.top
}

request_id :: proc(r: ^Request) -> string {
	if r == nil {
		return ""
	}
	return r._request_id
}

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
