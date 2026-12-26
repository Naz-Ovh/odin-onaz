// Public errors, configuration, response metadata and typed GitHub models.
package github

import "base:runtime"
import "onaz:net/http"

Error :: enum u8 {
	None,
	Invalid_Argument,
	Http_Error,
	Api_Error,
	Invalid_Json,
	Invalid_Signature,
	Out_Of_Memory,
}

// Config selects the GitHub endpoints, credentials and HTTP options. Empty
// base_url/upload_url/api_version/user_agent fields use the package defaults.
Config :: struct {
	token:               string,
	base_url:            string,
	upload_url:          string,
	user_agent:          string,
	api_version:         string,
	http_options:        http.Options,
	no_connection_reuse: bool,
}

// Client owns a copied Config and optional pool; Config strings stay borrowed
// from the caller. last_rate_limit holds the headers of the most recent response.
Client :: struct {
	config:          Config,
	pool:            http.Pool, // internally locked; concurrent requests may share a Client with per-thread allocators.
	allocator:       runtime.Allocator,
	owns_pool:       bool,
	last_rate_limit: Rate_Limit,
}

// Rate_Limit holds GitHub's rate-limit response headers; absent headers are 0.
Rate_Limit :: struct {
	limit:           int,
	remaining:       int,
	used:            int,
	reset_unix:      i64,
	retry_after_sec: i64,
}

// Page_Links holds RFC 8288 rel targets; strings slice into the parsed header
// or, when returned by request_raw, are owned by its allocator.
Page_Links :: struct {
	next:  string,
	prev:  string,
	first: string,
	last:  string,
}

// Api_Error_Info is the decoded GitHub error payload. Release it with
// api_error_destroy.
Api_Error_Info :: struct {
	status:            u16,
	message:           string,
	documentation_url: string,
	rate_limit:        Rate_Limit,
	allocator:         runtime.Allocator,
}

// Installation_Token is a GitHub App installation access token response.
Installation_Token :: struct {
	token:      string,
	expires_at: string,
	allocator:  runtime.Allocator,
}

// User is a GitHub user or organization account.
User :: struct {
	id:               i64,
	node_id:          string,
	login:            string,
	avatar_url:       string,
	html_url:         string,
	url:              string,
	user_type:        string `json:"type"`,
	name:             string,
	email:            string,
	company:          string,
	blog:             string,
	location:         string,
	bio:              string,
	twitter_username: string,
	site_admin:       bool,
	created_at:       string,
	updated_at:       string,
	allocator:        runtime.Allocator,
}

// Repo is a GitHub repository.
Repo :: struct {
	id:                i64,
	node_id:           string,
	name:              string,
	full_name:         string,
	owner:             User,
	is_private:        bool `json:"private"`,
	is_fork:           bool `json:"fork"`,
	is_archived:       bool `json:"archived"`,
	is_disabled:       bool `json:"disabled"`,
	is_template:       bool,
	html_url:          string,
	description:       string,
	url:               string,
	homepage:          string,
	language:          string,
	visibility:        string,
	default_branch:    string,
	clone_url:         string,
	ssh_url:           string,
	created_at:        string,
	updated_at:        string,
	pushed_at:         string,
	forks_count:       int,
	stargazers_count:  int,
	watchers_count:    int,
	open_issues_count: int,
	subscribers_count: int,
	size:              int,
	allocator:         runtime.Allocator,
}

// Label is one issue label.
Label :: struct {
	id:         i64,
	node_id:    string,
	name:       string,
	description: string,
	color:      string,
	url:        string,
	is_default: bool `json:"default"`,
	allocator:  runtime.Allocator,
}

// Issue is a GitHub issue.
Issue :: struct {
	id:                i64,
	number:            i64,
	node_id:           string,
	title:             string,
	body:              string,
	state:             string,
	state_reason:      string,
	url:               string,
	html_url:          string,
	comments_url:      string,
	events_url:        string,
	labels_url:        string,
	repository_url:    string,
	author_association: string,
	created_at:        string,
	updated_at:        string,
	closed_at:         string,
	comments:          int,
	is_locked:         bool `json:"locked"`,
	user:              User,
	assignee:          User,
	labels:            []Label,
	allocator:         runtime.Allocator,
}

