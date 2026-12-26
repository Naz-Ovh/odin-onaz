// GitHub client configuration, raw request envelope, GraphQL and App JWT.
package github

import "base:runtime"
import "core:strings"
import "core:time"
import "onaz:net/http"
import "onaz:crypto/jwt"

DEFAULT_API_URL :: "https://api.github.com"
DEFAULT_UPLOAD_URL :: "https://uploads.github.com"
API_VERSION :: "2022-11-28"
DEFAULT_USER_AGENT :: "onaz-github-sdk/1"

// client_init fills endpoint/auth defaults and stores the copied Config.
@(require_results)
client_init :: proc(c: ^Client, config: Config, allocator := context.allocator) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	cfg := config
	if len(cfg.base_url) == 0 {
		cfg.base_url = DEFAULT_API_URL
	}
	if len(cfg.upload_url) == 0 {
		cfg.upload_url = DEFAULT_UPLOAD_URL
	}
	if len(cfg.api_version) == 0 {
		cfg.api_version = API_VERSION
	}
	if len(cfg.user_agent) == 0 {
		cfg.user_agent = cfg.http_options.user_agent
		if len(cfg.user_agent) == 0 {
			cfg.user_agent = DEFAULT_USER_AGENT
		}
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	c^ = Client{config = cfg, allocator = alloc}
	if !cfg.no_connection_reuse && cfg.http_options.pool == nil {
		http.init_pool(&c.pool, {}, alloc)
		c.owns_pool = true
	}
	return .None
}

@(private, require_results)
client_pool :: proc(c: ^Client) -> ^http.Pool {
	if c == nil || c.config.no_connection_reuse { return nil }
	if c.owns_pool { return &c.pool }
	return c.config.http_options.pool
}

// client_close_idle closes every idle pooled connection and returns how many.
client_close_idle :: proc(c: ^Client) -> int { return http.pool_close_idle(client_pool(c)) }

// client_destroy closes the pool and resets the client; Config strings stay caller-owned.
client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}
	if c.owns_pool { http.pool_close(&c.pool) }
	c^ = {}
}

@(private, require_results)
map_http_error :: proc(err: http.Error) -> Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Http_Error
	}
}

@(private, require_results)
prepare_headers :: proc(
	c: ^Client,
	method: http.Method,
	body: []u8,
	content_type: string,
	auth_token: string,
	allocator: runtime.Allocator,
	std: ^[4]http.Header,
) -> (
	merged: []http.Header,
	auth_value: string,
	count: int,
	err: Error,
) {
	n := 0
	std[n] = http.Header{name = "Accept", value = "application/vnd.github+json"}
	n += 1
	token := c.config.token
	if len(auth_token) > 0 {
		token = auth_token
	}
	if len(token) > 0 {
		value, aerr := strings.concatenate([]string{"Bearer ", token}, allocator)
		if aerr != nil {
			return nil, "", 0, .Out_Of_Memory
		}
		auth_value = value
		std[n] = http.Header{name = "Authorization", value = auth_value}
		n += 1
	}
	std[n] = http.Header{name = "X-GitHub-Api-Version", value = c.config.api_version}
	n += 1
	body_method := method == .POST || method == .PUT || method == .PATCH
	if len(content_type) > 0 && (len(body) > 0 || body_method) {
		std[n] = http.Header{name = "Content-Type", value = content_type}
		n += 1
	}
	extra := c.config.http_options.headers
	if len(extra) > 0 {
		buf, aerr := make([]http.Header, n + len(extra), allocator)
		if aerr != nil {
			if len(auth_value) > 0 {
				runtime.delete(auth_value, allocator)
			}
			return nil, "", 0, .Out_Of_Memory
		}
		copy(buf[:n], std[:n])
		copy(buf[n:], extra)
		merged = buf
	}
	return merged, auth_value, n, .None
}

@(private)
transfer_api_error :: proc(info: ^Api_Error_Info, out: ^Api_Error_Info) {
	if out != nil {
		out^ = info^
		info^ = {}
	} else {
		api_error_destroy(info)
	}
}

