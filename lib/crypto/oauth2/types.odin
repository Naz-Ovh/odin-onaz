// Core types, owned results and lifecycle helpers for onaz:crypto/oauth2.
package oauth2

import "base:runtime"

// Error classifies OAuth protocol and client driver failures.
Error :: enum u8 {
	None,
	Invalid_Argument,
	State_Mismatch,
	OAuth_Error,
	Invalid_Response,
	Http_Error,
	Bad_Status,
	Out_Of_Memory,
}

// Auth_Style selects how client credentials reach the token endpoint.
Auth_Style :: enum u8 {
	Client_Secret_Basic,
	Client_Secret_Post,
	None,
}

// Config holds borrowed endpoint URLs, credentials and scope configuration.
Config :: struct {
	client_id, client_secret, auth_url, token_url, revoke_url, device_auth_url, redirect_url: string,
	scopes:     []string,
	auth_style: Auth_Style,
}

// Pkce is a stack-resident PKCE verifier and S256 challenge pair.
Pkce :: struct {
	verifier:     [64]u8,
	verifier_len: int,
	challenge:    [43]u8,
}

// Param is one extra query parameter for build_auth_url.
Param :: struct {
	name:  string,
	value: string,
}

// Token is an owned token response. Release it with token_destroy.
Token :: struct {
	access_token:    string,
	token_type:      string,
	refresh_token:   string,
	scope:           string,
	id_token:        string,
	expires_in:      i64,
	expires_at_unix: i64,
	allocator:       runtime.Allocator,
}

// OAuth_Error_Info is an owned OAuth error response. Release with error_info_destroy.
OAuth_Error_Info :: struct {
	code:        string,
	description: string,
	uri:         string,
	allocator:   runtime.Allocator,
}

// Device_Code is an owned RFC 8628 device authorization response.
Device_Code :: struct {
	device_code:              string,
	user_code:                string,
	verification_uri:         string,
	verification_uri_complete: string,
	expires_in:               i64,
	interval:                 i64,
	allocator:                runtime.Allocator,
}

// Callback_Result is an owned authorization callback query parse result.
Callback_Result :: struct {
	code:               string,
	state:              string,
	error_code:         string,
	error_description:  string,
	error_uri:          string,
	allocator:          runtime.Allocator,
}

// token_is_expired reports whether t's known expiry is within leeway_sec of now_unix.
token_is_expired :: proc(t: ^Token, now_unix: i64, leeway_sec: i64 = 30) -> bool {
	if t == nil {
		return true
	}
	if t.expires_at_unix <= 0 {
		return false
	}
	return t.expires_at_unix <= now_unix + leeway_sec
}

// token_destroy frees every owned field in t and zeroes it.
token_destroy :: proc(t: ^Token) {
	if t == nil {
		return
	}
	alloc := t.allocator
	if len(t.access_token) > 0 {
		runtime.delete(t.access_token, alloc)
	}
	if len(t.token_type) > 0 {
		runtime.delete(t.token_type, alloc)
	}
	if len(t.refresh_token) > 0 {
		runtime.delete(t.refresh_token, alloc)
	}
	if len(t.scope) > 0 {
		runtime.delete(t.scope, alloc)
	}
	if len(t.id_token) > 0 {
		runtime.delete(t.id_token, alloc)
	}
	t^ = {}
}

// error_info_destroy frees every owned field in info and zeroes it.
error_info_destroy :: proc(info: ^OAuth_Error_Info) {
	if info == nil {
		return
	}
	alloc := info.allocator
	if len(info.code) > 0 {
		runtime.delete(info.code, alloc)
	}
	if len(info.description) > 0 {
		runtime.delete(info.description, alloc)
	}
	if len(info.uri) > 0 {
		runtime.delete(info.uri, alloc)
	}
	info^ = {}
}

// device_code_destroy frees every owned field in d and zeroes it.
device_code_destroy :: proc(d: ^Device_Code) {
	if d == nil {
		return
	}
	alloc := d.allocator
	if len(d.device_code) > 0 {
		runtime.delete(d.device_code, alloc)
	}
	if len(d.user_code) > 0 {
		runtime.delete(d.user_code, alloc)
	}
	if len(d.verification_uri) > 0 {
		runtime.delete(d.verification_uri, alloc)
	}
	if len(d.verification_uri_complete) > 0 {
		runtime.delete(d.verification_uri_complete, alloc)
	}
	d^ = {}
}

// callback_destroy frees every owned field in r and zeroes it.
callback_destroy :: proc(r: ^Callback_Result) {
	if r == nil {
		return
	}
	alloc := r.allocator
	if len(r.code) > 0 {
		runtime.delete(r.code, alloc)
	}
	if len(r.state) > 0 {
		runtime.delete(r.state, alloc)
	}
	if len(r.error_code) > 0 {
		runtime.delete(r.error_code, alloc)
	}
	if len(r.error_description) > 0 {
		runtime.delete(r.error_description, alloc)
	}
	if len(r.error_uri) > 0 {
		runtime.delete(r.error_uri, alloc)
	}
	r^ = {}
}
