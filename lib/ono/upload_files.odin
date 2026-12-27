package ono

import "base:runtime"
import "core:strings"
import ono_upload "onaz:ono/upload"

// Save_Options chooses where post_files puts files and which uploads it refuses. They are copied at registration.
Save_Options :: struct {
	folder:          string, // Folder for the files. It must exist when the route is registered. Required.
	max_file_bytes:  u64, // Largest single file, in bytes. 0 = 100 MiB. Over the limit: 413.
	max_total_bytes: u64, // All files of one request together, in bytes. 0 = 100 MiB. Over: 413.
	max_files:       int, // Most files per request. 0 = 100. Over: 413.
	types:           []string, // Allowed content types, such as "text/plain" or "image/*". Empty allows all. Wrong type: 415.
	name:            proc(r: ^Request, given: string, buf: []u8) -> string, // Final file name from request and given name. Nil gives a random 32-hex-digit name.
}

// Saved_File describes one file that post_files saved for its handler.
// Memory: the texts live until the answer is sent; path names a file that stays on disk.
Saved_File :: struct {
	field:        string, // Form field the file arrived under.
	given_name:   string, // Client-sent file name exactly. Untrusted: never use it as a path. Use path.
	path:         string, // Path of the saved file under Save_Options.folder. Use this one.
	content_type: string, // Part Content-Type as sent. Empty when the part had none.
	bytes:        u64, // File size in bytes.
}

// FILES_DEFAULT_FILE_BYTES is the per file limit when Save_Options leaves it zero.
FILES_DEFAULT_FILE_BYTES :: 100 * 1024 * 1024

// FILES_DEFAULT_TOTAL_BYTES is the total file limit when Save_Options leaves it zero.
FILES_DEFAULT_TOTAL_BYTES :: 100 * 1024 * 1024

// FILES_DEFAULT_MAX_FILES is the file count limit when Save_Options leaves it zero.
FILES_DEFAULT_MAX_FILES :: 100

// Files_Config is the prepared setup of one post_files route.
@(private)
Files_Config :: struct($State: typeid) {
	handler:   proc(c: ^Ctx(State), files: []Saved_File) -> Res,
	name_proc: proc(r: ^Request, given: string, buf: []u8) -> string,
	folder:    string,
	types:     []string,
	max_file:  u64,
	max_total: u64,
	max_text:  u64,
	max_files: int,
}

// Files_Cfg_Holder carries the route setup to the upload callbacks of a request.
@(private)
Files_Cfg_Holder :: struct($State: typeid) {
	cfg: ^Files_Config(State),
}

// Files_Wrapper carries one running upload between the loop and its keeper job.
@(private)
Files_Wrapper :: struct($State: typeid) {
	store:       ^ono_upload.Store,
	cfg:         ^Files_Config(State),
	late:        Late(State),
	alloc:       runtime.Allocator,
}

// Files_State_Holder carries the running upload on the request context.
@(private)
Files_State_Holder :: struct($State: typeid) {
	w: ^Files_Wrapper(State),
}

// files_options_check records a wrong upload limit setting for app_error.
@(private)
files_options_check :: proc(root: ^App($S)) {
	if root.options.max_file_uploads < 0 {
		app_note(root, "App_Options", "max_file_uploads", "must not be negative")
	}
}

// post_files registers a POST route that streams multipart files to disk on the app pool, then calls handler with
// the saved files. A file appears under its final name only when complete; an existing final name answers 409.
// Fails: false for a nil app or handler, an empty, missing or non-folder folder, bad settings, or after start.
// At request time: 503 pool full, 413 over a limit, 415 wrong type, 400 broken body, 500 disk or bad name.
// Memory: opts are copied at registration. On refusal or cut files are removed on the pool; stop waits for it. See: Save_Options
post_files :: proc(a: ^App($S), pattern: string, handler: proc(c: ^Ctx(S), files: []Saved_File) -> Res, opts: Save_Options, mws: ..Middleware(S)) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	if !app_writable(root, "post_files", pattern) {
		return false
	}
	if handler == nil {
		app_note(root, "post_files", pattern, "the handler is nil")
		return false
	}
	if len(opts.folder) == 0 {
		app_note(root, "post_files", pattern, "the folder is empty")
		return false
	}
	if opts.max_files < 0 {
		app_note(root, "post_files", pattern, "max_files must not be negative")
		return false
	}
	alloc := root.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	folder_kind := ono_upload.folder_check(opts.folder, alloc)
	if folder_kind == 1 {
		app_note(root, "post_files", pattern, "the folder does not exist")
		return false
	}
	if folder_kind == 2 {
		app_note(root, "post_files", pattern, "the folder is not a directory")
		return false
	}
	env, ok := prepare_env(root)
	if !ok {
		return false
	}
	types, types_ok := ono_upload.prepare_types(opts.types, env.allocator)
	if !types_ok {
		app_note(root, "post_files", pattern, "a content type in types is not valid")
		return false
	}
	folder_copy, ferr := strings.clone(opts.folder, env.allocator)
	if ferr != nil {
		app_note(root, "post_files", pattern, "out of memory")
		return false
	}
	cfg, cerr := new(Files_Config(S), env.allocator)
	if cerr != nil {
		app_note(root, "post_files", pattern, "out of memory")
		return false
	}
	cfg^ = Files_Config(S){
		handler = handler,
		name_proc = opts.name,
		folder = folder_copy,
		types = types,
		max_file = opts.max_file_bytes if opts.max_file_bytes > 0 else FILES_DEFAULT_FILE_BYTES,
		max_total = opts.max_total_bytes if opts.max_total_bytes > 0 else FILES_DEFAULT_TOTAL_BYTES,
		max_text = ono_upload.MAX_TEXT_BYTES,
		max_files = opts.max_files if opts.max_files > 0 else FILES_DEFAULT_MAX_FILES,
	}
	upload_cfg, uerr := new(Upload_Route(S), env.allocator)
	if uerr != nil {
		app_note(root, "post_files", pattern, "out of memory")
		return false
	}
	upload_cfg^ = Upload_Route(S){
		callbacks = Upload(S){begin = files_begin, piece = files_piece, end = files_end, cut = files_cut, drain = files_drain},
	}
	entries := make([dynamic]Chain_Entry(S), 0, 1, env.allocator)
	if _, aerr := append(&entries, Chain_Entry(S){run = files_attach_run, data = rawptr(cfg)}); aerr != nil {
		app_note(root, "post_files", pattern, "out of memory")
		return false
	}
	if _, aerr := append(&root.mw_items, Mw_Item(S){entries = entries[:]}); aerr != nil {
		app_note(root, "post_files", pattern, "out of memory")
		return false
	}
	attach_id := len(root.mw_items) - 1
	dummy := proc(c: ^Ctx(S)) -> Res {
		_ = c
		return nil
	}
	if !route_add(a, "POST", false, pattern, dummy, mws, "") {
		return false
	}
	_, routes, _ := route_target(root, a)
	route := &routes[len(routes) - 1]
	if !inject_at(&route.mw_ids, 0, attach_id) {
		app_note(root, "post_files", pattern, "out of memory")
		return false
	}
	route.run, route.run_data = upload_route_run, upload_cfg
	route._upload = true
	root._uploads = true
	return true
}

// files_attach_run stores the route setup on the request for the upload callbacks.
@(private)
files_attach_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	cfg := cast(^Files_Config(S))data
	if !set_value(c, Files_Cfg_Holder(S){cfg = cfg}) {
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	return next(c)
}