@(private, require_results)
perform_request :: proc(
	c: ^Client,
	base: string,
	method: http.Method,
	path_or_url: string,
	body: []u8,
	content_type: string,
	auth_token: string,
	allocator: runtime.Allocator,
) -> (
	resp_body: []u8,
	status: u16,
	links: Page_Links,
	rate: Rate_Limit,
	api_err: Api_Error_Info,
	err: Error,
) {
	if c == nil || len(path_or_url) == 0 || len(base) == 0 {
		return nil, 0, {}, {}, {}, .Invalid_Argument
	}
	url_b := strings.builder_make(allocator)
	defer strings.builder_destroy(&url_b)
	if strings.has_prefix(path_or_url, "http://") || strings.has_prefix(path_or_url, "https://") {
		strings.write_string(&url_b, path_or_url)
	} else {
		base_end := len(base)
		for base_end > 0 && base[base_end - 1] == '/' {
			base_end -= 1
		}
		if base_end == 0 {
			return nil, 0, {}, {}, {}, .Invalid_Argument
		}
		strings.write_string(&url_b, base[:base_end])
		if path_or_url[0] != '/' {
			strings.write_byte(&url_b, '/')
		}
		strings.write_string(&url_b, path_or_url)
	}
	url_str := strings.to_string(url_b)
	std: [4]http.Header
	merged, auth_value, hcount, herr := prepare_headers(c, method, body, content_type, auth_token, allocator, &std)
	if herr != .None {
		return nil, 0, {}, {}, {}, herr
	}
	defer if len(auth_value) > 0 {
		runtime.delete(auth_value, allocator)
	}
	defer if merged != nil {
		runtime.delete(merged, allocator)
	}
	opts := c.config.http_options
	opts.pool = client_pool(c)
	opts.user_agent = c.config.user_agent
	if merged != nil {
		opts.headers = merged
	} else {
		opts.headers = std[:hcount]
	}
	res, herr2 := http.request(method, url_str, body, opts, allocator)
	defer http.result_destroy(&res)
	if herr2 != nil {
		return nil, 0, {}, {}, {}, map_http_error(herr2)
	}
	status = res.status
	rate = parse_rate_limit_headers(res.headers)
	c.last_rate_limit = rate
	if link_text := header_text(res.headers, "Link"); len(link_text) > 0 {
		parsed := parse_link_header(link_text)
		cloned, lerr := clone_page_links(parsed, allocator)
		if lerr != .None {
			return nil, status, {}, rate, {}, lerr
		}
		links = cloned
	}
	read_body, berr := http.body_read_all(&res, allocator)
	if berr != nil {
		page_links_destroy(&links, allocator)
		return nil, status, {}, rate, {}, map_http_error(berr)
	}
	if status < 200 || status > 299 {
		info, _ := decode_api_error(read_body, status, rate, allocator)
		if read_body != nil {
			runtime.delete(read_body, allocator)
		}
		return nil, status, links, rate, info, .Api_Error
	}
	return read_body, status, links, rate, {}, .None
}

// request_raw sends any GitHub request; path_or_url may be relative to
// base_url or absolute. links strings are owned by allocator; release them
// with page_links_destroy. api_err is populated on Api_Error.
@(require_results)
request_raw :: proc(
	c: ^Client,
	method: http.Method,
	path_or_url: string,
	body: []u8 = nil,
	content_type := "application/json",
	allocator := context.allocator,
) -> (
	resp_body: []u8,
	status: u16,
	links: Page_Links,
	rate: Rate_Limit,
	api_err: Api_Error_Info,
	err: Error,
) {
	if c == nil || len(path_or_url) == 0 {
		return nil, 0, {}, {}, {}, .Invalid_Argument
	}
	return perform_request(c, c.config.base_url, method, path_or_url, body, content_type, "", allocator)
}

// graphql_query posts a GraphQL query to /graphql. data_json and errors_json
// are owned slices of allocator; destroy api_err with api_error_destroy.
@(require_results)
graphql_query :: proc(
	c: ^Client,
	query: string,
	variables_json := "",
	allocator := context.allocator,
) -> (
	data_json: []u8,
	errors_json: []u8,
	api_err: Api_Error_Info,
	err: Error,
) {
	if c == nil || len(query) == 0 {
		return nil, nil, {}, .Invalid_Argument
	}
	req_body, berr := build_graphql_body(query, variables_json, allocator)
	if berr != .None {
		return nil, nil, {}, berr
	}
	defer runtime.delete(req_body, allocator)
	raw_resp, _, links, _, resp_api_err, rerr := perform_request(
		c, c.config.base_url, .POST, "/graphql", req_body, "application/json", "", allocator,
	)
	page_links_destroy(&links, allocator)
	if rerr != .None {
		return nil, nil, resp_api_err, rerr
	}
	defer runtime.delete(raw_resp, allocator)
	data, errors, derr := decode_graphql_response(raw_resp, allocator)
	return data, errors, {}, derr
}

// sign_app_jwt mints a short-lived RS256 GitHub App JWT: iss=app_id,
// iat=now-60, exp=now+600. now_unix 0 uses the current clock.
@(require_results)
sign_app_jwt :: proc(
	app_id: string,
	rsa_key: jwt.Rsa_Private,
	now_unix: i64,
	allocator := context.allocator,
) -> (
	string,
	Error,
) {
	if len(app_id) == 0 || rsa_key.key == nil {
		return "", .Invalid_Argument
	}
	now := now_unix
	if now == 0 {
		now = time.time_to_unix(time.now())
	}
	claims := jwt.Claims{
		iss     = app_id,
		iat     = now - 60,
		exp     = now + 600,
		has_iat = true,
		has_exp = true,
	}
	tok, jerr := jwt.sign_claims(.RS256, jwt.Key(rsa_key), claims, "", allocator)
	if jerr != .None {
		if jerr == .Out_Of_Memory {
			return "", .Out_Of_Memory
		}
		return "", .Invalid_Argument
	}
	return tok, .None
}

// create_installation_token exchanges an App JWT for an installation token.
@(require_results)
create_installation_token :: proc(
	c: ^Client,
	app_jwt: string,
	installation_id: i64,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: Installation_Token,
	err: Error,
) {
	if c == nil || len(app_jwt) == 0 || installation_id <= 0 {
		return {}, .Invalid_Argument
	}
	path_b := strings.builder_make(allocator)
	defer strings.builder_destroy(&path_b)
	strings.write_string(&path_b, "/app/installations/")
	strings.write_i64(&path_b, installation_id)
	strings.write_string(&path_b, "/access_tokens")
	body, _, links, _, api_err, rerr := perform_request(
		c, c.config.base_url, .POST, strings.to_string(path_b), nil, "", app_jwt, allocator,
	)
	page_links_destroy(&links, allocator)
	if rerr != .None {
		transfer_api_error(&api_err, error_info)
		return {}, rerr
	}
	defer runtime.delete(body, allocator)
	return decode_installation_token(body, allocator)
}
