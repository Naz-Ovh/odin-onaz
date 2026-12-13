package youtube

import "base:runtime"
import json "core:encoding/json"
import "core:strings"

// What the extension reports for a YouTube page, plus a reader for a
// watch page's HTML. Port of crates/fdm-youtube/src/page.rs.

// Page_Data mirrors the extension's YouTube page message. Empty strings
// and nil Maybes mean absent.
Page_Data :: struct {
	video_id:        string,
	page_url:        string,
	title:           string,
	player_url:      string,
	sts:             Maybe(u32),
	visitor_data:    string,
	datasync_id:     string,
	logged_in:       Maybe(bool),
	session_index:   Maybe(u32),
	client_json:     string,
	player_response: string,
	po_token:        string,
	user_agent:      string,
}

// is_video_id: [\w-]{10,12} or [\w-]{33} (IDM's id pattern).
is_video_id :: proc "contextless" (id: string) -> bool {
	if !(len(id) >= 10 && len(id) <= 12 || len(id) == 33) {
		return false
	}
	for i in 0 ..< len(id) {
		c := id[i]
		if !(is_alpha_byte(c) || is_digit_byte(c) || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

url_path_query :: proc "contextless" (url: string) -> (path: string, has_path: bool) {
	scheme_end := strings.index(url, "://")
	if scheme_end < 0 {
		return "", false
	}
	rest := url[scheme_end + 3:]
	slash := strings.index_byte(rest, '/')
	if slash < 0 {
		return "", false
	}
	full := rest[slash:]
	if frag := strings.index_byte(full, '#'); frag >= 0 {
		full = full[:frag]
	}
	if q := strings.index_byte(full, '?'); q >= 0 {
		return full[:q], true
	}
	return full, true
}

// extract_video_id returns the video id in a YouTube URL (watch, shorts,
// embed, live paths and youtu.be are handled by callers via the same
// rules; see video_id_from_url).
extract_video_id :: proc(url: string) -> (string, bool) {
	return video_id_from_url(url)
}

// video_id_from_url: IDM's regex over watch?v=, shorts/, embed/ and
// embed?docid=, plus youtu.be/<id> and /live/<id>.
video_id_from_url :: proc(url: string) -> (string, bool) {
	path, has_path := url_path_query(url)
	if !has_path {
		return "", false
	}
	// Host check for youtu.be: slice between :// and the first / ? #.
	if path == "/watch" {
		value, found := urlq_get(url, "v", context.temp_allocator)
		if found && is_video_id(value) {
			return clone_str(value, context.allocator), true
		}
		return "", false
	}
	prefixes := [3]string{"/shorts/", "/embed/", "/live/"}
	for prefix_index in 0 ..< 3 {
		prefix := prefixes[prefix_index]
		if strings.has_prefix(path, prefix) {
			rest := path[len(prefix):]
			end := strings.index_byte(rest, '/')
			candidate := rest
			if end >= 0 {
				candidate = rest[:end]
			}
			if len(candidate) > 0 && is_video_id(candidate) {
				return clone_str(candidate, context.allocator), true
			}
			return "", false
		}
	}
	if path == "/embed" || path == "/embed/" {
		value, found := urlq_get(url, "docid", context.temp_allocator)
		if found && is_video_id(value) {
			return clone_str(value, context.allocator), true
		}
		return "", false
	}
	if is_youtu_be(url) {
		rest := path[1:]
		end := strings.index_byte(rest, '/')
		candidate := rest
		if end >= 0 {
			candidate = rest[:end]
		}
		if is_video_id(candidate) {
			return clone_str(candidate, context.allocator), true
		}
	}
	return "", false
}

is_youtu_be :: proc "contextless" (url: string) -> bool {
	scheme_end := strings.index(url, "://")
	if scheme_end < 0 {
		return false
	}
	rest := url[scheme_end + 3:]
	end := len(rest)
	if slash := strings.index_byte(rest, '/'); slash >= 0 && slash < end {
		end = slash
	}
	host := rest[:end]
	return host == "youtu.be" || host == "www.youtu.be"
}

// page_video_id: video_id when valid, else from page_url.
page_video_id :: proc(page: Page_Data, allocator: runtime.Allocator) -> (string, bool) {
	if is_video_id(page.video_id) {
		return clone_str(page.video_id, allocator), true
	}
	if len(page.page_url) > 0 {
		id, ok := video_id_from_url(page.page_url)
		if ok {
			defer delete(id, context.allocator)
			return clone_str(id, allocator), true
		}
	}
	return "", false
}

// json_object_after returns the balanced JSON object after marker.
json_object_after :: proc(text: string, marker: string, allocator: runtime.Allocator) -> (string, bool) {
	found := strings.index(text, marker)
	if found < 0 {
		return "", false
	}
	start := found + len(marker)
	if start >= len(text) || text[start] != '{' {
		return "", false
	}
	depth := 0
	in_str := false
	esc := false
	for i := start; i < len(text); i += 1 {
		b := text[i]
		if in_str {
			switch {
			case esc:
				esc = false
			case b == '\\':
				esc = true
			case b == '"':
				in_str = false
			case:
			}
			continue
		}
		switch b {
		case '"':
			in_str = true
		case '{':
			depth += 1
		case '}':
			depth -= 1
			if depth == 0 {
				return clone_str(text[start:i + 1], allocator), true
			}
		case:
		}
	}
	return "", false
}

json_string_after :: proc(text: string, marker: string, allocator: runtime.Allocator) -> (string, bool) {
	found := strings.index(text, marker)
	if found < 0 {
		return "", false
	}
	rest := strings.trim_left_space(text[found + len(marker):])
	if len(rest) == 0 || rest[0] != '"' {
		return "", false
	}
	esc := false
	for i := 1; i < len(rest); i += 1 {
		c := rest[i]
		if esc {
			esc = false
			continue
		}
		if c == '\\' {
			esc = true
			continue
		}
		if c == '"' {
			value, err := json.parse_string(rest[:i + 1], .JSON, true, context.temp_allocator)
			if err != .None {
				return "", false
			}
			defer json.destroy_value(value, context.temp_allocator)
			s, is_str := value.(json.String)
			if !is_str || len(s) == 0 {
				return "", false
			}
			return clone_str(string(s), allocator), true
		}
	}
	return "", false
}

word_after :: proc (text: string, marker: string) -> (string, bool) {
	found := strings.index(text, marker)
	if found < 0 {
		return "", false
	}
	rest := strings.trim_left_space(text[found + len(marker):])
	end := 0
	for end < len(rest) && (is_alpha_byte(rest[end]) || is_digit_byte(rest[end]) || rest[end] == '_') {
		end += 1
	}
	if end == 0 {
		return "", false
	}
	return rest[:end], true
}

number_after :: proc (text: string, marker: string) -> (u32, bool) {
	word, ok := word_after(text, marker)
	if !ok {
		return 0, false
	}
	return parse_u32_str(word)
}

// client_field reads a string field of INNERTUBE_CONTEXT.client.
client_field :: proc(page: Page_Data, key: string, allocator: runtime.Allocator) -> (string, bool) {
	if len(page.client_json) == 0 {
		return "", false
	}
	root, err := json.parse_string(page.client_json, .JSON, true, context.temp_allocator)
	if err != .None {
		return "", false
	}
	defer json.destroy_value(root, context.temp_allocator)
	value := jget(root, key)
	#partial switch v in value {
	case json.String:
		if len(v) == 0 {
			return "", false
		}
		return clone_str(string(v), allocator), true
	case json.Integer:
		return u64_to_string(u64(v), allocator), true
	case json.Float:
		if v < 0 {
			return "", false
		}
		return u64_to_string(u64(v), allocator), true
	case:
		return "", false
	}
}

lenient_u32_value :: proc(value: json.Value) -> Maybe(u32) {
	#partial switch v in value {
	case json.Integer:
		if v < 0 || v > i64(max(u32)) {
			return nil
		}
		return u32(v)
	case json.Float:
		if v < 0 || v > f64(max(u32)) {
			return nil
		}
		return u32(v)
	case json.String:
		parsed, ok := parse_u32_str(strings.trim_space(string(v)))
		if !ok {
			return nil
		}
		return parsed
	case:
		return nil
	}
}

lenient_bool_value :: proc(value: json.Value) -> Maybe(bool) {
	#partial switch v in value {
	case json.Boolean:
		return bool(v)
	case json.String:
		switch string(v) {
		case "true", "1":
			return true
		case "false", "0":
			return false
		case:
			return nil
		}
	case json.Integer:
		return v != 0
	case:
		return nil
	}
}

