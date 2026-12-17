// Offline tests for pagination, webhook HMAC, App JWT and njson decoders.
package github

import "base:runtime"
import "core:crypto/rsa"
import "core:mem"
import "core:testing"
import "onaz:crypto/jwt"
import "onaz:net/http"

@(private="file")
as_bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(test)
test_parse_link_header :: proc(t: ^testing.T) {
	value := `<https://api.github.com/repositories/1/issues?page=2>; rel="next", ` +
		`<https://api.github.com/repositories/1/issues?page=5>; rel="last", ` +
		`<https://api.github.com/repositories/1/issues?page=1>; rel="prev"; foo="bar", ` +
		`<https://api.github.com/repositories/1/issues?page=1>; rel="first"`
	links := parse_link_header(value)
	testing.expect_value(t, links.next, "https://api.github.com/repositories/1/issues?page=2")
	testing.expect_value(t, links.prev, "https://api.github.com/repositories/1/issues?page=1")
	testing.expect_value(t, links.first, "https://api.github.com/repositories/1/issues?page=1")
	testing.expect_value(t, links.last, "https://api.github.com/repositories/1/issues?page=5")

	// Unquoted rel, case folding, multi-token rel and "previous" alias.
	other := parse_link_header(`<https://x/prev>; REL=previous, <https://x/next>; rel="Foo Next", <https://x/f>; rel=first, <https://x/l>; rel="LAST"`)
	testing.expect_value(t, other.prev, "https://x/prev")
	testing.expect_value(t, other.next, "https://x/next")
	testing.expect_value(t, other.first, "https://x/f")
	testing.expect_value(t, other.last, "https://x/l")

	// Malformed / empty inputs stay safe and zero.
	empty := parse_link_header("")
	testing.expect_value(t, empty.next, "")
	bad := parse_link_header(`junk, <>; rel="next", <https://x/ok>; rel="next" trailing, <unterminated`)
	testing.expect_value(t, bad.next, "https://x/ok")
	testing.expect_value(t, bad.last, "")

	// parse_link_header is zero-allocation.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	for _ in 0 ..< 1000 {
		got := parse_link_header(value)
		if got.next == "" {
			testing.fail(t)
		}
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
}

@(test)
test_parse_rate_limit_headers :: proc(t: ^testing.T) {
	headers := []http.Header{
		{name = "X-RateLimit-Limit", value = "5000"},
		{name = "x-ratelimit-remaining", value = "4999"},
		{name = "X-RateLimit-Used", value = "1"},
		{name = "X-RateLimit-Reset", value = "1700000123"},
		{name = "Retry-After", value = "30"},
	}
	rate := parse_rate_limit_headers(headers)
	testing.expect_value(t, rate.limit, 5000)
	testing.expect_value(t, rate.remaining, 4999)
	testing.expect_value(t, rate.used, 1)
	testing.expect_value(t, rate.reset_unix, i64(1700000123))
	testing.expect_value(t, rate.retry_after_sec, i64(30))

	bad := parse_rate_limit_headers([]http.Header{
		{name = "X-RateLimit-Limit", value = "12x"},
		{name = "X-RateLimit-Remaining", value = "-1"},
		{name = "X-RateLimit-Reset", value = "999999999999999999999999"},
		{name = "Retry-After", value = " 7 "},
	})
	testing.expect_value(t, bad.limit, 0)
	testing.expect_value(t, bad.remaining, 0)
	testing.expect_value(t, bad.reset_unix, i64(0))
	testing.expect_value(t, bad.retry_after_sec, i64(7))
	zero := parse_rate_limit_headers(nil)
	testing.expect_value(t, zero.limit, 0)
}

