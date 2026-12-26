# onaz:sdk/github

A lean, pure-Odin GitHub REST v3 and GraphQL SDK built on `onaz:net/http`,
`onaz:encoding/njson`, and `onaz:crypto/jwt`. It covers the high-value core:
users, repositories, issues, pull requests, releases and asset uploads,
Actions workflow runs, GraphQL, RFC 8288 `Link` pagination, rate-limit
tracking, GitHub App RS256 JWTs and installation tokens, constant-time
webhook HMAC-SHA256 verification, and a raw `request` escape hatch.

Import it as `import "onaz:sdk/github"` with `-collection:onaz=lib`.

## Quick start

```odin
import github "onaz:sdk/github"

client: github.Client
if err := github.client_init(&client, github.Config{token = token}); err != .None {
	return err
}
defer github.client_destroy(&client)

api_err: github.Api_Error_Info
repo, err := github.get_repo(&client, "octo", "demo", &api_err)
defer github.api_error_destroy(&api_err)
if err != .None {
	// err == .Api_Error: inspect api_err.message / api_err.status / api_err.rate_limit
	return err
}
defer github.repo_destroy(&repo)
```

`config` defaults empty `base_url`, `upload_url`, `api_version` and `user_agent`
fields to `DEFAULT_API_URL` (`https://api.github.com`), `DEFAULT_UPLOAD_URL`
(`https://uploads.github.com`), `API_VERSION` (`2022-11-28`) and
`"onaz-github-sdk/1"`. An empty `token` omits the `Authorization` header, which
is useful for unauthenticated public endpoints. Every request sends
`Accept: application/vnd.github+json` and `X-GitHub-Api-Version`, plus
`Authorization: Bearer <token>` when a token is configured. `config.http_options`
is passed through to `onaz:net/http`; extra `headers` there are merged after the
standard GitHub headers. Tokens are never included in error values or messages.
By default the client owns one `http.Pool` and reuses keep-alive connections
across requests; set `Config.no_connection_reuse = true` to dial fresh per
request. `client_destroy` closes every idle pooled connection and frees the
pool. Idle expiry is lazy (checked at the next use); when the app goes to the
background, close every idle socket at once:

```odin
closed := github.client_close_idle(&client) // returns how many idle connections were closed
```

Connections in use are left alone, and `client_close_idle` is safe on nil or
with `no_connection_reuse`. Release asset uploads fully read their response
before the connection returns to the pool.

## Typed REST calls

Every typed call returns the decoded model or slice and `Error`, with an
optional trailing `error_info: ^Api_Error_Info = nil` and
`allocator := context.allocator`. Strings and slices are owned by the supplied
allocator and must be released with the matching destroy helper.

```odin
user, err := github.get_authenticated_user(&client)

repo, err := github.get_repo(&client, owner, repo_name)
issues, err := github.list_repo_issues(&client, owner, repo_name, github.List_Issues_Params{
	state = "open", per_page = 30, page = 1,
})
defer github.issues_destroy(issues, context.allocator)

issue, err := github.create_issue(&client, owner, repo_name, github.Create_Issue_Params{
	title = "Bug", body = "Details", labels = []string{"bug"},
})
defer github.issue_destroy(&issue)

prs, err := github.list_pull_requests(&client, owner, repo_name, github.List_Pull_Requests_Params{
	state = "open", base = "main",
})
defer github.pull_requests_destroy(prs, context.allocator)

latest, err := github.get_latest_release(&client, owner, repo_name)
releases, err := github.list_releases(&client, owner, repo_name, github.List_Releases_Params{per_page = 10})
created, err := github.create_release(&client, owner, repo_name, github.Create_Release_Params{
	tag_name = "v1.0.0", name = "v1.0.0", body = "Notes", prerelease = true,
})
asset, err := github.upload_release_asset(&client, owner, repo_name, created.id, "app.zip", data, "application/zip")

total, runs, err := github.list_workflow_runs(&client, owner, repo_name, github.List_Workflow_Runs_Params{
	branch = "main", status = "completed", per_page = 20,
})
defer github.workflow_runs_destroy(runs, context.allocator)
```

`upload_release_asset` posts to `config.upload_url` with the asset name
percent-encoded in the `name` query parameter. `create_issue`, `create_release`
and `upload_release_asset` build their request bodies directly; no reflection
marshaling is used for requests.

## Raw requests, pagination and rate limits

`request_raw` is the escape hatch for any endpoint:

```odin
body, status, links, rate, api_err, err := github.request_raw(
	&client, .GET, "/repos/octo/demo/issues?state=all",
)
defer github.page_links_destroy(&links, context.allocator)
defer github.api_error_destroy(&api_err)
if body != nil {
	defer delete(body, context.allocator)
}
```

`path_or_url` may be relative to `config.base_url` or an absolute `http(s)://`
URL. A non-2xx response returns `.Api_Error` with `status`, parsed
`Api_Error_Info` (message, documentation URL, status, rate limit) and any
`Link` targets. On success `api_err` is zero. `request_raw` always parses the
RFC 8288 `Link` header and `X-RateLimit-Limit`, `X-RateLimit-Remaining`,
`X-RateLimit-Reset`, `X-RateLimit-Used`, and `Retry-After` headers. The parsed
rate is also stored in `client.last_rate_limit` on every typed call.

