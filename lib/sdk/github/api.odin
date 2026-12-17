// Typed GitHub REST v3 endpoints: repos, issues, PRs, releases and Actions.
package github

import "base:runtime"
import "core:strings"
import "onaz:net/http"

List_Issues_Params :: struct {
	state, sort, direction: string,
	per_page, page:         int,
}

List_Pull_Requests_Params :: struct {
	state, head, base, sort, direction: string,
	per_page, page:                     int,
}

List_Releases_Params :: struct {
	per_page, page: int,
}

List_Workflow_Runs_Params :: struct {
	branch, status, event: string,
	per_page, page:        int,
}

Create_Issue_Params :: struct {
	title, body:  string,
	labels:       []string,
	assignees:    []string,
	milestone:    i64,
}

Create_Release_Params :: struct {
	tag_name, target_commitish: string,
	name, body:                 string,
	draft, prerelease:          bool,
	generate_release_notes:     bool,
}

@(private)
write_url_segment :: proc(b: ^strings.Builder, s: string) {
	hex := "0123456789ABCDEF"
	for i in 0 ..< len(s) {
		c := s[i]
		switch {
		case c >= 'A' && c <= 'Z', c >= 'a' && c <= 'z', c >= '0' && c <= '9', c == '-', c == '_', c == '.', c == '~':
			strings.write_byte(b, c)
		case:
			strings.write_byte(b, '%')
			strings.write_byte(b, hex[c >> 4])
			strings.write_byte(b, hex[c & 0x0F])
		}
	}
}

@(private)
write_repo_prefix :: proc(b: ^strings.Builder, owner, repo: string) {
	strings.write_string(b, "/repos/")
	write_url_segment(b, owner)
	strings.write_byte(b, '/')
	write_url_segment(b, repo)
}

@(private)
append_query_param :: proc(b: ^strings.Builder, first: ^bool, name, value: string) {
	if len(value) == 0 {
		return
	}
	strings.write_byte(b, '?' if first^ else '&')
	first^ = false
	strings.write_string(b, name)
	strings.write_byte(b, '=')
	write_url_segment(b, value)
}

@(private)
append_query_int :: proc(b: ^strings.Builder, first: ^bool, name: string, value: int) {
	if value <= 0 {
		return
	}
	strings.write_byte(b, '?' if first^ else '&')
	first^ = false
	strings.write_string(b, name)
	strings.write_byte(b, '=')
	strings.write_int(b, value)
}

@(private, require_results)
call_api_at :: proc(
	c: ^Client,
	base: string,
	method: http.Method,
	path_or_url: string,
	req_body: []u8,
	content_type: string,
	error_info: ^Api_Error_Info,
	allocator: runtime.Allocator,
) -> (
	resp_body: []u8,
	err: Error,
) {
	if c == nil {
		return nil, .Invalid_Argument
	}
	body, _, links, _, api_err, rerr := perform_request(
		c, base, method, path_or_url, req_body, content_type, "", allocator,
	)
	page_links_destroy(&links, allocator)
	if rerr != .None {
		transfer_api_error(&api_err, error_info)
		return nil, rerr
	}
	return body, .None
}

@(private, require_results)
call_api :: proc(
	c: ^Client,
	method: http.Method,
	path_or_url: string,
	req_body: []u8,
	content_type: string,
	error_info: ^Api_Error_Info,
	allocator: runtime.Allocator,
) -> (
	resp_body: []u8,
	err: Error,
) {
	if c == nil {
		return nil, .Invalid_Argument
	}
	return call_api_at(c, c.config.base_url, method, path_or_url, req_body, content_type, error_info, allocator)
}

