package youtube

import "base:runtime"
import "core:os"
import "core:strings"

// resolve_video: the page's response first, then IDM's InnerTube steps
// until one gives a video + audio pair; the player on first use; the
// HLS step last. Port of resolve/run.rs. HTTP goes through onaz:net/http;
// endpoint origins can be overridden (loopback tests, mirrors).

// Resolve_Options are the settings of one resolve call (Options in
// Rust). Empty origin uses https://www.youtube.com.
Resolve_Options :: struct {
	cache_dir:           string,
	menu:                Menu_Options,
	ui_language:         string,
	methods_mask:        u32,
	android_ua_version:  string,
	cookie:              string,
	network:             bool,
	solver:              Solver_Context,
	origin:              string,
	player_js:           string,
}

// default_options returns options with network on.
default_options :: proc() -> Resolve_Options {
	return Resolve_Options{network = true}
}

resolve_origin :: proc(options: Resolve_Options) -> string {
	if len(options.origin) > 0 {
		return options.origin
	}
	return YOUTUBE_ORIGIN
}

Group_Entry :: struct {
	stream:        Yt_Stream,
	audio_default: Maybe(bool),
}

Resolve_Ctx :: struct {
	page:             ^Page_Data,
	options:          ^Resolve_Options,
	allocator:        runtime.Allocator,
	video_id:         string,
	browser_ua:       string,
	logged_in:        bool,
	player_js:        string,
	player_id_str:    string,
	player_loaded:    bool,
	player_error:     Youtube_Error,
	player_error_msg: string,
	has_player_error: bool,
	seen_player_url:  string,
	epc:              string,
	ehf:              string,
	embed_visitor:    string,
	group:            [dynamic]Group_Entry,
	raw_captions:     [dynamic]Raw_Caption,
	has_raw_captions: bool,
	title:            string,
	has_title:        bool,
	length:           Maybe(u64),
	last_hls:         string,
	attempts:         [dynamic]Attempt,
}

// resolve_video resolves one video into IDM's menu. It fails only when
// there is no video id; everything else lands in attempts.
resolve_video :: proc(page: Page_Data, options: Resolve_Options, allocator: runtime.Allocator) -> (Yt_Video, Youtube_Error) {
	first: Player_Response
	has_first := false
	if len(page.player_response) > 0 {
		first, has_first = parse_player_response(page.player_response, allocator)
	}
	video_id, id_ok := page_video_id(page, allocator)
	if !id_ok && has_first && len(first.video_id) > 0 {
		video_id = clone_str(first.video_id, allocator)
		id_ok = true
	}
	if !id_ok {
		return {}, .No_Video_Id
	}
	page_copy := page
	options_copy := options
	ctx: Resolve_Ctx
	ctx.page = &page_copy
	ctx.options = &options_copy
	ctx.allocator = allocator
	ctx.video_id = video_id
	if len(page.user_agent) > 0 {
		ctx.browser_ua = clone_str(page.user_agent, allocator)
	} else {
		ctx.browser_ua = clone_str(DEFAULT_USER_AGENT, allocator)
	}
	if logged_in, present := page.logged_in.(bool); present {
		ctx.logged_in = logged_in
	}
	ctx.group = make([dynamic]Group_Entry, 0, allocator)
	ctx.raw_captions = make([dynamic]Raw_Caption, 0, allocator)
	ctx.attempts = make([dynamic]Attempt, 0, allocator)
	done := false
	if has_first {
		ua := clone_str(ctx.browser_ua, context.temp_allocator)
		done = process_response(&ctx, first, "page", ua)
	} else if len(page.player_response) > 0 {
		append(&ctx.attempts, Attempt{source = "page", error = clone_str("player response is not JSON", allocator)})
	}
	hls_result: Maybe(Yt_Hls)
	if !done && options_copy.network {
		step := 0
		for {
			index, next_step, step_ok := next_step_calc(step, options_copy.methods_mask, ctx.logged_in, false)
			if !step_ok {
				break
			}
			step = next_step
			client := CLIENTS[index]
			switch client.kind {
			case .Embed_Page:
				embed_page(&ctx)
			case .Tv_Page:
				append(&ctx.attempts, Attempt{source = "tv page", error = clone_str("TV context not implemented", allocator)})
			case .Hls:
				hls_result = hls_step(&ctx)
			case .End:
			case .Player:
				if innertube_post(&ctx, index) {
					step = len(CLIENTS)
				}
			}
			if client.kind == .Hls {
				break
			}
		}
	}
	streams := make([]Yt_Stream, len(ctx.group), context.temp_allocator)
	for entry, i in ctx.group {
		streams[i] = entry.stream
	}
	choices := build_menu(streams, options_copy.menu, allocator)
	captions := offer_captions(ctx.raw_captions[:], options_copy.ui_language, menu_enabled(options_copy.menu, "VTT"), menu_enabled(options_copy.menu, "TTML"), allocator)
	subtitles := offer_captions(ctx.raw_captions[:], "", true, false, allocator)
	if len(page.po_token) > 0 {
		for i in 0 ..< len(subtitles) {
			with_pot := urlq_set(subtitles[i].url, "pot", page.po_token, allocator)
			subtitles[i].url = urlq_set(with_pot, "potc", "1", allocator)
		}
	}
	video: Yt_Video
	video.video_id = clone_str(ctx.video_id, allocator)
	if ctx.has_title {
		video.title = clone_str(ctx.title, allocator)
	} else if len(page.title) > 0 {
		video.title = clone_str(page.title, allocator)
	}
	video.length_seconds = ctx.length
	video.choices = choices
	video.captions = captions
	video.subtitles = subtitles
	video.hls = hls_result
	if ctx.player_loaded {
		video.player_id = clone_str(ctx.player_id_str, allocator)
	}
	video.attempts = ctx.attempts[:]
	return video, .None
}

