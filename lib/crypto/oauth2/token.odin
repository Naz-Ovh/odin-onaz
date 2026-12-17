// Token, error and device response parsing over njson.Cursor with form fallback.
package oauth2

import "base:runtime"
import "core:strings"
import "onaz:encoding/njson"

is_token_string_field :: proc(key: string) -> bool {
	switch key {
	case "access_token", "token_type", "refresh_token", "scope", "id_token", "error", "error_description", "error_uri":
		return true
	}
	return false
}

@(private)
assign_token_string :: proc(tok: ^Token, info: ^OAuth_Error_Info, key, value: string, allocator: runtime.Allocator) {
	switch key {
	case "access_token":
		replace_owned(&tok.access_token, value, allocator)
	case "token_type":
		replace_owned(&tok.token_type, value, allocator)
	case "refresh_token":
		replace_owned(&tok.refresh_token, value, allocator)
	case "scope":
		replace_owned(&tok.scope, value, allocator)
	case "id_token":
		replace_owned(&tok.id_token, value, allocator)
	case "error":
		replace_owned(&info.code, value, allocator)
	case "error_description":
		replace_owned(&info.description, value, allocator)
	case "error_uri":
		replace_owned(&info.uri, value, allocator)
	}
}

@(private)
parse_nonneg_i64 :: proc(s: string) -> (i64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	value: i64
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := i64(c - '0')
		if value > (max(i64) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

@(private)
njson_err_to_oauth :: proc(err: njson.Error) -> Error {
	if err.code == .No_Mem {
		return .Out_Of_Memory
	}
	return .Invalid_Response
}

@(private)
parse_token_json :: proc(body: []u8, tok: ^Token, info: ^OAuth_Error_Info, allocator: runtime.Allocator) -> Error {
	c := njson.cursor_init(body)
	if err := njson.cursor_enter_object(&c); err.code != .None {
		return .Invalid_Response
	}
	key_scratch: [dynamic]u8
	key_scratch.allocator = allocator
	defer delete(key_scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &key_scratch)
		if ferr.code != .None {
			return .Invalid_Response
		}
		if !has_more {
			break
		}
		kind, perr := njson.cursor_peek_kind(&c)
		if perr.code != .None {
			return .Invalid_Response
		}
		if is_token_string_field(key) {
			if kind != .String {
				return .Invalid_Response
			}
			value, verr := njson.cursor_read_string_alloc(&c, allocator, true)
			if verr.code != .None {
				return njson_err_to_oauth(verr)
			}
			assign_token_string(tok, info, key, value, allocator)
			continue
		}
		if key == "expires_in" {
			switch kind {
			case .String:
				value, verr := njson.cursor_read_string_alloc(&c, allocator, true)
				if verr.code != .None {
					return njson_err_to_oauth(verr)
				}
				n, ok := parse_nonneg_i64(value)
				free_string(value, allocator)
				if !ok {
					return .Invalid_Response
				}
				tok.expires_in = n
			case .Float:
				n, nerr := njson.cursor_read_i64(&c)
				if nerr.code != .None {
					return .Invalid_Response
				}
				if n < 0 {
					return .Invalid_Response
				}
				tok.expires_in = n
			case .Null:
				if serr := njson.cursor_read_null(&c); serr.code != .None {
					return .Invalid_Response
				}
			case .Bool, .Int, .Uint, .Array, .Object:
				return .Invalid_Response
			}
			continue
		}
		if serr := njson.cursor_skip(&c); serr.code != .None {
			return .Invalid_Response
		}
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return .Invalid_Response
	}
	return .None
}

@(private)
parse_token_form :: proc(body: []u8, tok: ^Token, info: ^OAuth_Error_Info, allocator: runtime.Allocator) -> Error {
	s := string(body)
	start := 0
	for {
		end := len(s)
		rel := strings.index_byte(s[start:], '&')
		if rel >= 0 {
			end = start + rel
		}
		pair := s[start:end]
		if len(pair) > 0 {
			key_raw, value_raw: string
			if eq := strings.index_byte(pair, '='); eq >= 0 {
				key_raw = pair[:eq]
				value_raw = pair[eq + 1:]
			} else {
				key_raw = pair
			}
			key, kerr := percent_decode_owned(key_raw, true, allocator)
			if kerr != .None {
				return kerr
			}
			if is_token_string_field(key) || key == "expires_in" {
				value, verr := percent_decode_owned(value_raw, true, allocator)
				if verr != .None {
					free_string(key, allocator)
					return verr
				}
				if key == "expires_in" {
					n, ok := parse_nonneg_i64(value)
					free_string(value, allocator)
					free_string(key, allocator)
					if !ok {
						return .Invalid_Response
					}
					tok.expires_in = n
				} else {
					assign_token_string(tok, info, key, value, allocator)
					free_string(key, allocator)
				}
			} else {
				free_string(key, allocator)
			}
		}
		if rel < 0 {
			break
		}
		start = end + 1
	}
	return .None
}

@(private)
trim_ws_bytes :: proc(body: []u8) -> []u8 {
	start := 0
	end := len(body)
	for start < end {
		c := body[start]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			start += 1
		} else {
			break
		}
	}
	for end > start {
		c := body[end - 1]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			end -= 1
		} else {
			break
		}
	}
	return body[start:end]
}

