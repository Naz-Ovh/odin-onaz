package youtube

import "base:runtime"
import http "onaz:net/http"
import "core:strings"

// Our own requests: the embed page and IDM's InnerTube player POSTs.
// Port of resolve/clients.rs.

// split_datasync splits DATASYNC_ID (pageId||userId).
split_datasync :: proc(id: string) -> (page_id: string, user_id: string, has_page: bool, has_user: bool) {
	if len(id) == 0 {
		return "", "", false, false
	}
	parts := strings.split(id, "||", context.temp_allocator)
	if len(parts) >= 2 && len(parts[0]) > 0 && len(parts[1]) > 0 {
		return parts[0], parts[1], true, true
	}
	if len(parts) >= 1 && len(parts[0]) > 0 {
		return "", parts[0], false, true
	}
	return "", "", false, false
}

// string_value_after reads a JSON string value after marker in html.
string_value_after :: proc(html: string, marker: string, allocator: runtime.Allocator) -> (string, bool) {
	return json_string_after(html, marker, allocator)
}

embed_page :: proc(ctx: ^Resolve_Ctx) {
	attempt: Attempt
	attempt.source = "embed page"
	origin := ctx_origin(ctx)
	url_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&url_b, origin)
	strings.write_string(&url_b, "/embed/")
	strings.write_string(&url_b, ctx.video_id)
	strings.write_string(&url_b, "?html5=1")
	req := Http_Fetch{
		url = strings.to_string(url_b),
		method = .GET,
		user_agent = ctx.browser_ua,
		referer = "https://www.google.com/",
		cookie = ctx.options.cookie,
		limit = 8 << 20,
	}
	html, err := fetch_text(req, context.temp_allocator)
	if err != .None {
		attempt.error = clone_str(error_string(err), ctx.allocator)
		append(&ctx.attempts, attempt)
		return
	}
	if value, ok := string_value_after(html, "\"embeddedPlayerEncryptedContext\":", ctx.allocator); ok {
		ctx.epc = value
	}
	if value, ok := string_value_after(html, "\"encryptedHostFlags\":", ctx.allocator); ok {
		ctx.ehf = value
	}
	if len(ctx.options.cookie) == 0 {
		if value, ok := string_value_after(html, "\"VISITOR_DATA\":", ctx.allocator); ok {
			ctx.embed_visitor = value
		}
	}
	if len(ctx.seen_player_url) == 0 {
		if value, ok := string_value_after(html, "\"jsUrl\":", ctx.allocator); ok {
			ctx.seen_player_url = value
		}
	}
	append(&ctx.attempts, attempt)
}

append_var :: proc(vars: ^[dynamic]Var_Pair, name: string, value: string) {
	append(vars, Var_Pair{name = name, value = value, has = len(value) > 0})
}

append_var_maybe :: proc(vars: ^[dynamic]Var_Pair, name: string, value: string, present: bool) {
	append(vars, Var_Pair{name = name, value = value, has = present && len(value) > 0})
}

// innertube_vars builds the template variables for one POST.
innertube_vars :: proc(ctx: ^Resolve_Ctx, client: Client_Row, version: string, ua: string, referer: string, visitor: string, sts_text: string, origin: string) -> []Var_Pair {
	page_id, _, has_page_id, _ := split_datasync(ctx.page.datasync_id)
	browser: bool = client.flags & FLAG_BROWSER != 0
	tv: bool = client.flags & FLAG_TV_CONTEXT != 0
	vars := make([dynamic]Var_Pair, 0, context.temp_allocator)
	append_var(&vars, "vid", ctx.video_id)
	append_var(&vars, "ori", origin)
	append_var(&vars, "sts", sts_text)
	append_var(&vars, "uag", ua)
	append_var(&vars, "cln", client.name)
	append_var(&vars, "clc", client.id)
	append_var(&vars, "clv", version)
	append_var(&vars, "osn", client.os_name)
	append_var(&vars, "osv", client.os_version)
	append_var(&vars, "dmk", client.device_make)
	append_var(&vars, "dmd", client.device_model)
	if !tv {
		append_var(&vars, "vis", visitor)
		exp_value, exp_ok := client_field(ctx.page^, "deviceExperimentId", context.temp_allocator)
		append_var_maybe(&vars, "exp", exp_value, exp_ok)
		rol_value, rol_ok := client_field(ctx.page^, "rolloutToken", context.temp_allocator)
		append_var_maybe(&vars, "rol", rol_value, rol_ok)
		rmh_value, rmh_ok := client_field(ctx.page^, "remoteHost", context.temp_allocator)
		append_var_maybe(&vars, "rmh", rmh_value, rmh_ok)
	}
	if browser {
		brn_value, brn_ok := client_field(ctx.page^, "browserName", context.temp_allocator)
		append_var_maybe(&vars, "brn", brn_value, brn_ok)
		brv_value, brv_ok := client_field(ctx.page^, "browserVersion", context.temp_allocator)
		append_var_maybe(&vars, "brv", brv_value, brv_ok)
	}
	append_var(&vars, "ref", referer)
	append_var(&vars, "tzn", "UTC")
	append_var(&vars, "tzo", "0")
	append_var(&vars, "log", "true" if ctx.logged_in else "false")
	if ctx.logged_in {
		session := u32(0)
		if value, present := ctx.page.session_index.(u32); present {
			session = value
		}
		append_var(&vars, "usr", u64_to_string(u64(session), context.temp_allocator))
	}
	append_var_maybe(&vars, "pid", page_id, has_page_id)
	if client.name == "ANDROID_VR" {
		append_var(&vars, "asv", "32")
	}
	append_var(&vars, "epc", ctx.epc)
	append_var(&vars, "ehf", ctx.ehf)
	return vars[:]
}