// get_authenticated_user returns GET /user with the client token.
@(require_results)
get_authenticated_user :: proc(
	c: ^Client,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: User,
	err: Error,
) {
	body, berr := call_api(c, .GET, "/user", nil, "", error_info, allocator)
	if berr != .None {
		return {}, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_user(body, allocator)
}

// get_repo returns GET /repos/{owner}/{repo}.
@(require_results)
get_repo :: proc(
	c: ^Client,
	owner, repo: string,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: Repo,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 {
		return {}, .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	body, berr := call_api(c, .GET, strings.to_string(b), nil, "", error_info, allocator)
	if berr != .None {
		return {}, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_repo(body, allocator)
}

// list_repo_issues returns GET /repos/{owner}/{repo}/issues; free with issues_destroy.
@(require_results)
list_repo_issues :: proc(
	c: ^Client,
	owner, repo: string,
	params := List_Issues_Params{},
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: []Issue,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 || params.per_page < 0 || params.page < 0 {
		return nil, .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/issues")
	first := true
	append_query_param(&b, &first, "state", params.state)
	append_query_param(&b, &first, "sort", params.sort)
	append_query_param(&b, &first, "direction", params.direction)
	append_query_int(&b, &first, "per_page", params.per_page)
	append_query_int(&b, &first, "page", params.page)
	body, berr := call_api(c, .GET, strings.to_string(b), nil, "", error_info, allocator)
	if berr != .None {
		return nil, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_issues(body, allocator)
}

// create_issue posts a new issue to /repos/{owner}/{repo}/issues.
@(require_results)
create_issue :: proc(
	c: ^Client,
	owner, repo: string,
	params: Create_Issue_Params,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: Issue,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 || len(params.title) == 0 {
		return {}, .Invalid_Argument
	}
	req, rerr := build_create_issue_body(params, allocator)
	if rerr != .None {
		return {}, rerr
	}
	defer runtime.delete(req, allocator)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/issues")
	body, berr := call_api(c, .POST, strings.to_string(b), req, "application/json", error_info, allocator)
	if berr != .None {
		return {}, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_issue(body, allocator)
}

// list_pull_requests returns GET /repos/{owner}/{repo}/pulls.
@(require_results)
list_pull_requests :: proc(
	c: ^Client,
	owner, repo: string,
	params := List_Pull_Requests_Params{},
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: []Pull_Request,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 || params.per_page < 0 || params.page < 0 {
		return nil, .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/pulls")
	first := true
	append_query_param(&b, &first, "state", params.state)
	append_query_param(&b, &first, "head", params.head)
	append_query_param(&b, &first, "base", params.base)
	append_query_param(&b, &first, "sort", params.sort)
	append_query_param(&b, &first, "direction", params.direction)
	append_query_int(&b, &first, "per_page", params.per_page)
	append_query_int(&b, &first, "page", params.page)
	body, berr := call_api(c, .GET, strings.to_string(b), nil, "", error_info, allocator)
	if berr != .None {
		return nil, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_pull_requests(body, allocator)
}

// get_latest_release returns GET /repos/{owner}/{repo}/releases/latest.
@(require_results)
get_latest_release :: proc(
	c: ^Client,
	owner, repo: string,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: Release,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 {
		return {}, .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/releases/latest")
	body, berr := call_api(c, .GET, strings.to_string(b), nil, "", error_info, allocator)
	if berr != .None {
		return {}, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_release(body, allocator)
}

// list_releases returns GET /repos/{owner}/{repo}/releases.
@(require_results)
list_releases :: proc(
	c: ^Client,
	owner, repo: string,
	params := List_Releases_Params{},
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: []Release,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 || params.per_page < 0 || params.page < 0 {
		return nil, .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/releases")
	first := true
	append_query_int(&b, &first, "per_page", params.per_page)
	append_query_int(&b, &first, "page", params.page)
	body, berr := call_api(c, .GET, strings.to_string(b), nil, "", error_info, allocator)
	if berr != .None {
		return nil, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_releases(body, allocator)
}

// create_release posts a release to /repos/{owner}/{repo}/releases.
@(require_results)
create_release :: proc(
	c: ^Client,
	owner, repo: string,
	params: Create_Release_Params,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: Release,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 || len(params.tag_name) == 0 {
		return {}, .Invalid_Argument
	}
	req, rerr := build_create_release_body(params, allocator)
	if rerr != .None {
		return {}, rerr
	}
	defer runtime.delete(req, allocator)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/releases")
	body, berr := call_api(c, .POST, strings.to_string(b), req, "application/json", error_info, allocator)
	if berr != .None {
		return {}, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_release(body, allocator)
}

// upload_release_asset uploads data to the release asset endpoint on upload_url.
@(require_results)
upload_release_asset :: proc(
	c: ^Client,
	owner, repo: string,
	release_id: i64,
	asset_name: string,
	data: []u8,
	content_type := "application/octet-stream",
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	out: Release_Asset,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 || release_id <= 0 || len(asset_name) == 0 {
		return {}, .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/releases/")
	strings.write_i64(&b, release_id)
	strings.write_string(&b, "/assets?name=")
	write_url_segment(&b, asset_name)
	body, berr := call_api_at(
		c, c.config.upload_url, .POST, strings.to_string(b), data, content_type, error_info, allocator,
	)
	if berr != .None {
		return {}, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_release_asset(body, allocator)
}

// list_workflow_runs returns the total count and runs from /actions/runs.
@(require_results)
list_workflow_runs :: proc(
	c: ^Client,
	owner, repo: string,
	params := List_Workflow_Runs_Params{},
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	total_count: int,
	runs: []Workflow_Run,
	err: Error,
) {
	if c == nil || len(owner) == 0 || len(repo) == 0 || params.per_page < 0 || params.page < 0 {
		return 0, nil, .Invalid_Argument
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_repo_prefix(&b, owner, repo)
	strings.write_string(&b, "/actions/runs")
	first := true
	append_query_param(&b, &first, "branch", params.branch)
	append_query_param(&b, &first, "status", params.status)
	append_query_param(&b, &first, "event", params.event)
	append_query_int(&b, &first, "per_page", params.per_page)
	append_query_int(&b, &first, "page", params.page)
	body, berr := call_api(c, .GET, strings.to_string(b), nil, "", error_info, allocator)
	if berr != .None {
		return 0, nil, berr
	}
	defer if body != nil {
		runtime.delete(body, allocator)
	}
	return decode_workflow_runs(body, allocator)
}