@(private)
contains_byte :: proc(s: []u8, target: u8) -> bool {
	for b in s {
		if b == target {
			return true
		}
	}
	return false
}

// parse_token_response parses a JSON or form-urlencoded token/error response.
@(require_results)
parse_token_response :: proc(body: []u8, now_unix: i64 = 0, allocator := context.allocator) -> (Token, OAuth_Error_Info, Error) {
	tok := Token{allocator = allocator}
	info := OAuth_Error_Info{allocator = allocator}
	keep := false
	defer if !keep {
		token_destroy(&tok)
		error_info_destroy(&info)
	}
	trimmed := trim_ws_bytes(body)
	if len(trimmed) == 0 {
		return {}, {}, .Invalid_Response
	}
	perr: Error
	if trimmed[0] == '{' {
		perr = parse_token_json(trimmed, &tok, &info, allocator)
	} else if contains_byte(trimmed, '=') {
		perr = parse_token_form(trimmed, &tok, &info, allocator)
	} else {
		return {}, {}, .Invalid_Response
	}
	if perr != .None {
		return {}, {}, perr
	}
	if len(info.code) > 0 {
		token_destroy(&tok)
		keep = true
		return Token{}, info, .OAuth_Error
	}
	if len(tok.access_token) == 0 || tok.expires_in < 0 {
		return {}, {}, .Invalid_Response
	}
	if now_unix > 0 && tok.expires_in > 0 {
		tok.expires_at_unix = now_unix + tok.expires_in
	}
	keep = true
	return tok, OAuth_Error_Info{}, .None
}

@(private)
is_device_string_field :: proc(key: string) -> bool {
	switch key {
	case "device_code", "user_code", "verification_uri", "verification_uri_complete", "error", "error_description", "error_uri":
		return true
	}
	return false
}

@(private)
assign_device_string :: proc(dev: ^Device_Code, info: ^OAuth_Error_Info, key, value: string, allocator: runtime.Allocator) {
	switch key {
	case "device_code":
		replace_owned(&dev.device_code, value, allocator)
	case "user_code":
		replace_owned(&dev.user_code, value, allocator)
	case "verification_uri":
		replace_owned(&dev.verification_uri, value, allocator)
	case "verification_uri_complete":
		replace_owned(&dev.verification_uri_complete, value, allocator)
	case "error":
		replace_owned(&info.code, value, allocator)
	case "error_description":
		replace_owned(&info.description, value, allocator)
	case "error_uri":
		replace_owned(&info.uri, value, allocator)
	}
}

// parse_device_response parses an RFC 8628 JSON device authorization response.
@(require_results)
parse_device_response :: proc(body: []u8, allocator := context.allocator) -> (Device_Code, OAuth_Error_Info, Error) {
	dev := Device_Code{allocator = allocator}
	info := OAuth_Error_Info{allocator = allocator}
	keep := false
	defer if !keep {
		device_code_destroy(&dev)
		error_info_destroy(&info)
	}
	c := njson.cursor_init(body)
	if err := njson.cursor_enter_object(&c); err.code != .None {
		return {}, {}, .Invalid_Response
	}
	key_scratch: [dynamic]u8
	key_scratch.allocator = allocator
	defer delete(key_scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &key_scratch)
		if ferr.code != .None {
			return {}, {}, .Invalid_Response
		}
		if !has_more {
			break
		}
		kind, perr := njson.cursor_peek_kind(&c)
		if perr.code != .None {
			return {}, {}, .Invalid_Response
		}
		if is_device_string_field(key) {
			if kind != .String {
				return {}, {}, .Invalid_Response
			}
			value, verr := njson.cursor_read_string_alloc(&c, allocator, true)
			if verr.code != .None {
				return {}, {}, njson_err_to_oauth(verr)
			}
			assign_device_string(&dev, &info, key, value, allocator)
			continue
		}
		if key == "expires_in" || key == "interval" {
			if kind != .Float {
				return {}, {}, .Invalid_Response
			}
			n, nerr := njson.cursor_read_i64(&c)
			if nerr.code != .None || n < 0 {
				return {}, {}, .Invalid_Response
			}
			if key == "expires_in" {
				dev.expires_in = n
			} else {
				dev.interval = n
			}
			continue
		}
		if serr := njson.cursor_skip(&c); serr.code != .None {
			return {}, {}, .Invalid_Response
		}
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return {}, {}, .Invalid_Response
	}
	if len(info.code) > 0 {
		device_code_destroy(&dev)
		keep = true
		return Device_Code{}, info, .OAuth_Error
	}
	if len(dev.device_code) == 0 || len(dev.user_code) == 0 || len(dev.verification_uri) == 0 {
		return {}, {}, .Invalid_Response
	}
	if dev.interval <= 0 {
		dev.interval = 5
	}
	keep = true
	return dev, OAuth_Error_Info{}, .None
}