ctx_origin :: proc(ctx: ^Resolve_Ctx) -> string {
	return resolve_origin(ctx.options^)
}

set_player_error :: proc(ctx: ^Resolve_Ctx, err: Youtube_Error, detail: string) {
	ctx.has_player_error = true
	ctx.player_error = err
	ctx.player_error_msg = format_error(err, detail, ctx.allocator)
}

// fetch_player loads the player JS for n/s solving, once per resolve.
fetch_player_ctx :: proc(ctx: ^Resolve_Ctx) -> Youtube_Error {
	if ctx.player_loaded {
		return .None
	}
	if ctx.has_player_error {
		return ctx.player_error
	}
	err := load_player_js(ctx)
	if err != .None {
		return err
	}
	return .None
}

load_player_js :: proc(ctx: ^Resolve_Ctx) -> Youtube_Error {
	if len(ctx.options.player_js) > 0 {
		ctx.player_js = clone_str(ctx.options.player_js, ctx.allocator)
		ctx.player_id_str = clone_str(playerid_of(ctx), ctx.allocator)
		ctx.player_loaded = true
		return .None
	}
	id, id_ok := named_player_id(ctx)
	if !id_ok {
		if ctx.options.network {
			current, cerr := current_player_id(ctx_origin(ctx), ctx.allocator)
			if cerr != .None {
				set_player_error(ctx, cerr, "")
				return cerr
			}
			id = current
			id_ok = true
		}
	}
	if !id_ok {
		set_player_error(ctx, .No_Player, "")
		return .No_Player
	}
	if len(ctx.options.cache_dir) > 0 {
		path := player_cache_path(ctx.options.cache_dir, id, context.temp_allocator)
		if cached, ok := read_player_cache(path, ctx.allocator); ok {
			ctx.player_js = cached
			ctx.player_id_str = clone_str(id, ctx.allocator)
			ctx.player_loaded = true
			return .None
		}
		if !ctx.options.network {
			set_player_error(ctx, .No_Player, "")
			return .No_Player
		}
	} else if !ctx.options.network {
		set_player_error(ctx, .No_Player, "")
		return .No_Player
	}
	url := player_url_for_id(id, ctx_origin(ctx), context.temp_allocator)
	text, ferr := fetch_player_js(url, ctx.browser_ua, ctx.allocator)
	if ferr != .None {
		set_player_error(ctx, ferr, url)
		return ferr
	}
	ctx.player_js = text
	ctx.player_id_str = clone_str(id, ctx.allocator)
	ctx.player_loaded = true
	if len(ctx.options.cache_dir) > 0 {
		write_player_cache(ctx, id, text)
	}
	return .None
}

