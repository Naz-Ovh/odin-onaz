// Loopback HTTP client tests: headers, typed REST calls, uploads, GraphQL and errors.
package github

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

http_bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private="file")
run_rest_queries :: proc(t: ^testing.T, client: ^Client, alloc: runtime.Allocator) {
	user, uerr := get_authenticated_user(client)
	testing.expect_value(t, uerr, Error.None)
	testing.expect_value(t, user.login, "octocat")
	testing.expect_value(t, user.user_type, "User")
	user_destroy(&user)

	raw_body, raw_status, raw_links, raw_rate, raw_api_err, raw_err := request_raw(
		client, .GET, "/repos/octo/demo", nil, "application/json", alloc,
	)
	testing.expect_value(t, raw_err, Error.None)
	testing.expect_value(t, raw_status, u16(200))
	testing.expect(t, strings.contains(string(raw_body), `"full_name":"octo/demo"`))
	testing.expect_value(t, raw_links.next, "https://api.github.com/repos/octo/demo/issues?page=2")
	testing.expect_value(t, raw_links.prev, "https://api.github.com/repos/octo/demo/issues?page=1")
	testing.expect_value(t, raw_links.first, "https://api.github.com/repos/octo/demo/issues?page=1")
	testing.expect_value(t, raw_links.last, "https://api.github.com/repos/octo/demo/issues?page=5")
	testing.expect_value(t, raw_rate.limit, 5000)
	testing.expect_value(t, raw_rate.remaining, 4998)
	testing.expect_value(t, raw_rate.used, 2)
	testing.expect_value(t, raw_rate.reset_unix, i64(1700000123))
	testing.expect_value(t, raw_rate.retry_after_sec, i64(0))
	testing.expect_value(t, client.last_rate_limit, raw_rate)
	if raw_body != nil {
		runtime.delete(raw_body, alloc)
	}
	page_links_destroy(&raw_links, alloc)
	api_error_destroy(&raw_api_err)

	repo, rerr := get_repo(client, "octo", "demo")
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, repo.full_name, "octo/demo")
	testing.expect_value(t, repo.owner.login, "octo")
	testing.expect_value(t, repo.stargazers_count, 42)
	repo_destroy(&repo)

	issues, ierr := list_repo_issues(client, "octo", "demo", List_Issues_Params{state = "open", per_page = 2, page = 1})
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, len(issues), 1)
	if len(issues) == 1 {
		testing.expect_value(t, issues[0].title, "Bug")
		testing.expect_value(t, issues[0].labels[0].name, "bug")
	}
	issues_destroy(issues, alloc)

	issue, ci_err := create_issue(client, "octo", "demo", Create_Issue_Params{
		title = "Bug",
		body = "Details",
		labels = []string{"bug", "p1"},
		assignees = []string{"octocat"},
		milestone = 3,
	})
	testing.expect_value(t, ci_err, Error.None)
	testing.expect_value(t, issue.number, i64(7))
	issue_destroy(&issue)

	prs, perr := list_pull_requests(client, "octo", "demo", List_Pull_Requests_Params{state = "open", base = "main"})
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, len(prs), 1)
	if len(prs) == 1 {
		testing.expect_value(t, prs[0].head.ref, "feature")
		testing.expect(t, prs[0].is_draft)
	}
	pull_requests_destroy(prs, alloc)
}

