// Zero-DOM njson decoding for GitHub REST/GraphQL payloads and JSON builders.
package github

import "base:runtime"
import "core:strings"
import "onaz:encoding/njson"

@(private, require_results)
map_unmarshal_error :: proc(err: njson.Unmarshal_Error) -> Error {
	if err.kind == .Out_Of_Memory {
		return .Out_Of_Memory
	}
	return .Invalid_Json
}

@(private)
fix_user_alloc :: proc(user: ^User, allocator: runtime.Allocator) {
	user.allocator = allocator
}

@(private)
fix_repo_alloc :: proc(repo: ^Repo, allocator: runtime.Allocator) {
	repo.allocator = allocator
	fix_user_alloc(&repo.owner, allocator)
}

@(private)
fix_label_alloc :: proc(label: ^Label, allocator: runtime.Allocator) {
	label.allocator = allocator
}

@(private)
fix_issue_alloc :: proc(issue: ^Issue, allocator: runtime.Allocator) {
	issue.allocator = allocator
	fix_user_alloc(&issue.user, allocator)
	fix_user_alloc(&issue.assignee, allocator)
	for i in 0 ..< len(issue.labels) {
		fix_label_alloc(&issue.labels[i], allocator)
	}
}

@(private)
fix_pr_branch_alloc :: proc(branch: ^Pull_Request_Branch, allocator: runtime.Allocator) {
	branch.allocator = allocator
	fix_user_alloc(&branch.user, allocator)
}

@(private)
fix_pr_alloc :: proc(pr: ^Pull_Request, allocator: runtime.Allocator) {
	pr.allocator = allocator
	fix_user_alloc(&pr.user, allocator)
	fix_pr_branch_alloc(&pr.head, allocator)
	fix_pr_branch_alloc(&pr.base, allocator)
}

@(private)
fix_asset_alloc :: proc(asset: ^Release_Asset, allocator: runtime.Allocator) {
	asset.allocator = allocator
	fix_user_alloc(&asset.uploader, allocator)
}

@(private)
fix_release_alloc :: proc(release: ^Release, allocator: runtime.Allocator) {
	release.allocator = allocator
	fix_user_alloc(&release.author, allocator)
	for i in 0 ..< len(release.assets) {
		fix_asset_alloc(&release.assets[i], allocator)
	}
}

@(private)
fix_workflow_run_alloc :: proc(run: ^Workflow_Run, allocator: runtime.Allocator) {
	run.allocator = allocator
	fix_user_alloc(&run.actor, allocator)
	fix_user_alloc(&run.triggering_actor, allocator)
}

@(require_results)
decode_user :: proc(data: []u8, allocator := context.allocator) -> (out: User, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		user_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	return out, .None
}

@(require_results)
decode_repo :: proc(data: []u8, allocator := context.allocator) -> (out: Repo, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_repo_alloc(&out, allocator)
		repo_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	fix_repo_alloc(&out, allocator)
	return out, .None
}

@(require_results)
decode_issue :: proc(data: []u8, allocator := context.allocator) -> (out: Issue, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_issue_alloc(&out, allocator)
		issue_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	fix_issue_alloc(&out, allocator)
	return out, .None
}

@(require_results)
decode_pull_request :: proc(data: []u8, allocator := context.allocator) -> (out: Pull_Request, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_pr_alloc(&out, allocator)
		pull_request_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	fix_pr_alloc(&out, allocator)
	return out, .None
}

@(require_results)
decode_release_asset :: proc(data: []u8, allocator := context.allocator) -> (out: Release_Asset, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_asset_alloc(&out, allocator)
		release_asset_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	fix_asset_alloc(&out, allocator)
	return out, .None
}

@(require_results)
decode_release :: proc(data: []u8, allocator := context.allocator) -> (out: Release, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_release_alloc(&out, allocator)
		release_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	fix_release_alloc(&out, allocator)
	return out, .None
}

@(require_results)
decode_workflow_run :: proc(data: []u8, allocator := context.allocator) -> (out: Workflow_Run, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_workflow_run_alloc(&out, allocator)
		workflow_run_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	fix_workflow_run_alloc(&out, allocator)
	return out, .None
}

@(private)
fix_issues_alloc :: proc(items: []Issue, allocator: runtime.Allocator) {
	for i in 0 ..< len(items) {
		fix_issue_alloc(&items[i], allocator)
	}
}

@(require_results)
decode_issues :: proc(data: []u8, allocator := context.allocator) -> (out: []Issue, err: Error) {
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_issues_alloc(out, allocator)
		issues_destroy(out, allocator)
		return nil, map_unmarshal_error(uerr)
	}
	fix_issues_alloc(out, allocator)
	return out, .None
}