@(test)
test_webhook_signature :: proc(t: ^testing.T) {
	secret := as_bytes("It's a Secret to Everybody")
	payload := as_bytes("Hello, World!")
	const_sig := "sha256=757107ea0eb2509fc211221cce984b8a37570b6d7586c22c46f4379c8b043e17"
	testing.expect(t, verify_webhook_signature(secret, payload, const_sig))
	upper := "sha256=757107EA0EB2509FC211221CCE984B8A37570B6D7586C22C46F4379C8B043E17"
	testing.expect(t, verify_webhook_signature(secret, payload, upper))
	testing.expect(t, !verify_webhook_signature(as_bytes("wrong"), payload, const_sig))
	testing.expect(t, !verify_webhook_signature(secret, as_bytes("Hello, World?"), const_sig))

	// Every single-byte mutation in the digest is rejected; malformed forms too.
	sig_buf: [71]u8
	copy(sig_buf[:7], "sha256=")
	copy(sig_buf[7:], const_sig[7:])
	for i in 7 ..< len(sig_buf) {
		orig := sig_buf[i]
		sig_buf[i] = '0' if orig != '0' else '1'
		testing.expect(t, !verify_webhook_signature(secret, payload, string(sig_buf[:])))
		sig_buf[i] = orig
	}
	testing.expect(t, !verify_webhook_signature(secret, payload, ""))
	sha1_buf: [69]u8
	copy(sha1_buf[:5], "sha1=")
	copy(sha1_buf[5:], const_sig[7:])
	testing.expect(t, !verify_webhook_signature(secret, payload, string(sha1_buf[:])))
	testing.expect(t, !verify_webhook_signature(secret, payload, const_sig[:len(const_sig) - 1]))
	sig_buf[70] = 'g'
	testing.expect(t, !verify_webhook_signature(secret, payload, string(sig_buf[:])))

	// Zero allocations, including repeated verification.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	for _ in 0 ..< 1000 {
		if !verify_webhook_signature(secret, payload, const_sig) {
			testing.fail(t)
		}
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
}

@(test)
test_sign_app_jwt :: proc(t: ^testing.T) {
	priv: rsa.Private_Key
	testing.expect(t, rsa.private_key_set_insecure_test(&priv))
	pub: rsa.Public_Key
	rsa.public_key_set_priv(&pub, &priv)
	rsa_key := jwt.Rsa_Private{key = &priv}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old

	tok, err := sign_app_jwt("12345", rsa_key, 1700000000)
	testing.expect_value(t, err, Error.None)
	opts := jwt.DEFAULT_VERIFY_OPTIONS
	opts.now_unix = 1700000000
	opts.issuer = "12345"
	opts.require_exp = true
	vt, verr := jwt.verify(tok, .RS256, jwt.Key(jwt.Rsa_Public{key = &pub}), opts)
	testing.expect_value(t, verr, jwt.Error.None)
	testing.expect_value(t, vt.header.alg, jwt.Algorithm.RS256)
	testing.expect_value(t, vt.claims.iss, "12345")
	testing.expect_value(t, vt.claims.iat, i64(1699999940))
	testing.expect_value(t, vt.claims.exp, i64(1700000600))
	testing.expect(t, vt.claims.has_iat && vt.claims.has_exp)
	jwt.verified_token_destroy(&vt)
	delete(tok)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)

	empty_tok, eerr := sign_app_jwt("", rsa_key, 1700000000)
	testing.expect_value(t, eerr, Error.Invalid_Argument)
	testing.expect_value(t, empty_tok, "")
	nil_tok, nerr := sign_app_jwt("12345", jwt.Rsa_Private{}, 1700000000)
	testing.expect_value(t, nerr, Error.Invalid_Argument)
	testing.expect_value(t, nil_tok, "")
}