@(private="file")
run_release_calls :: proc(t: ^testing.T, client: ^Client, endpoint: string, alloc: runtime.Allocator) {
	latest, lerr := get_latest_release(client, "octo", "demo")
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, latest.tag_name, "v1.0.0")
	release_destroy(&latest)

	releases, lserr := list_releases(client, "octo", "demo", List_Releases_Params{per_page = 1})
	testing.expect_value(t, lserr, Error.None)
	testing.expect_value(t, len(releases), 1)
	releases_destroy(releases, alloc)

	created, crerr := create_release(client, "octo", "demo", Create_Release_Params{
		tag_name = "v1",
		name = "One",
		body = "Notes",
		prerelease = true,
	})
	testing.expect_value(t, crerr, Error.None)
	testing.expect_value(t, created.tag_name, "v1.0.0")
	release_destroy(&created)

	asset, uerr2 := upload_release_asset(client, "octo", "demo", 7, "app one.zip", http_bytes("zip-bytes"), "application/zip")
	testing.expect_value(t, uerr2, Error.None)
	testing.expect_value(t, asset.name, "app.zip")
	testing.expect_value(t, asset.uploader.login, "octo")
	release_asset_destroy(&asset)

	upload_client: Client
	cerr2 := client_init(&upload_client, Config{
		token = "upload-token",
		base_url = "http://127.0.0.1:1",
		upload_url = endpoint,
	}, alloc)
	testing.expect_value(t, cerr2, Error.None)
	defer client_destroy(&upload_client)
	asset2, uerr3 := upload_release_asset(&upload_client, "octo", "demo", 7, "second.bin", http_bytes("bin"), "application/octet-stream")
	testing.expect_value(t, uerr3, Error.None)
	testing.expect_value(t, asset2.name, "app.zip")
	release_asset_destroy(&asset2)

	total, runs, werr := list_workflow_runs(client, "octo", "demo", List_Workflow_Runs_Params{
		branch = "main", status = "completed", event = "push", per_page = 1,
	})
	testing.expect_value(t, werr, Error.None)
	testing.expect_value(t, total, 1)
	testing.expect_value(t, len(runs), 1)
	if len(runs) == 1 {
		testing.expect_value(t, runs[0].name, "CI")
	}
	workflow_runs_destroy(runs, alloc)
}

@(private="file")
run_graphql_and_errors :: proc(t: ^testing.T, client: ^Client, alloc: runtime.Allocator) {
	data_json, errors_json, g_api_err, g_err := graphql_query(client, "query { viewer { login } }", `{"owner":"octo"}`)
	testing.expect_value(t, g_err, Error.None)
	api_error_destroy(&g_api_err)
	testing.expect_value(t, string(data_json), `{"viewer":{"login":"octocat"}}`)
	testing.expect_value(t, string(errors_json), "[]")
	runtime.delete(data_json, alloc)
	runtime.delete(errors_json, alloc)

	token, terr := create_installation_token(client, "app.jwt.token", 42)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, token.token, "ghs_install_123")
	testing.expect_value(t, token.expires_at, "2026-12-18T00:00:00Z")
	installation_token_destroy(&token)

	api_info: Api_Error_Info
	missing, merr := get_repo(client, "missing", "missing", &api_info)
	testing.expect_value(t, merr, Error.Api_Error)
	testing.expect_value(t, missing.full_name, "")
	testing.expect_value(t, api_info.status, u16(404))
	testing.expect_value(t, api_info.message, "Not Found")
	testing.expect_value(t, api_info.documentation_url, "https://docs.github.com/rest")
	testing.expect_value(t, api_info.rate_limit.limit, 60)
	testing.expect_value(t, api_info.rate_limit.remaining, 0)
	testing.expect_value(t, api_info.rate_limit.used, 60)
	testing.expect_value(t, api_info.rate_limit.reset_unix, i64(1700000999))
	testing.expect_value(t, api_info.rate_limit.retry_after_sec, i64(30))
	api_error_destroy(&api_info)

	raw_resp, raw_st, raw_lks, raw_rt, raw_ae, raw_re := request_raw(client, .GET, "/repos/missing/missing")
	testing.expect_value(t, raw_re, Error.Api_Error)
	testing.expect_value(t, raw_st, u16(404))
	testing.expect(t, raw_resp == nil)
	testing.expect_value(t, raw_ae.message, "Not Found")
	testing.expect_value(t, raw_rt.retry_after_sec, i64(30))
	page_links_destroy(&raw_lks, alloc)
	api_error_destroy(&raw_ae)
}