@(private)
fix_prs_alloc :: proc(items: []Pull_Request, allocator: runtime.Allocator) {
	for i in 0 ..< len(items) {
		fix_pr_alloc(&items[i], allocator)
	}
}

@(require_results)
decode_pull_requests :: proc(data: []u8, allocator := context.allocator) -> (out: []Pull_Request, err: Error) {
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_prs_alloc(out, allocator)
		pull_requests_destroy(out, allocator)
		return nil, map_unmarshal_error(uerr)
	}
	fix_prs_alloc(out, allocator)
	return out, .None
}

@(private)
fix_releases_alloc :: proc(items: []Release, allocator: runtime.Allocator) {
	for i in 0 ..< len(items) {
		fix_release_alloc(&items[i], allocator)
	}
}

@(require_results)
decode_releases :: proc(data: []u8, allocator := context.allocator) -> (out: []Release, err: Error) {
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_releases_alloc(out, allocator)
		releases_destroy(out, allocator)
		return nil, map_unmarshal_error(uerr)
	}
	fix_releases_alloc(out, allocator)
	return out, .None
}

@(private)
Workflow_Runs_Envelope :: struct {
	total_count:   int,
	workflow_runs: []Workflow_Run,
}

@(private)
fix_workflow_runs_alloc :: proc(items: []Workflow_Run, allocator: runtime.Allocator) {
	for i in 0 ..< len(items) {
		fix_workflow_run_alloc(&items[i], allocator)
	}
}

@(require_results)
decode_workflow_runs :: proc(data: []u8, allocator := context.allocator) -> (total_count: int, runs: []Workflow_Run, err: Error) {
	env: Workflow_Runs_Envelope
	uerr := njson.unmarshal(data, &env, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		fix_workflow_runs_alloc(env.workflow_runs, allocator)
		workflow_runs_destroy(env.workflow_runs, allocator)
		return 0, nil, map_unmarshal_error(uerr)
	}
	fix_workflow_runs_alloc(env.workflow_runs, allocator)
	return env.total_count, env.workflow_runs, .None
}

@(require_results)
decode_installation_token :: proc(data: []u8, allocator := context.allocator) -> (out: Installation_Token, err: Error) {
	out.allocator = allocator
	uerr := njson.unmarshal(data, &out, njson.UNMARSHAL_DEFAULT, allocator)
	if uerr.kind != .None {
		installation_token_destroy(&out)
		return {}, map_unmarshal_error(uerr)
	}
	return out, .None
}

// decode_api_error extracts message and documentation_url from a GitHub error
// body; ok is false when the body is not a JSON object but status/rate remain.
@(require_results)
decode_api_error :: proc(
	data: []u8,
	status: u16,
	rate_limit: Rate_Limit,
	allocator := context.allocator,
) -> (
	info: Api_Error_Info,
	ok: bool,
) {
	info = Api_Error_Info{status = status, rate_limit = rate_limit, allocator = allocator}
	if len(data) == 0 {
		return info, false
	}
	c := njson.cursor_init(data)
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	if njson.cursor_enter_object(&c).code != .None {
		return info, false
	}
	first := true
	closed := false
	failed := false
	for {
		key, has_more, kerr := njson.cursor_next_field(&c, &first, &scratch)
		if kerr.code != .None {
			failed = true
			break
		}
		if !has_more {
			closed = true
			break
		}
		if key == "message" || key == "documentation_url" {
			s, _, serr := njson.cursor_read_string(&c, &scratch)
			if serr.code != .None {
				failed = true
				break
			}
			cloned, cerr := clone_string(s, allocator)
			if cerr != .None {
				failed = true
				break
			}
			if key == "message" {
				free_string(info.message, allocator)
				info.message = cloned
			} else {
				free_string(info.documentation_url, allocator)
				info.documentation_url = cloned
			}
		} else if njson.cursor_skip(&c).code != .None {
			failed = true
			break
		}
	}
	if !failed && closed {
		if njson.cursor_finish_trailing(&c).code != .None {
			failed = true
		}
	}
	if failed {
		free_string(info.message, allocator)
		free_string(info.documentation_url, allocator)
		info.message = ""
		info.documentation_url = ""
		return info, false
	}
	return info, true
}