REPO_JSON :: `{"id":1296269,"node_id":"R_1","name":"demo","full_name":"octo/demo","private":false,` +
	`"owner":{"id":1,"login":"octo","type":"Organization","site_admin":false},` +
	`"fork":false,"archived":true,"disabled":false,"is_template":false,` +
	`"html_url":"https://github.com/octo/demo","description":"Demo repo",` +
	`"url":"https://api.github.com/repos/octo/demo","homepage":null,"language":"Odin",` +
	`"visibility":"public","default_branch":"main","clone_url":"https://github.com/octo/demo.git",` +
	`"ssh_url":"git@github.com:octo/demo.git","created_at":"2020-01-01T00:00:00Z",` +
	`"updated_at":"2020-01-02T00:00:00Z","pushed_at":"2020-01-03T00:00:00Z",` +
	`"forks_count":3,"stargazers_count":42,"watchers_count":42,"open_issues_count":5,` +
	`"subscribers_count":2,"size":100}`

ISSUE_JSON :: `{"id":10,"number":7,"node_id":"I_7","title":"Bug","body":"Details","state":"open",` +
	`"state_reason":null,"url":"https://api.github.com/repos/octo/demo/issues/7",` +
	`"html_url":"https://github.com/octo/demo/issues/7","comments_url":"https://x/c",` +
	`"events_url":"https://x/e","labels_url":"https://x/l","repository_url":"https://x/r",` +
	`"author_association":"MEMBER","created_at":"2020-01-01T00:00:00Z",` +
	`"updated_at":"2020-01-02T00:00:00Z","closed_at":null,"comments":2,"locked":false,` +
	`"user":{"id":1,"login":"octo","type":"User"},"assignee":null,` +
	`"labels":[{"id":5,"node_id":"L_5","name":"bug","color":"ff0000","description":null,"default":true,"url":"https://x/label"}]}`

PR_JSON :: `{"id":20,"number":8,"node_id":"PR_8","title":"Feature","body":"Body","state":"open",` +
	`"url":"https://x/pr","html_url":"https://x/html","diff_url":"https://x/diff",` +
	`"patch_url":"https://x/patch","issue_url":"https://x/i","commits_url":"https://x/c",` +
	`"review_comments_url":"https://x/rc","review_comment_url":"https://x/rco",` +
	`"comments_url":"https://x/cm","statuses_url":"https://x/st","merge_commit_sha":null,` +
	`"merged_at":null,"created_at":"2020-01-01T00:00:00Z","updated_at":"2020-01-02T00:00:00Z",` +
	`"closed_at":null,"author_association":"CONTRIBUTOR","user":{"id":2,"login":"dev","type":"User"},` +
	`"head":{"label":"dev:feature","ref":"feature","sha":"abc","user":{"id":2,"login":"dev"}},` +
	`"base":{"label":"octo:main","ref":"main","sha":"def","user":{"id":1,"login":"octo"}},` +
	`"merged":false,"mergeable":true,"draft":true,"comments":1,"review_comments":2,` +
	`"commits":3,"additions":4,"deletions":1,"changed_files":2}`

RELEASE_JSON :: `{"id":30,"node_id":"RE_30","tag_name":"v1.0.0","target_commitish":"main",` +
	`"name":"One","body":"Notes","url":"https://x/rel","html_url":"https://x/relh",` +
	`"assets_url":"https://x/a","upload_url":"https://uploads.github.com/x/a{?name,label}",` +
	`"tarball_url":"https://x/t","zipball_url":"https://x/z","created_at":"2020-01-01T00:00:00Z",` +
	`"published_at":"2020-01-02T00:00:00Z","draft":false,"prerelease":true,` +
	`"author":{"id":1,"login":"octo","type":"User"},"assets":[{"id":31,"node_id":"RA_31",` +
	`"name":"app.zip","label":null,"content_type":"application/zip","state":"uploaded",` +
	`"browser_download_url":"https://x/b","url":"https://x/asset","created_at":"2020-01-01T00:00:00Z",` +
	`"updated_at":"2020-01-02T00:00:00Z","size":123,"download_count":4,"uploader":{"id":1,"login":"octo"}}]}`

