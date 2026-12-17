// Thin HTTP driver over onaz:net/http for the OAuth 2.0 protocol core.
package oauth2

import "base:runtime"
import "core:time"
import http "onaz:net/http"

@(private)
http_error_to_oauth :: proc(err: http.Error) -> Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case runtime.Allocator_Error:
		_ = e
		return .Out_Of_Memory
	}
	return .Http_Error
}

@(private)
resolve_now_unix :: proc(now_unix: i64) -> i64 {
	if now_unix != 0 {
		return now_unix
	}
	return time.time_to_unix(time.now())
}

@(private)
has_content_type :: proc(headers: []http.Header) -> bool {
	target := "Content-Type"
	for h in headers {
		if len(h.name) != len(target) {
			continue
		}
		match := true
		for i in 0 ..< len(h.name) {
			a, b := h.name[i], target[i]
			if a >= 'A' && a <= 'Z' {
				a += 'a' - 'A'
			}
			if b >= 'A' && b <= 'Z' {
				b += 'a' - 'A'
			}
			if a != b {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

@(private, require_results)
post_form_body :: proc(url, body: string, cfg: Config, http_opts: http.Options, allocator: runtime.Allocator) -> (resp_body: []u8, status: u16, err: Error) {
	opts := http_opts
	merged: []http.Header = nil
	if !has_content_type(opts.headers) {
		next, merr := make([]http.Header, len(opts.headers) + 1, allocator)
		if merr != nil {
			return nil, 0, .Out_Of_Memory
		}
		copy(next, opts.headers)
		next[len(opts.headers)] = http.Header{name = "Content-Type", value = "application/x-www-form-urlencoded"}
		merged = next
		opts.headers = next
	}
	defer if merged != nil {
		runtime.delete(merged, allocator)
	}
	if cfg.auth_style == .Client_Secret_Basic {
		opts.basic_auth = http.Basic_Credentials{
			username = cfg.client_id,
			password = cfg.client_secret,
			set      = true,
		}
	} else {
		opts.basic_auth = http.Basic_Credentials{}
	}
	res, req_err := http.request(.POST, url, transmute([]u8)body, opts, allocator)
	if req_err != nil {
		return nil, 0, http_error_to_oauth(req_err)
	}
	defer http.result_destroy(&res)
	data, body_err := http.body_read_all(&res, allocator)
	if body_err != nil {
		return nil, res.status, http_error_to_oauth(body_err)
	}
	return data, res.status, .None
}

@(private, require_results)
token_call :: proc(cfg: Config, body: string, now_unix: i64, http_opts: http.Options, allocator: runtime.Allocator) -> (Token, OAuth_Error_Info, Error) {
	resp, status, err := post_form_body(cfg.token_url, body, cfg, http_opts, allocator)
	if err != .None {
		return {}, {}, err
	}
	defer if resp != nil {
		runtime.delete(resp, allocator)
	}
	now := resolve_now_unix(now_unix)
	if status < 200 || status >= 300 {
		tok, info, perr := parse_token_response(resp, now, allocator)
		if perr == .OAuth_Error {
			return {}, info, .OAuth_Error
		}
		token_destroy(&tok)
		error_info_destroy(&info)
		if perr == .Out_Of_Memory {
			return {}, {}, .Out_Of_Memory
		}
		return {}, {}, .Bad_Status
	}
	return parse_token_response(resp, now, allocator)
}

// exchange_code exchanges an authorization code for tokens via the token endpoint.
@(require_results)
exchange_code :: proc(cfg: Config, code: string, pkce: ^Pkce = nil, http_opts := http.Options{}, now_unix: i64 = 0, allocator := context.allocator) -> (Token, OAuth_Error_Info, Error) {
	if len(cfg.token_url) == 0 || len(cfg.client_id) == 0 || len(code) == 0 || len(cfg.redirect_url) == 0 {
		return {}, {}, .Invalid_Argument
	}
	body, berr := build_exchange_body(cfg, code, pkce, allocator)
	if berr != .None {
		return {}, {}, berr
	}
	defer runtime.delete(body, allocator)
	return token_call(cfg, body, now_unix, http_opts, allocator)
}

// refresh_token obtains a new access token with a refresh token.
@(require_results)
refresh_token :: proc(cfg: Config, refresh_tok: string, http_opts := http.Options{}, now_unix: i64 = 0, allocator := context.allocator) -> (Token, OAuth_Error_Info, Error) {
	if len(cfg.token_url) == 0 || len(cfg.client_id) == 0 || len(refresh_tok) == 0 {
		return {}, {}, .Invalid_Argument
	}
	body, berr := build_refresh_body(cfg, refresh_tok, allocator)
	if berr != .None {
		return {}, {}, berr
	}
	defer runtime.delete(body, allocator)
	return token_call(cfg, body, now_unix, http_opts, allocator)
}

// client_credentials requests an application token with the client credentials grant.
@(require_results)
client_credentials :: proc(cfg: Config, http_opts := http.Options{}, now_unix: i64 = 0, allocator := context.allocator) -> (Token, OAuth_Error_Info, Error) {
	if len(cfg.token_url) == 0 || len(cfg.client_id) == 0 {
		return {}, {}, .Invalid_Argument
	}
	body, berr := build_client_credentials_body(cfg, allocator)
	if berr != .None {
		return {}, {}, berr
	}
	defer runtime.delete(body, allocator)
	return token_call(cfg, body, now_unix, http_opts, allocator)
}

// device_authorize starts an RFC 8628 device authorization flow.
@(require_results)
device_authorize :: proc(cfg: Config, http_opts := http.Options{}, allocator := context.allocator) -> (Device_Code, OAuth_Error_Info, Error) {
	if len(cfg.device_auth_url) == 0 || len(cfg.client_id) == 0 {
		return {}, {}, .Invalid_Argument
	}
	body, berr := build_device_authorize_body(cfg, allocator)
	if berr != .None {
		return {}, {}, berr
	}
	defer runtime.delete(body, allocator)
	resp, status, err := post_form_body(cfg.device_auth_url, body, cfg, http_opts, allocator)
	if err != .None {
		return {}, {}, err
	}
	defer if resp != nil {
		runtime.delete(resp, allocator)
	}
	if status < 200 || status >= 300 {
		dev, info, perr := parse_device_response(resp, allocator)
		if perr == .OAuth_Error {
			return {}, info, .OAuth_Error
		}
		device_code_destroy(&dev)
		error_info_destroy(&info)
		if perr == .Out_Of_Memory {
			return {}, {}, .Out_Of_Memory
		}
		return {}, {}, .Bad_Status
	}
	return parse_device_response(resp, allocator)
}

// poll_device_token performs one RFC 8628 device token poll request.
@(require_results)
poll_device_token :: proc(cfg: Config, device_code: string, http_opts := http.Options{}, now_unix: i64 = 0, allocator := context.allocator) -> (Token, OAuth_Error_Info, Error) {
	if len(cfg.token_url) == 0 || len(cfg.client_id) == 0 || len(device_code) == 0 {
		return {}, {}, .Invalid_Argument
	}
	body, berr := build_device_token_body(cfg, device_code, allocator)
	if berr != .None {
		return {}, {}, berr
	}
	defer runtime.delete(body, allocator)
	return token_call(cfg, body, now_unix, http_opts, allocator)
}

// revoke_token submits an RFC 7009 token revocation request.
@(require_results)
revoke_token :: proc(cfg: Config, token: string, token_type_hint := "", http_opts := http.Options{}, allocator := context.allocator) -> (OAuth_Error_Info, Error) {
	if len(cfg.revoke_url) == 0 || len(cfg.client_id) == 0 || len(token) == 0 {
		return {}, .Invalid_Argument
	}
	body, berr := build_revoke_body(cfg, token, token_type_hint, allocator)
	if berr != .None {
		return {}, berr
	}
	defer runtime.delete(body, allocator)
	resp, status, err := post_form_body(cfg.revoke_url, body, cfg, http_opts, allocator)
	if err != .None {
		return {}, err
	}
	defer if resp != nil {
		runtime.delete(resp, allocator)
	}
	if status >= 200 && status < 300 {
		return {}, .None
	}
	tok, info, perr := parse_token_response(resp, 0, allocator)
	token_destroy(&tok)
	if perr == .OAuth_Error {
		return info, .OAuth_Error
	}
	error_info_destroy(&info)
	if perr == .Out_Of_Memory {
		return {}, .Out_Of_Memory
	}
	return {}, .Bad_Status
}
