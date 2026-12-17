package youtube


// One player response: solve n and signatures, turn formats into
// streams, merge per itag. Port of resolve/process.rs.

process_response :: proc(ctx: ^Resolve_Ctx, response: Player_Response, source: string, ua: string) -> bool {
	attempt: Attempt
	attempt.source = clone_str(source, ctx.allocator)
	attempt.status = clone_str(response.status, ctx.allocator)
	attempt.reason = clone_str(response.reason, ctx.allocator)
	attempt.formats = len(response.formats)
	note_response(ctx, response)
	filtered := make([dynamic]Raw_Format, 0, context.temp_allocator)
	for format in response.formats {
		if _, found := itag_lookup(format.itag); !found {
			continue
		}
		if value, has_live := urlq_get(format.url, "live", context.temp_allocator); has_live && value == "1" {
			continue
		}
		append(&filtered, format)
	}
	tasks, results := solve_formats(ctx, filtered[:], &attempt)
	for format in filtered {
		if stream, ok := make_stream(ctx, format, tasks, results, source, ua); ok {
			attempt.usable += 1
			merge_stream(ctx, stream, format.audio_default)
		}
	}
	usable := attempt.usable > 0
	append(&ctx.attempts, attempt)
	if !usable {
		return false
	}
	streams := make([]Yt_Stream, len(ctx.group), context.temp_allocator)
	for entry, i in ctx.group {
		streams[i] = entry.stream
	}
	for choice in build_menu(streams, ctx.options.menu, context.temp_allocator) {
		if choice.audio != nil {
			return true
		}
	}
	return false
}

note_response :: proc(ctx: ^Resolve_Ctx, response: Player_Response) {
	if !ctx.has_title && len(response.title) > 0 {
		ctx.title = clone_str(response.title, ctx.allocator)
		ctx.has_title = true
	}
	if ctx.length == nil && response.length_seconds != nil {
		ctx.length = response.length_seconds
	}
	if !ctx.has_raw_captions && len(response.captions) > 0 {
		ctx.has_raw_captions = true
		for caption in response.captions {
			append(&ctx.raw_captions, Raw_Caption{
				base_url = clone_str(caption.base_url, ctx.allocator),
				language = clone_str(caption.language, ctx.allocator),
				kind = clone_str(caption.kind, ctx.allocator),
			})
		}
	}
	if len(response.hls_manifest_url) > 0 {
		ctx.last_hls = clone_str(response.hls_manifest_url, ctx.allocator)
	}
	if len(ctx.seen_player_url) == 0 && len(response.player_url) > 0 {
		ctx.seen_player_url = clone_str(response.player_url, ctx.allocator)
	}
}

solve_formats :: proc(ctx: ^Resolve_Ctx, formats: []Raw_Format, attempt: ^Attempt) -> ([]Solver_Task, []Solver_Result) {
	tasks := make([dynamic]Solver_Task, 0, context.temp_allocator)
	for format in formats {
		if !format_signed(format) && len(format.s) > 0 {
			append_unique_task(&tasks, Solver_Task{kind = .Sig, input = format.s})
		}
		if n_value, has_n := urlq_get(format.url, "n", context.temp_allocator); has_n {
			append_unique_task(&tasks, Solver_Task{kind = .N, input = n_value})
		}
	}
	if len(tasks) == 0 {
		return tasks[:], nil
	}
	player_err := fetch_player_ctx(ctx)
	if player_err != .None {
		results := make([]Solver_Result, len(tasks), ctx.allocator)
		for i in 0 ..< len(tasks) {
			results[i].error = clone_str(ctx.player_error_msg, ctx.allocator)
			if len(results[i].error) == 0 {
				results[i].error = error_string(player_err)
			}
		}
		attempt.error = clone_str(results[0].error, ctx.allocator)
		return tasks[:], results
	}
	results, solve_err := solve_batch(ctx.options.solver, ctx.player_js, tasks[:], ctx.allocator)
	_ = solve_err
	for result in results {
		if !result.ok && len(result.error) > 0 {
			attempt.error = clone_str(result.error, ctx.allocator)
			break
		}
	}
	return tasks[:], results
}

append_unique_task :: proc(tasks: ^[dynamic]Solver_Task, task: Solver_Task) {
	for existing in tasks {
		if existing.kind == task.kind && existing.input == task.input {
			return
		}
	}
	append(tasks, task)
}

find_answer :: proc(tasks: []Solver_Task, results: []Solver_Result, wanted: Solver_Task) -> (string, bool) {
	for task, i in tasks {
		if task.kind == wanted.kind && task.input == wanted.input {
			if i < len(results) && results[i].ok {
				return results[i].value, true
			}
			return "", false
		}
	}
	return "", false
}

make_stream :: proc(ctx: ^Resolve_Ctx, format: Raw_Format, tasks: []Solver_Task, results: []Solver_Result, source: string, ua: string) -> (Yt_Stream, bool) {
	row, found := itag_lookup(format.itag)
	if !found || len(format.url) == 0 {
		return {}, false
	}
	url := clone_str(format.url, ctx.allocator)
	if !format_signed(format) && len(format.s) > 0 {
		sig, ok := find_answer(tasks, results, Solver_Task{kind = .Sig, input = format.s})
		if !ok {
			return {}, false
		}
		sp := format.sp
		if len(sp) == 0 {
			sp = "signature"
		}
		url = urlq_set(url, sp, sig, ctx.allocator)
	}
	if n_value, has_n := urlq_get(url, "n", context.temp_allocator); has_n {
		solved, ok := find_answer(tasks, results, Solver_Task{kind = .N, input = n_value})
		if !ok {
			return {}, false
		}
		url = urlq_set(url, "n", solved, ctx.allocator)
	}
	if len(ctx.page.po_token) > 0 {
		url = urlq_set(url, "pot", ctx.page.po_token, ctx.allocator)
	}
	fps := format.fps
	if fps == 0 && !itag_is_audio(row) {
		fps = u32(row.fps_or_alias)
	}
	stream: Yt_Stream
	stream.itag = format.itag
	stream.url = url
	stream.size = format.content_length
	stream.mime = clone_str(format.mime, ctx.allocator)
	stream.init_range = format.init_range
	stream.index_range = format.index_range
	stream.duration_ms = format.approx_duration_ms
	stream.fps = fps
	stream.width = format.width
	stream.height = format.height
	stream.bitrate = format.bitrate
	stream.user_agent = clone_str(ua, ctx.allocator)
	stream.client = clone_str(source, ctx.allocator)
	return stream, true
}

merge_stream :: proc(ctx: ^Resolve_Ctx, stream: Yt_Stream, audio_default: Maybe(bool)) {
	for entry, i in ctx.group {
		if entry.stream.itag == stream.itag {
			existing_default, has_existing := entry.audio_default.(bool)
			incoming_default, has_incoming := audio_default.(bool)
			if has_existing && existing_default && has_incoming && !incoming_default {
				return
			}
			ctx.group[i] = Group_Entry{stream = stream, audio_default = audio_default}
			return
		}
	}
	append(&ctx.group, Group_Entry{stream = stream, audio_default = audio_default})
}