// Pull_Request_Branch is the head/base branch summary of a pull request.
Pull_Request_Branch :: struct {
	label:     string,
	ref:       string,
	sha:       string,
	user:      User,
	allocator: runtime.Allocator,
}

// Pull_Request is a GitHub pull request.
Pull_Request :: struct {
	id:                   i64,
	number:               i64,
	node_id:              string,
	title:                string,
	body:                 string,
	state:                string,
	url:                  string,
	html_url:             string,
	diff_url:             string,
	patch_url:            string,
	issue_url:            string,
	commits_url:          string,
	review_comments_url:  string,
	review_comment_url:   string,
	comments_url:         string,
	statuses_url:         string,
	merge_commit_sha:     string,
	merged_at:            string,
	created_at:           string,
	updated_at:           string,
	closed_at:            string,
	author_association:   string,
	user:                 User,
	head:                 Pull_Request_Branch,
	base:                 Pull_Request_Branch,
	is_merged:            bool `json:"merged"`,
	is_mergeable:         bool `json:"mergeable"`,
	is_draft:             bool `json:"draft"`,
	comments:             int,
	review_comments:      int,
	commits:              int,
	additions:            int,
	deletions:            int,
	changed_files:        int,
	allocator:            runtime.Allocator,
}

// Release_Asset is one uploaded release asset.
Release_Asset :: struct {
	id:                   i64,
	node_id:              string,
	name:                 string,
	label:                string,
	content_type:         string,
	state:                string,
	browser_download_url: string,
	url:                  string,
	created_at:           string,
	updated_at:           string,
	size:                 i64,
	download_count:       int,
	uploader:             User,
	allocator:            runtime.Allocator,
}

// Release is a GitHub release with its assets.
Release :: struct {
	id:               i64,
	node_id:          string,
	tag_name:         string,
	target_commitish: string,
	name:             string,
	body:             string,
	url:              string,
	html_url:         string,
	assets_url:       string,
	upload_url:       string,
	tarball_url:      string,
	zipball_url:      string,
	created_at:       string,
	published_at:     string,
	is_draft:         bool `json:"draft"`,
	is_prerelease:    bool `json:"prerelease"`,
	author:           User,
	assets:           []Release_Asset,
	allocator:        runtime.Allocator,
}

// Workflow_Run is one GitHub Actions workflow run.
Workflow_Run :: struct {
	id:                   i64,
	workflow_id:          i64,
	node_id:              string,
	name:                 string,
	head_branch:          string,
	head_sha:             string,
	path:                 string,
	display_title:        string,
	event:                string,
	status:               string,
	conclusion:           string,
	url:                  string,
	html_url:             string,
	jobs_url:             string,
	logs_url:             string,
	check_suite_url:      string,
	artifacts_url:        string,
	cancel_url:           string,
	rerun_url:            string,
	previous_attempt_url: string,
	created_at:           string,
	updated_at:           string,
	run_started_at:       string,
	run_attempt:          int,
	actor:                User,
	triggering_actor:     User,
	allocator:            runtime.Allocator,
}

@(private)
free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		runtime.delete(s, allocator)
	}
}

api_error_destroy :: proc(info: ^Api_Error_Info) {
	if info == nil { return }
	allocator := info.allocator
	free_string(info.message, allocator)
	free_string(info.documentation_url, allocator)
	info^ = Api_Error_Info{allocator = allocator}
}

installation_token_destroy :: proc(info: ^Installation_Token) {
	if info == nil { return }
	allocator := info.allocator
	free_string(info.token, allocator)
	free_string(info.expires_at, allocator)
	info^ = Installation_Token{allocator = allocator}
}