// decode_graphql_response splits the GraphQL envelope's raw data and errors
// JSON into owned slices; absent fields stay nil.
@(require_results)
decode_graphql_response :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	data_json: []u8,
	errors_json: []u8,
	err: Error,
) {
	c := njson.cursor_init(data)
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	if njson.cursor_enter_object(&c).code != .None {
		return nil, nil, .Invalid_Json
	}
	first := true
	closed := false
	bad := false
	oom := false
	for {
		key, has_more, kerr := njson.cursor_next_field(&c, &first, &scratch)
		if kerr.code != .None {
			bad = true
			break
		}
		if !has_more {
			closed = true
			break
		}
		if key == "data" || key == "errors" {
			raw, rerr := njson.cursor_read_raw(&c)
			if rerr.code != .None {
				bad = true
				break
			}
			buf, aerr := make([]u8, len(raw), allocator)
			if aerr != nil {
				oom = true
				break
			}
			copy(buf, raw)
			if key == "data" {
				if data_json != nil {
					runtime.delete(data_json, allocator)
				}
				data_json = buf
			} else {
				if errors_json != nil {
					runtime.delete(errors_json, allocator)
				}
				errors_json = buf
			}
		} else if njson.cursor_skip(&c).code != .None {
			bad = true
			break
		}
	}
	if !bad && closed {
		if njson.cursor_finish_trailing(&c).code != .None {
			bad = true
		}
	}
	if oom || bad {
		if data_json != nil {
			runtime.delete(data_json, allocator)
		}
		if errors_json != nil {
			runtime.delete(errors_json, allocator)
		}
		if oom {
			return nil, nil, .Out_Of_Memory
		}
		return nil, nil, .Invalid_Json
	}
	return data_json, errors_json, .None
}

@(private)
write_json_string :: proc(b: ^strings.Builder, s: string) {
	hex := "0123456789abcdef"
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\b':
			strings.write_string(b, `\b`)
		case '\f':
			strings.write_string(b, `\f`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case 0x00 ..= 0x1F:
			strings.write_string(b, `\u00`)
			strings.write_byte(b, hex[c >> 4])
			strings.write_byte(b, hex[c & 0x0F])
		case:
			strings.write_byte(b, c)
		}
	}
	strings.write_byte(b, '"')
}

@(private)
builder_copy :: proc(b: ^strings.Builder, allocator: runtime.Allocator) -> (out: []u8, err: Error) {
	text := strings.to_string(b^)
	buf, aerr := make([]u8, len(text), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(buf, text)
	return buf, .None
}

@(private, require_results)
build_create_issue_body :: proc(params: Create_Issue_Params, allocator: runtime.Allocator) -> ([]u8, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"title":`)
	write_json_string(&b, params.title)
	if len(params.body) > 0 {
		strings.write_string(&b, `,"body":`)
		write_json_string(&b, params.body)
	}
	if len(params.labels) > 0 {
		strings.write_string(&b, `,"labels":[`)
		for label, i in params.labels {
			if i > 0 {
				strings.write_byte(&b, ',')
			}
			write_json_string(&b, label)
		}
		strings.write_byte(&b, ']')
	}
	if len(params.assignees) > 0 {
		strings.write_string(&b, `,"assignees":[`)
		for login, i in params.assignees {
			if i > 0 {
				strings.write_byte(&b, ',')
			}
			write_json_string(&b, login)
		}
		strings.write_byte(&b, ']')
	}
	if params.milestone > 0 {
		strings.write_string(&b, `,"milestone":`)
		strings.write_i64(&b, params.milestone)
	}
	strings.write_byte(&b, '}')
	return builder_copy(&b, allocator)
}

@(private, require_results)
build_create_release_body :: proc(params: Create_Release_Params, allocator: runtime.Allocator) -> ([]u8, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"tag_name":`)
	write_json_string(&b, params.tag_name)
	if len(params.target_commitish) > 0 {
		strings.write_string(&b, `,"target_commitish":`)
		write_json_string(&b, params.target_commitish)
	}
	if len(params.name) > 0 {
		strings.write_string(&b, `,"name":`)
		write_json_string(&b, params.name)
	}
	if len(params.body) > 0 {
		strings.write_string(&b, `,"body":`)
		write_json_string(&b, params.body)
	}
	strings.write_string(&b, `,"draft":`)
	strings.write_string(&b, "true" if params.draft else "false")
	strings.write_string(&b, `,"prerelease":`)
	strings.write_string(&b, "true" if params.prerelease else "false")
	strings.write_string(&b, `,"generate_release_notes":`)
	strings.write_string(&b, "true" if params.generate_release_notes else "false")
	strings.write_byte(&b, '}')
	return builder_copy(&b, allocator)
}

@(private, require_results)
build_graphql_body :: proc(query, variables_json: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"query":`)
	write_json_string(&b, query)
	if len(variables_json) > 0 {
		strings.write_string(&b, `,"variables":`)
		strings.write_string(&b, variables_json)
	}
	strings.write_byte(&b, '}')
	return builder_copy(&b, allocator)
}