`parse_link_header(header_value)` itself is zero-allocation and returns
borrowed slices into `header_value`; `request_raw` clones those slices with the
allocator so they outlive the HTTP response, and `page_links_destroy` frees
them. `parse_rate_limit_headers(headers)` parses headers directly.

## GraphQL

```odin
data_json, errors_json, api_err, err := github.graphql_query(
	&client,
	`query($owner: String!) { repository(owner: $owner, name: "demo") { name } }`,
	`{"owner":"octo"}`,
)
defer github.api_error_destroy(&api_err)
defer if data_json != nil { delete(data_json, context.allocator) }
defer if errors_json != nil { delete(errors_json, context.allocator) }
```

`graphql_query` posts to `${base_url}/graphql`. On HTTP 2xx it returns the raw
`data` and `errors` JSON values as owned slices (absent fields stay `nil`);
GraphQL-level `errors` are reported through `errors_json`, not as an SDK error.
Non-2xx responses return `.Api_Error` with `api_err` populated.

## GitHub App JWT and installation tokens

```odin
tok, err := github.sign_app_jwt("12345", jwt.Rsa_Private{key = &private_key}, 0)
// iss = app_id, iat = now - 60, exp = now + 600, alg = RS256
defer delete(tok, context.allocator)

install, err := github.create_installation_token(&client, tok, 42)
defer github.installation_token_destroy(&install)
```

`sign_app_jwt` mints a short-lived RS256 JWT with `onaz:crypto/jwt`; a
`now_unix` of 0 uses the current wall clock. `create_installation_token` posts
`POST /app/installations/{installation_id}/access_tokens` authenticated with
the supplied App JWT instead of `config.token`.

## Webhook verification

```odin
ok := github.verify_webhook_signature(secret, payload, sig_header)
```

The verifier checks `X-Hub-Signature-256` (`sha256=<64 hex digits>`), computes
HMAC-SHA256 over `payload` with `secret`, and compares the digest with
`crypto.compare_constant_time`. It performs zero heap allocations and rejects
wrong prefixes, lengths, non-hex characters and any digest mutation.

## JSON decoding

All REST models, list payloads, `Api_Error_Info`, and GraphQL envelope
splitting use `onaz:encoding/njson` without a JSON DOM. The low-level decoders
(`decode_user`, `decode_repo`, `decode_issue`, `decode_pull_request`,
`decode_release_asset`, `decode_release`, `decode_workflow_run`,
`decode_issues`, `decode_pull_requests`, `decode_releases`,
`decode_workflow_runs`, `decode_api_error`, `decode_graphql_response`) are
public for callers that already own a response body.

## Errors and ownership

`Error` is a small enum: `None`, `Invalid_Argument`, `Http_Error`, `Api_Error`,
`Invalid_Json`, `Invalid_Signature`, `Out_Of_Memory`. Transport failures map to
`.Http_Error`; allocator failures map to `.Out_Of_Memory`; malformed JSON maps
to `.Invalid_Json`; non-2xx GitHub responses map to `.Api_Error`.

- `Api_Error_Info` owns `message` and `documentation_url`; release with
  `api_error_destroy` (safe on a zero value and on `nil`).
- Model destroy helpers (`user_destroy`, `repo_destroy`, `label_destroy`,
  `issue_destroy`, `pull_request_branch_destroy`, `pull_request_destroy`,
  `release_asset_destroy`, `release_destroy`, `workflow_run_destroy`) free all
  owned strings and nested slices; list destroy helpers (`issues_destroy`,
  `pull_requests_destroy`, `releases_destroy`, `workflow_runs_destroy`) free
  every element and the slice.
- `request_raw` owns `links` targets and the response `resp_body`;
  `page_links_destroy` and `delete(resp_body, allocator)` release them.
- `graphql_query` owns `data_json` and `errors_json`; delete them with the same
  allocator.
- `client_destroy` closes the pool and resets the copied config; `Config`
  strings stay borrower-owned.

## Files

- `types.odin` — constants, errors, config, rate/link/API-error metadata,
  client struct, typed models and destroy helpers.
- `pagination.odin` — zero-allocation RFC 8288 `Link` parser, rate-limit header
  parser, owned link clone/destroy.
- `webhook.odin` — constant-time zero-allocation HMAC-SHA256 webhook verifier.
- `codec.odin` — zero-DOM `njson` model/error/GraphQL decoders and JSON
  request-body builders.
- `client.odin` — client lifecycle, shared request envelope, headers, raw
  request, GraphQL, App JWT, and installation token.
- `api.odin` — typed REST endpoints and query/params types.
- `github_test.odin` — offline tests for pagination, rate headers, webhook
  HMAC, App JWT, decoders, builders and zero-leak tracking.
- `github_http_test.odin`, `github_test_server_test.odin` — loopback HTTP
  server tests for headers, typed calls, uploads, GraphQL, pagination/rate
  extraction and API errors.
- `README.md` — this document.

## Tests

All tests need no internet and run under the memory gate:

```sh
odin test lib/sdk/github -collection:onaz=lib \
	-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param \
	-vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do \
	-warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

The package checks on `linux_amd64`, `windows_amd64` and `darwin_arm64` with
`odin check lib/sdk/github -collection:onaz=lib -no-entry-point`.