user_destroy :: proc(user: ^User) {
	if user == nil { return }
	allocator := user.allocator
	free_string(user.node_id, allocator)
	free_string(user.login, allocator)
	free_string(user.avatar_url, allocator)
	free_string(user.html_url, allocator)
	free_string(user.url, allocator)
	free_string(user.user_type, allocator)
	free_string(user.name, allocator)
	free_string(user.email, allocator)
	free_string(user.company, allocator)
	free_string(user.blog, allocator)
	free_string(user.location, allocator)
	free_string(user.bio, allocator)
	free_string(user.twitter_username, allocator)
	free_string(user.created_at, allocator)
	free_string(user.updated_at, allocator)
	user^ = User{allocator = allocator}
}

label_destroy :: proc(label: ^Label) {
	if label == nil { return }
	allocator := label.allocator
	free_string(label.node_id, allocator)
	free_string(label.name, allocator)
	free_string(label.description, allocator)
	free_string(label.color, allocator)
	free_string(label.url, allocator)
	label^ = Label{allocator = allocator}
}

issue_destroy :: proc(issue: ^Issue) {
	if issue == nil { return }
	allocator := issue.allocator
	user_destroy(&issue.user)
	user_destroy(&issue.assignee)
	if issue.labels != nil {
		for i in 0 ..< len(issue.labels) {
			label_destroy(&issue.labels[i])
		}
		runtime.delete(issue.labels, allocator)
	}
	free_string(issue.node_id, allocator)
	free_string(issue.title, allocator)
	free_string(issue.body, allocator)
	free_string(issue.state, allocator)
	free_string(issue.state_reason, allocator)
	free_string(issue.url, allocator)
	free_string(issue.html_url, allocator)
	free_string(issue.comments_url, allocator)
	free_string(issue.events_url, allocator)
	free_string(issue.labels_url, allocator)
	free_string(issue.repository_url, allocator)
	free_string(issue.author_association, allocator)
	free_string(issue.created_at, allocator)
	free_string(issue.updated_at, allocator)
	free_string(issue.closed_at, allocator)
	issue^ = Issue{allocator = allocator}
}

repo_destroy :: proc(repo: ^Repo) {
	if repo == nil { return }
	allocator := repo.allocator
	user_destroy(&repo.owner)
	free_string(repo.node_id, allocator)
	free_string(repo.name, allocator)
	free_string(repo.full_name, allocator)
	free_string(repo.html_url, allocator)
	free_string(repo.description, allocator)
	free_string(repo.url, allocator)
	free_string(repo.homepage, allocator)
	free_string(repo.language, allocator)
	free_string(repo.visibility, allocator)
	free_string(repo.default_branch, allocator)
	free_string(repo.clone_url, allocator)
	free_string(repo.ssh_url, allocator)
	free_string(repo.created_at, allocator)
	free_string(repo.updated_at, allocator)
	free_string(repo.pushed_at, allocator)
	repo^ = Repo{allocator = allocator}
}

pull_request_branch_destroy :: proc(branch: ^Pull_Request_Branch) {
	if branch == nil { return }
	allocator := branch.allocator
	user_destroy(&branch.user)
	free_string(branch.label, allocator)
	free_string(branch.ref, allocator)
	free_string(branch.sha, allocator)
	branch^ = Pull_Request_Branch{allocator = allocator}
}

pull_request_destroy :: proc(pr: ^Pull_Request) {
	if pr == nil { return }
	allocator := pr.allocator
	user_destroy(&pr.user)
	pull_request_branch_destroy(&pr.head)
	pull_request_branch_destroy(&pr.base)
	free_string(pr.node_id, allocator)
	free_string(pr.title, allocator)
	free_string(pr.body, allocator)
	free_string(pr.state, allocator)
	free_string(pr.url, allocator)
	free_string(pr.html_url, allocator)
	free_string(pr.diff_url, allocator)
	free_string(pr.patch_url, allocator)
	free_string(pr.issue_url, allocator)
	free_string(pr.commits_url, allocator)
	free_string(pr.review_comments_url, allocator)
	free_string(pr.review_comment_url, allocator)
	free_string(pr.comments_url, allocator)
	free_string(pr.statuses_url, allocator)
	free_string(pr.merge_commit_sha, allocator)
	free_string(pr.merged_at, allocator)
	free_string(pr.created_at, allocator)
	free_string(pr.updated_at, allocator)
	free_string(pr.closed_at, allocator)
	free_string(pr.author_association, allocator)
	pr^ = Pull_Request{allocator = allocator}
}

