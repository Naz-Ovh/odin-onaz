package ono

import "onaz:net/http/multipart"
import ono_upload "onaz:ono/upload"
import work_pool "onaz:task/work_pool"
import "onaz:valo"

// files_cfg_of returns the route setup stored on this request by the attach step.
@(private)
files_cfg_of :: proc(c: ^Ctx($S)) -> ^Files_Config(S) {
	holder, found := value(c, Files_Cfg_Holder(S))
	if !found {
		return nil
	}
	return holder.cfg
}

// files_wrapper_of returns the running upload stored on this request by begin.
@(private)
files_wrapper_of :: proc(c: ^Ctx($S)) -> ^Files_Wrapper(S) {
	holder, found := value(c, Files_State_Holder(S))
	if !found {
		return nil
	}
	return holder.w
}

// files_failure_res turns one store refusal into the answer for it.
@(private)
files_failure_res :: proc(f: ono_upload.Failure) -> Res {
	return Http_Error{status = f.status, message = f.message}
}

// files_begin checks the multipart head, makes the store and reserves its keeper job.
@(private)
files_begin :: proc(c: ^Ctx($S)) -> Res {
	cfg := files_cfg_of(c)
	if cfg == nil {
		return Http_Error{status = 500, message = "upload unavailable"}
	}
	alloc := context.allocator
	if c._root != nil {
		alloc = c._root.allocator
		if alloc.procedure == nil {
			alloc = context.allocator
		}
	}
	content_type := req_header(c, "Content-Type")
	boundary, ok := multipart.parse_content_type_boundary(content_type)
	if !ok || !media_type_is(content_type, "multipart/form-data") {
		return Http_Error{status = 400, message = "invalid multipart body"}
	}
	if c._root != nil {
		if _, pool_ok := blocking_pool_get(c._root); !pool_ok {
			return Http_Error{status = 503, message = "upload busy"}
		}
	}
	w, werr := new(Files_Wrapper(S), alloc)
	if werr != nil {
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	w^ = Files_Wrapper(S){cfg = cfg, alloc = alloc}
	name_proc: ono_upload.Name_Proc = nil
	if cfg.name_proc != nil {
		name_proc = proc(user: rawptr, ctx_raw: rawptr, given: string, buf: []u8) -> string {
			fcfg := cast(^Files_Config(S))user
			return fcfg.name_proc(cast(^Ctx(S))ctx_raw, given, buf)
		}
	}
	pool: ^work_pool.Pool
	tracker: ^ono_upload.Tracker = nil
	if c._root != nil {
		if got_pool, pool_ok := blocking_pool_get(c._root); pool_ok {
			pool = got_pool
		}
		tracker = &c._root._files_track
	}
	store, sok := ono_upload.new_store(
		ono_upload.Config{
			folder = cfg.folder, max_file = cfg.max_file, max_total = cfg.max_total,
			max_text = cfg.max_text, max_files = cfg.max_files, types = cfg.types,
			name_proc = name_proc, name_user = rawptr(cfg),
		},
		alloc, pool, tracker,
		proc(data: rawptr) {
			fw := cast(^Files_Wrapper(S))data
			_ = upload_resume(fw.late)
		},
		rawptr(w),
		proc(data: rawptr) {
			fw := cast(^Files_Wrapper(S))data
			free(fw, fw.alloc)
		},
		rawptr(w),
	)
	if !sok {
		free(w, alloc)
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	w.store = store
	if !set_value(c, Files_State_Holder(S){w = w}) {
		ono_upload.free_now(store)
		free(w, alloc)
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	if f := ono_upload.init_parser(store, boundary); f.status != 0 {
		return files_failure_res(f)
	}
	if !ono_upload.start_store(store) {
		return Http_Error{status = 503, message = "upload busy"}
	}
	return nil
}

// files_try_pause pauses this upload until a write buffer is free.
@(private)
files_try_pause :: proc(w: ^Files_Wrapper($S), c: ^Ctx(S)) -> bool {
	token, ok := upload_pause(c)
	if !ok {
		return false
	}
	w.late = token
	ono_upload.note_paused(w.store)
	if ono_upload.take_resume_if_idle(w.store) {
		_ = upload_resume(token)
	}
	return true
}

// files_try_pause_end pauses this upload until every file is finished.
@(private)
files_try_pause_end :: proc(w: ^Files_Wrapper($S), c: ^Ctx(S)) -> bool {
	token, ok := upload_pause(c)
	if !ok {
		return false
	}
	w.late = token
	ono_upload.note_paused_end(w.store)
	if ono_upload.take_resume_if_idle(w.store) {
		_ = upload_resume(token)
	}
	return true
}

// files_piece feeds one body piece to the store and pauses when the disk lags.
@(private)
files_piece :: proc(c: ^Ctx($S), data: []u8) -> Res {
	w := files_wrapper_of(c)
	if w == nil {
		return Http_Error{status = 500, message = "upload unavailable"}
	}
	if f := ono_upload.store_error(w.store); f.status != 0 {
		return files_failure_res(f)
	}
	blocked, fail := ono_upload.feed(w.store, rawptr(c), data)
	if fail.status != 0 {
		return files_failure_res(fail)
	}
	if blocked && !files_try_pause(w, c) {
		return Http_Error{status = 500, message = "upload could not pause"}
	}
	return nil
}

// files_drain runs on a resume before more reads; later() keeps the pause.
@(private)
files_drain :: proc(c: ^Ctx($S)) -> Res {
	w := files_wrapper_of(c)
	if w == nil {
		return Http_Error{status = 500, message = "upload unavailable"}
	}
	if f := ono_upload.store_error(w.store); f.status != 0 {
		return files_failure_res(f)
	}
	blocked, fail := ono_upload.drain_held(w.store, rawptr(c))
	if fail.status != 0 {
		return files_failure_res(fail)
	}
	if blocked {
		ono_upload.note_paused(w.store)
		return later()
	}
	return nil
}

// files_end finishes the body, pauses until the last file is linked, then runs the handler.
@(private)
files_end :: proc(c: ^Ctx($S)) -> Res {
	w := files_wrapper_of(c)
	if w == nil {
		return Http_Error{status = 500, message = "upload unavailable"}
	}
	if f := ono_upload.store_error(w.store); f.status != 0 {
		ono_upload.handoff_cleanup(w.store)
		return files_failure_res(f)
	}
	blocked, fail := ono_upload.finish_input(w.store, rawptr(c))
	if fail.status != 0 {
		ono_upload.handoff_cleanup(w.store)
		return files_failure_res(fail)
	}
	if blocked {
		if !files_try_pause(w, c) {
			ono_upload.handoff_cleanup(w.store)
			return Http_Error{status = 500, message = "upload could not pause"}
		}
		return later()
	}
	if !ono_upload.ready_to_finish(w.store) {
		if f := ono_upload.store_error(w.store); f.status != 0 {
			ono_upload.handoff_cleanup(w.store)
			return files_failure_res(f)
		}
		if !files_try_pause_end(w, c) {
			ono_upload.handoff_cleanup(w.store)
			return Http_Error{status = 500, message = "upload could not pause"}
		}
		return later()
	}
	res := files_run_handler(w, c)
	is_err := false
	if _, is_http := res.(Http_Error); is_http {
		is_err = true
	}
	if _, is_later := res.(Later); is_later {
		is_err = true
		res = Http_Error{status = 500, message = "handler did not answer"}
	}
	if is_err {
		ono_upload.handoff_cleanup(w.store)
		return res
	}
	ono_upload.handoff_free(w.store)
	return res
}

// files_cut hands the whole upload to its keeper job and returns at once.
@(private)
files_cut :: proc(c: ^Ctx($S)) {
	w := files_wrapper_of(c)
	if w == nil {
		return
	}
	if ono_upload.is_started(w.store) {
		ono_upload.handoff_cleanup(w.store)
		return
	}
	ono_upload.free_now(w.store)
	free(w, w.alloc)
}

// files_run_handler builds the form and file lists in the request arena and calls the handler.
@(private)
files_run_handler :: proc(w: ^Files_Wrapper($S), c: ^Ctx(S)) -> Res {
	form, ferr := new(Form_State, c.arena)
	if ferr != nil {
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	form^ = {}
	sources := ono_upload.pairs_list(w.store)
	pairs, perr := make([]valo.Pair, len(sources), c.arena)
	if perr != nil {
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	for source, i in sources {
		name, nok := ono_upload.clone_str(c.arena, source.name)
		value_text, vok := ono_upload.clone_str(c.arena, source.value)
		if !nok || !vok {
			return Http_Error{status = 500, message = "upload out of memory"}
		}
		pairs[i] = valo.Pair{key = name, value = value_text}
	}
	form.pairs = pairs
	c._form = form
	files := ono_upload.files_list(w.store)
	saved, serr := make([]Saved_File, len(files), c.arena)
	if serr != nil {
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	for source, i in files {
		field, fok1 := ono_upload.clone_str(c.arena, source.field)
		given, fok2 := ono_upload.clone_str(c.arena, source.given)
		path, fok3 := ono_upload.clone_str(c.arena, source.final_path)
		ctype, fok4 := ono_upload.clone_str(c.arena, source.content_type)
		if !fok1 || !fok2 || !fok3 || !fok4 {
			return Http_Error{status = 500, message = "upload out of memory"}
		}
		saved[i] = Saved_File{field = field, given_name = given, path = path, content_type = ctype, bytes = source.bytes}
	}
	return w.cfg.handler(c, saved)
}