@(private="file")
run_client_session :: proc(t: ^testing.T, endpoint: string, alloc: runtime.Allocator) {
	client: Client
	cerr := client_init(&client, Config{token = "test-token", base_url = endpoint, upload_url = endpoint}, alloc)
	testing.expect_value(t, cerr, Error.None)
	defer client_destroy(&client)
	run_rest_queries(t, &client, alloc)
	run_release_calls(t, &client, endpoint, alloc)
	run_graphql_and_errors(t, &client, alloc)
}

@(test)
test_loopback_rest_and_graphql :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := start_test_server(t, base_alloc)
	if !ok {
		return
	}
	defer stop_test_server(t, server, th)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	run_client_session(t, endpoint, context.allocator)
	context.allocator = old
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	user_req := find_request(server, "GET", "/user")
	if testing.expect(t, user_req != nil) {
		testing.expect_value(t, field_text(user_req.auth_buf[:], user_req.auth_len), "Bearer test-token")
		testing.expect_value(t, field_text(user_req.accept_buf[:], user_req.accept_len), "application/vnd.github+json")
		testing.expect_value(t, field_text(user_req.version_buf[:], user_req.version_len), "2022-11-28")
		testing.expect_value(t, field_text(user_req.ua_buf[:], user_req.ua_len), "onaz-github-sdk/1")
	}
	issue_req := find_request(server, "POST", "/repos/octo/demo/issues")
	if testing.expect(t, issue_req != nil) {
		testing.expect_value(t, field_text(issue_req.content_type_buf[:], issue_req.content_type_len), "application/json")
		body := field_text(issue_req.body_buf[:], issue_req.body_len)
		testing.expect(t, strings.contains(body, `"title":"Bug"`))
		testing.expect(t, strings.contains(body, `"body":"Details"`))
		testing.expect(t, strings.contains(body, `"labels":["bug","p1"]`))
		testing.expect(t, strings.contains(body, `"milestone":3`))
	}
	upload_req := find_request(server, "POST", "/repos/octo/demo/releases/7/assets?name=app%20one.zip")
	if testing.expect(t, upload_req != nil) {
		testing.expect_value(t, field_text(upload_req.content_type_buf[:], upload_req.content_type_len), "application/zip")
		testing.expect_value(t, field_text(upload_req.body_buf[:], upload_req.body_len), "zip-bytes")
	}
	upload2_req := find_request(server, "POST", "/repos/octo/demo/releases/7/assets?name=second.bin")
	if testing.expect(t, upload2_req != nil) {
		testing.expect_value(t, field_text(upload2_req.auth_buf[:], upload2_req.auth_len), "Bearer upload-token")
	}
	graphql_req := find_request(server, "POST", "/graphql")
	if testing.expect(t, graphql_req != nil) {
		body := field_text(graphql_req.body_buf[:], graphql_req.body_len)
		testing.expect(t, strings.contains(body, `"query":"query { viewer { login } }"`))
		testing.expect(t, strings.contains(body, `"variables":{"owner":"octo"}`))
	}
	token_req := find_request(server, "POST", "/app/installations/42/access_tokens")
	if testing.expect(t, token_req != nil) {
		testing.expect_value(t, field_text(token_req.auth_buf[:], token_req.auth_len), "Bearer app.jwt.token")
	}
	prs_req := find_request(server, "GET", "/repos/octo/demo/pulls?state=open&base=main")
	testing.expect(t, prs_req != nil)
	release_req := find_request(server, "POST", "/repos/octo/demo/releases")
	if testing.expect(t, release_req != nil) {
		body := field_text(release_req.body_buf[:], release_req.body_len)
		testing.expect(t, strings.contains(body, `"tag_name":"v1"`))
		testing.expect(t, strings.contains(body, `"prerelease":true`))
		testing.expect(t, strings.contains(body, `"generate_release_notes":false`))
	}
	runs_req := find_request(server, "GET", "/repos/octo/demo/actions/runs?branch=main&status=completed&event=push&per_page=1")
	testing.expect(t, runs_req != nil)
}
