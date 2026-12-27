package ono

import "core:fmt"
import "core:hash/xxhash"
import "core:strings"

// openapi serves the OpenAPI 3.1 document at path with GET. The document is built once when the app
// starts (app_compile), kept in memory and sent with an ETag, so it costs other requests nothing.
// It is made from the routes and from the text given to `describe`. mws run before the document is sent.
openapi :: proc(a: ^App($S), path: string, info: Openapi_Info, mws: ..Middleware(S)) -> bool {
	root := app_root(a)
	if root == nil || a._bad {
		return false
	}
	if !app_writable(root, "openapi", path) {
		return false
	}
	d := docs_get(root)
	if d == nil {
		app_note(root, "openapi", path, "out of memory")
		return false
	}
	if d.has_head {
		app_note(root, "openapi", path, "openapi was called twice")
		return false
	}
	// On a group the route has the prefix in front, and so does the path that stays out of the document.
	final_path := path
	builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 {
		builder = strings.builder_make(root.allocator)
		final_path, joined = join_group_pattern(a.prefix, path, &builder)
	}
	defer if joined {
		strings.builder_destroy(&builder)
	}
	pinfo, perr := validate_pattern(final_path)
	if perr != .None || pinfo.slots > 0 {
		app_note(root, "openapi", final_path, "the path must be a plain absolute path with no parameters")
		return false
	}
	if reason := head_render(&d.head, info); len(reason) > 0 {
		head_destroy(&d.head)
		head_init(&d.head, d.allocator)
		app_note(root, "openapi", path, reason)
		return false
	}
	// The document lists the routes of the app, not of a host, so only an app route has to hide itself.
	if a._host == 0 {
		sp, ok := blob_put(&d.blob, final_path)
		if !ok {
			app_note(root, "openapi", final_path, "out of memory")
			return false
		}
		d.doc_path = sp
	}
	d.has_head = true
	handler := proc(c: ^Ctx(S)) -> Res {
		return openapi_answer(c)
	}
	return route_add(a, "GET", false, path, handler, mws, "")
}

// openapi_json returns the document for info as text that the caller frees, for a file or a test.
// It is the text that `openapi` serves when it gets the same info. It returns false, and notes the
// problem for app_error, when a described route does not exist or the info is not valid.
@(require_results)
openapi_json :: proc(a: ^App($S), info: Openapi_Info, allocator := context.allocator) -> (doc: string, ok: bool) {
	root := app_root(a)
	if root == nil {
		return "", false
	}
	d := docs_get(root)
	if d == nil {
		return "", false
	}
	head: Doc_Head
	head_init(&head, d.allocator)
	defer head_destroy(&head)
	if reason := head_render(&head, info); len(reason) > 0 {
		app_note(root, "openapi", info.title, reason)
		return "", false
	}
	out := make([dynamic]u8, 0, 0, allocator)
	f: Fail
	if !docs_build(d, &head, root.router.defs[:], &out, &f) {
		delete(out)
		openapi_note_fail(root, &f)
		return "", false
	}
	return string(out[:]), true
}

@(private)
openapi_note_fail :: proc(root: ^App($S), f: ^Fail) {
	if f.n > 0 {
		app_note(root, "describe", string(f.subject[:f.n]), f.reason)
	} else {
		app_note(root, "openapi", "document", f.reason)
	}
}

// openapi_compile checks the described routes and builds the served document. It runs in app_compile.
// It returns false only when memory ran out; a problem of the text is noted for app_error.
@(private)
openapi_compile :: proc(root: ^App($S)) -> bool {
	d := root._docs
	if d == nil {
		return true
	}
	f: Fail
	if !d.has_head {
		if !docs_check(d, nil, root.router.defs[:], &f) {
			openapi_note_fail(root, &f)
		}
		return true
	}
	out := make([dynamic]u8, 0, 0, d.allocator)
	if !docs_build(d, &d.head, root.router.defs[:], &out, &f) {
		delete(out)
		openapi_note_fail(root, &f)
		return f.reason != "out of memory"
	}
	if d.text != nil {
		delete(d.text, d.allocator)
	}
	d.text = out[:]
	fmt.bprintf(d.etag[:], "\"%016x\"", xxhash.XXH3_64_default(d.text))
	return true
}

// etag_matches tells whether an If-None-Match value names the etag, or is `*`. Weak marks are ignored.
@(private)
etag_matches :: proc(value, etag: string) -> bool {
	rest := value
	for part in strings.split_iterator(&rest, ",") {
		item := strings.trim_space(part)
		item = strings.trim_prefix(item, "W/")
		if item == "*" || item == etag {
			return true
		}
	}
	return false
}

// openapi_answer sends the built document, or 304 when the client has it.
@(private)
openapi_answer :: proc(c: ^Ctx($S)) -> Res {
	root := c._root
	if root == nil || root._docs == nil || root._docs.text == nil {
		return text(404, "Not Found\n")
	}
	d := root._docs
	tag := string(d.etag[:])
	_ = header(c, "ETag", tag)
	_ = header(c, "Cache-Control", "no-cache")
	if etag_matches(req_header(c, "If-None-Match"), tag) {
		return empty(304)
	}
	return bytes(200, "application/json", d.text)
}