// innertube_post sends one player POST and processes its answer.
// Returns true when the search should stop (a pair exists).
innertube_post :: proc(ctx: ^Resolve_Ctx, index: int) -> bool {
	client := CLIENTS[index]
	origin := ctx_origin(ctx)
	version, ua, referer, visitor := client_identity(ctx, index, client)
	sts_text := u64_to_string(u64(sts_for_ctx(ctx)), context.temp_allocator)
	vars := innertube_vars(ctx, client, version, ua, referer, visitor, sts_text, origin)
	body := expand_template(client.template, vars[:], true, context.temp_allocator)
	header_vars := make([dynamic]Var_Pair, 0, context.temp_allocator)
	for pair in vars {
		if pair.name != "ref" {
			append(&header_vars, pair)
		}
	}
	headers := make([dynamic]http.Header, 0, context.temp_allocator)
	append(&headers, http.Header{name = "Origin", value = origin})
	append(&headers, http.Header{name = "Content-Type", value = "application/json"})
	for header in innertube_headers(header_vars[:], context.temp_allocator) {
		append(&headers, header)
	}
	url_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&url_b, origin)
	strings.write_string(&url_b, PLAYER_PATH)
	cookie := ""
	if client.flags & FLAG_COOKIES != 0 {
		cookie = ctx.options.cookie
	}
	req := Http_Fetch{
		url = strings.to_string(url_b),
		method = .POST,
		user_agent = ua,
		referer = referer,
		cookie = cookie,
		headers = headers[:],
		body = transmute([]byte)body,
		limit = 16 << 20,
	}
	status, body_bytes, fetch_err := http_fetch(req, context.temp_allocator)
	if fetch_err != .None || status < 200 || status >= 300 {
		message := ""
		if fetch_err != .None {
			message = format_error(fetch_err, "", ctx.allocator)
		} else {
			message = format_error(.Http, u64_to_string(u64(status), context.temp_allocator), ctx.allocator)
		}
		append(&ctx.attempts, Attempt{source = clone_str(client.name, ctx.allocator), error = message})
		return false
	}
	response, parsed := parse_player_response(string(body_bytes), ctx.allocator)
	if !parsed {
		append(&ctx.attempts, Attempt{
			source = clone_str(client.name, ctx.allocator),
			error = format_error(.Json, "player response", ctx.allocator),
		})
		return false
	}
	if logged_out, present := response.logged_out.(bool); present && !logged_out {
		ctx.logged_in = true
	}
	return process_response(ctx, response, client.name, ua)
}

client_identity :: proc(ctx: ^Resolve_Ctx, index: int, client: Client_Row) -> (version: string, ua: string, referer: string, visitor: string) {
	android_version := ctx.options.android_ua_version
	version = client.version
	if client.ua == .Quest && len(android_version) > 0 {
		version = android_version
	}
	switch client.ua {
	case .Browser:
		ua = ctx.browser_ua
	case .Cobalt:
		ua = UA_COBALT
	case .Visionos:
		ua = UA_VISIONOS
	case .Quest:
		ua = quest_user_agent(version, context.temp_allocator)
	case .Safari:
		ua = UA_SAFARI
	}
	if index == 2 {
		referer = "https://www.google.com/"
	} else if client.flags & FLAG_BROWSER != 0 {
		referer = ctx.page.page_url
	}
	if len(ctx.embed_visitor) > 0 && index == 2 {
		visitor = ctx.embed_visitor
	} else if len(ctx.page.visitor_data) > 0 {
		visitor = ctx.page.visitor_data
	} else {
		value, ok := client_field(ctx.page^, "visitorData", context.temp_allocator)
		if ok {
			visitor = value
		}
	}
	return version, ua, referer, visitor
}