WORKFLOW_JSON :: `{"total_count":1,"workflow_runs":[{"id":40,"workflow_id":41,"node_id":"W_40",` +
	`"name":"CI","head_branch":"main","head_sha":"abc","path":".github/workflows/ci.yml",` +
	`"display_title":"Build","event":"push","status":"completed","conclusion":"success",` +
	`"url":"https://x/w","html_url":"https://x/wh","jobs_url":"https://x/j","logs_url":"https://x/l",` +
	`"check_suite_url":"https://x/cs","artifacts_url":"https://x/ar","cancel_url":"https://x/ca",` +
	`"rerun_url":"https://x/re","previous_attempt_url":null,"created_at":"2020-01-01T00:00:00Z",` +
	`"updated_at":"2020-01-02T00:00:00Z","run_started_at":"2020-01-01T00:00:01Z","run_attempt":1,` +
	`"actor":{"id":1,"login":"octo"},"triggering_actor":{"id":1,"login":"octo"}}]}`

@(test)
test_json_decoders :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	alloc := context.allocator

	repo, rerr := decode_repo(as_bytes(REPO_JSON), alloc)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, repo.full_name, "octo/demo")
	testing.expect_value(t, repo.owner.login, "octo")
	testing.expect_value(t, repo.owner.user_type, "Organization")
	testing.expect(t, repo.is_archived && !repo.is_private && !repo.is_fork)
	testing.expect_value(t, repo.stargazers_count, 42)
	testing.expect_value(t, repo.default_branch, "main")
	repo_destroy(&repo)

	issue, ierr := decode_issue(as_bytes(ISSUE_JSON), alloc)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, issue.number, i64(7))
	testing.expect_value(t, issue.user.login, "octo")
	testing.expect_value(t, len(issue.labels), 1)
	if len(issue.labels) == 1 {
		testing.expect_value(t, issue.labels[0].name, "bug")
		testing.expect(t, issue.labels[0].is_default)
	}
	testing.expect_value(t, issue.assignee.login, "")
	issue_destroy(&issue)

	pr, perr := decode_pull_request(as_bytes(PR_JSON), alloc)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, pr.number, i64(8))
	testing.expect_value(t, pr.head.ref, "feature")
	testing.expect_value(t, pr.base.user.login, "octo")
	testing.expect(t, pr.is_draft && pr.is_mergeable && !pr.is_merged)
	testing.expect_value(t, pr.changed_files, 2)
	pull_request_destroy(&pr)

	release, lerr := decode_release(as_bytes(RELEASE_JSON), alloc)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, release.tag_name, "v1.0.0")
	testing.expect_value(t, release.author.login, "octo")
	testing.expect_value(t, len(release.assets), 1)
	if len(release.assets) == 1 {
		testing.expect_value(t, release.assets[0].name, "app.zip")
		testing.expect_value(t, release.assets[0].uploader.login, "octo")
		testing.expect_value(t, release.assets[0].size, i64(123))
	}
	testing.expect(t, release.is_prerelease && !release.is_draft)
	release_destroy(&release)

	total, runs, werr := decode_workflow_runs(as_bytes(WORKFLOW_JSON), alloc)
	testing.expect_value(t, werr, Error.None)
	testing.expect_value(t, total, 1)
	testing.expect_value(t, len(runs), 1)
	if len(runs) == 1 {
		testing.expect_value(t, runs[0].name, "CI")
		testing.expect_value(t, runs[0].conclusion, "success")
		testing.expect_value(t, runs[0].actor.login, "octo")
	}
	workflow_runs_destroy(runs, alloc)

	issues, ies_err := decode_issues(as_bytes("[" + ISSUE_JSON + "]"), alloc)
	testing.expect_value(t, ies_err, Error.None)
	testing.expect_value(t, len(issues), 1)
	issues_destroy(issues, alloc)

	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_json_errors_and_graphql :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	alloc := context.allocator

	// Malformed / wrongly typed input fails cleanly without leaking partial strings.
	bad_repo, berr := decode_repo(as_bytes(`{"name":"partial","id":"not-a-number"}`), alloc)
	testing.expect_value(t, berr, Error.Invalid_Json)
	testing.expect_value(t, bad_repo.name, "")
	bad_issue, bad_issue_err := decode_issue(as_bytes(`{"title":"t","labels":[{"name":"x"},`), alloc)
	testing.expect_value(t, bad_issue_err, Error.Invalid_Json)
	testing.expect_value(t, bad_issue.title, "")
	bad_pr, bad_pr_err := decode_pull_request(as_bytes(`not json`), alloc)
	testing.expect_value(t, bad_pr_err, Error.Invalid_Json)
	testing.expect_value(t, bad_pr.title, "")

	// Api error payload decoding.
	info, ok := decode_api_error(as_bytes(`{"message":"Not Found","documentation_url":"https://docs.github.com/rest","errors":[]}`), 404, Rate_Limit{limit = 5000}, alloc)
	testing.expect(t, ok)
	testing.expect_value(t, info.status, u16(404))
	testing.expect_value(t, info.message, "Not Found")
	testing.expect_value(t, info.documentation_url, "https://docs.github.com/rest")
	testing.expect_value(t, info.rate_limit.limit, 5000)
	api_error_destroy(&info)
	bad_info, bad_ok := decode_api_error(as_bytes(`<html>bad</html>`), 502, Rate_Limit{remaining = 1}, alloc)
	testing.expect(t, !bad_ok)
	testing.expect_value(t, bad_info.status, u16(502))
	testing.expect_value(t, bad_info.message, "")
	testing.expect_value(t, bad_info.rate_limit.remaining, 1)
	api_error_destroy(&bad_info)

	// GraphQL envelope splitting.
	data_json, errors_json, gerr := decode_graphql_response(
		as_bytes(`{"data":{"viewer":{"login":"octocat"}},"errors":[]}`), alloc,
	)
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, string(data_json), `{"viewer":{"login":"octocat"}}`)
	testing.expect_value(t, string(errors_json), "[]")
	runtime.delete(data_json, alloc)
	runtime.delete(errors_json, alloc)
	bad_data, bad_errors, bgerr := decode_graphql_response(as_bytes(`{"data":`), alloc)
	testing.expect_value(t, bgerr, Error.Invalid_Json)
	testing.expect(t, bad_data == nil && bad_errors == nil)

	// Owned Page_Links clone/destroy.
	owned, clerr := clone_page_links(parse_link_header(`<https://x/2>; rel="next"`), alloc)
	testing.expect_value(t, clerr, Error.None)
	testing.expect_value(t, owned.next, "https://x/2")
	page_links_destroy(&owned, alloc)
	testing.expect_value(t, owned.next, "")

	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_json_builders_escape :: proc(t: ^testing.T) {
	alloc := context.allocator
	req, err := build_create_issue_body(Create_Issue_Params{
		title = "a\"b\n",
		body = "line\tone",
		labels = []string{"bug", "p1"},
		assignees = []string{"octo"},
		milestone = 3,
	}, alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(req), `{"title":"a\"b\n","body":"line\tone","labels":["bug","p1"],"assignees":["octo"],"milestone":3}`)
	runtime.delete(req, alloc)
	rel, rerr := build_create_release_body(Create_Release_Params{
		tag_name = "v1",
		name = "One",
		body = "Notes",
		prerelease = true,
	}, alloc)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, string(rel), `{"tag_name":"v1","name":"One","body":"Notes","draft":false,"prerelease":true,"generate_release_notes":false}`)
	runtime.delete(rel, alloc)
	gql, gerr := build_graphql_body(`query { viewer { login } }`, `{"a":1}`, alloc)
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, string(gql), `{"query":"query { viewer { login } }","variables":{"a":1}}`)
	runtime.delete(gql, alloc)
}