page_data_from_json :: proc(text: string, allocator: runtime.Allocator) -> (Page_Data, bool) {
	root, err := json.parse_string(text, .JSON, true, context.temp_allocator)
	if err != .None {
		return {}, false
	}
	defer json.destroy_value(root, context.temp_allocator)
	if _, is_obj := root.(json.Object); !is_obj {
		return {}, false
	}
	page: Page_Data
	page.video_id = clone_or_empty(jget(root, "videoId"), allocator)
	page.page_url = clone_or_empty(jget(root, "pageUrl"), allocator)
	page.title = clone_or_empty(jget(root, "title"), allocator)
	page.player_url = clone_or_empty(jget(root, "playerUrl"), allocator)
	page.sts = lenient_u32_value(jget(root, "sts"))
	page.visitor_data = clone_or_empty(jget(root, "visitorData"), allocator)
	page.datasync_id = clone_or_empty(jget(root, "datasyncId"), allocator)
	page.logged_in = lenient_bool_value(jget(root, "loggedIn"))
	page.session_index = lenient_u32_value(jget(root, "sessionIndex"))
	client := jget(root, "client")
	if s, is_str := client.(json.String); is_str {
		page.client_json = clone_str(string(s), allocator)
	} else if client != nil {
		data, merr := json.marshal(client, {}, allocator)
		if merr == nil {
			page.client_json = clone_str(string(data), allocator)
			delete(data, allocator)
		}
	}
	page.player_response = clone_or_empty(jget(root, "playerResponse"), allocator)
	page.po_token = clone_or_empty(jget(root, "poToken"), allocator)
	page.user_agent = clone_or_empty(jget(root, "userAgent"), allocator)
	return page, true
}