playerid_of :: proc(ctx: ^Resolve_Ctx) -> string {
	if id, ok := named_player_id(ctx); ok {
		return id
	}
	return "injected"
}

named_player_id :: proc(ctx: ^Resolve_Ctx) -> (string, bool) {
	if len(ctx.page.player_url) > 0 {
		if id, ok := player_id_from_url(ctx.page.player_url); ok {
			return id, true
		}
	}
	if len(ctx.seen_player_url) > 0 {
		if id, ok := player_id_from_url(ctx.seen_player_url); ok {
			return id, true
		}
	}
	return "", false
}

player_cache_path :: proc(dir: string, id: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, dir)
	if !strings.has_suffix(dir, "/") {
		strings.write_byte(&b, '/')
	}
	strings.write_string(&b, "player-")
	strings.write_string(&b, id)
	strings.write_string(&b, ".js")
	return strings.to_string(b)
}

read_player_cache :: proc(path: string, allocator: runtime.Allocator) -> (string, bool) {
	if !os.exists(path) {
		return "", false
	}
	data, err := os.read_entire_file_from_path(path, allocator)
	if err != nil || len(data) == 0 {
		return "", false
	}
	return clone_str(string(data), allocator), true
}

write_player_cache :: proc(ctx: ^Resolve_Ctx, id: string, text: string) {
	dir := ctx.options.cache_dir
	_ = os.make_directory(dir)
	path := player_cache_path(dir, id, context.temp_allocator)
	tmp_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&tmp_b, path)
	strings.write_string(&tmp_b, ".part")
	tmp := strings.to_string(tmp_b)
	if werr := os.write_entire_file(tmp, text); werr != nil {
		return
	}
	if rerr := os.rename(tmp, path); rerr != nil {
		_ = os.remove(tmp)
	}
}

// sts_for_ctx: the page's STS, else the player's.
sts_for_ctx :: proc(ctx: ^Resolve_Ctx) -> u32 {
	if sts, present := ctx.page.sts.(u32); present {
		return sts
	}
	if fetch_player_ctx(ctx) != .None {
		return 0
	}
	sts, _ := sts_from_js(ctx.player_js)
	return sts
}

// hls_step handles entry 10: the last HLS manifest, /n/ rewritten.
hls_step :: proc(ctx: ^Resolve_Ctx) -> Maybe(Yt_Hls) {
	url := ctx.last_hls
	if len(url) == 0 {
		return nil
	}
	if strings.contains(url, "/source/yt_live_broadcast/") {
		return nil
	}
	rewritten := url
	if start := strings.index(url, "/n/"); start >= 0 {
		from := start + 3
		end_rel := strings.index_byte(url[from:], '/')
		end := len(url)
		if end_rel >= 0 {
			end = from + end_rel
		}
		n_value := url[from:end]
		if len(n_value) > 0 {
			if fetch_player_ctx(ctx) == .None {
				if solved, ok := solve_one(ctx.options.solver, ctx.player_js, Solver_Task{kind = .N, input = n_value}, ctx.allocator); ok {
					b := strings.builder_make(context.temp_allocator)
					strings.write_string(&b, url[:from])
					strings.write_string(&b, solved)
					strings.write_string(&b, url[end:])
					rewritten = strings.to_string(b)
				} else {
					return nil
				}
			} else {
				return nil
			}
		}
	}
	append(&ctx.attempts, Attempt{source = "hls manifest"})
	return Yt_Hls{url = clone_str(rewritten, ctx.allocator), user_agent = clone_str(UA_SAFARI, ctx.allocator)}
}