release_asset_destroy :: proc(asset: ^Release_Asset) {
	if asset == nil { return }
	allocator := asset.allocator
	user_destroy(&asset.uploader)
	free_string(asset.node_id, allocator)
	free_string(asset.name, allocator)
	free_string(asset.label, allocator)
	free_string(asset.content_type, allocator)
	free_string(asset.state, allocator)
	free_string(asset.browser_download_url, allocator)
	free_string(asset.url, allocator)
	free_string(asset.created_at, allocator)
	free_string(asset.updated_at, allocator)
	asset^ = Release_Asset{allocator = allocator}
}

release_destroy :: proc(release: ^Release) {
	if release == nil { return }
	allocator := release.allocator
	user_destroy(&release.author)
	if release.assets != nil {
		for i in 0 ..< len(release.assets) {
			release_asset_destroy(&release.assets[i])
		}
		runtime.delete(release.assets, allocator)
	}
	free_string(release.node_id, allocator)
	free_string(release.tag_name, allocator)
	free_string(release.target_commitish, allocator)
	free_string(release.name, allocator)
	free_string(release.body, allocator)
	free_string(release.url, allocator)
	free_string(release.html_url, allocator)
	free_string(release.assets_url, allocator)
	free_string(release.upload_url, allocator)
	free_string(release.tarball_url, allocator)
	free_string(release.zipball_url, allocator)
	free_string(release.created_at, allocator)
	free_string(release.published_at, allocator)
	release^ = Release{allocator = allocator}
}

workflow_run_destroy :: proc(run: ^Workflow_Run) {
	if run == nil { return }
	allocator := run.allocator
	user_destroy(&run.actor)
	user_destroy(&run.triggering_actor)
	free_string(run.node_id, allocator)
	free_string(run.name, allocator)
	free_string(run.head_branch, allocator)
	free_string(run.head_sha, allocator)
	free_string(run.path, allocator)
	free_string(run.display_title, allocator)
	free_string(run.event, allocator)
	free_string(run.status, allocator)
	free_string(run.conclusion, allocator)
	free_string(run.url, allocator)
	free_string(run.html_url, allocator)
	free_string(run.jobs_url, allocator)
	free_string(run.logs_url, allocator)
	free_string(run.check_suite_url, allocator)
	free_string(run.artifacts_url, allocator)
	free_string(run.cancel_url, allocator)
	free_string(run.rerun_url, allocator)
	free_string(run.previous_attempt_url, allocator)
	free_string(run.created_at, allocator)
	free_string(run.updated_at, allocator)
	free_string(run.run_started_at, allocator)
	run^ = Workflow_Run{allocator = allocator}
}

issues_destroy :: proc(issues: []Issue, allocator := context.allocator) {
	for i in 0 ..< len(issues) {
		issue_destroy(&issues[i])
	}
	if issues != nil {
		runtime.delete(issues, allocator)
	}
}

pull_requests_destroy :: proc(prs: []Pull_Request, allocator := context.allocator) {
	for i in 0 ..< len(prs) {
		pull_request_destroy(&prs[i])
	}
	if prs != nil {
		runtime.delete(prs, allocator)
	}
}

releases_destroy :: proc(releases: []Release, allocator := context.allocator) {
	for i in 0 ..< len(releases) {
		release_destroy(&releases[i])
	}
	if releases != nil {
		runtime.delete(releases, allocator)
	}
}

workflow_runs_destroy :: proc(runs: []Workflow_Run, allocator := context.allocator) {
	for i in 0 ..< len(runs) {
		workflow_run_destroy(&runs[i])
	}
	if runs != nil {
		runtime.delete(runs, allocator)
	}
}