// page_data_from_watch_html reads a watch page the way IDM's handler
// does (ytInitialPlayerResponse and the ytcfg values).
page_data_from_watch_html :: proc(html: string, page_url: string, allocator: runtime.Allocator) -> Page_Data {
	page: Page_Data
	if response, ok := json_object_after(html, "ytInitialPlayerResponse = ", allocator); ok {
		page.player_response = response
	} else if response2, ok2 := json_object_after(html, "ytInitialPlayerResponse=", allocator); ok2 {
		page.player_response = response2
	}
	if len(page.player_response) > 0 {
		if root, err := json.parse_string(page.player_response, .JSON, true, context.temp_allocator); err == .None {
			defer json.destroy_value(root, context.temp_allocator)
			page.title = clone_or_empty(jget(jget(root, "videoDetails"), "title"), allocator)
		}
	}
	if id, ok := video_id_from_url(page_url); ok {
		defer delete(id, context.allocator)
		page.video_id = clone_str(id, allocator)
	}
	page.page_url = clone_str(page_url, allocator)
	if url, ok := json_string_after(html, "\"PLAYER_JS_URL\":", allocator); ok {
		page.player_url = url
	} else if url2, ok2 := json_string_after(html, "\"jsUrl\":", allocator); ok2 {
		page.player_url = url2
	}
	if sts, ok := number_after(html, "\"STS\":"); ok {
		page.sts = sts
	}
	if visitor, ok := json_string_after(html, "\"EOM_VISITOR_DATA\":", allocator); ok {
		page.visitor_data = visitor
	} else if visitor2, ok2 := json_string_after(html, "\"VISITOR_DATA\":", allocator); ok2 {
		page.visitor_data = visitor2
	}
	if datasync, ok := json_string_after(html, "\"DATASYNC_ID\":", allocator); ok {
		page.datasync_id = datasync
	}
	if word, ok := word_after(html, "\"LOGGED_IN\":"); ok {
		page.logged_in = word == "true"
	}
	if session, ok := json_string_after(html, "\"SESSION_INDEX\":", allocator); ok {
		defer delete(session, allocator)
		if parsed, pok := parse_u32_str(session); pok {
			page.session_index = parsed
		}
	}
	if client, ok := json_object_after(html, "\"INNERTUBE_CONTEXT\":{\"client\":", allocator); ok {
		page.client_json = client
	}
	return page
}