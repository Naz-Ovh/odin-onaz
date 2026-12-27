package ono

import "core:fmt"
import "core:hash/xxhash"
import "core:mem"
import "core:strings"
import oa_core "onaz:ono/middleware/openapi"

// The types of the OpenAPI text, from onaz:ono/middleware/openapi.
Answer_Doc :: oa_core.Answer_Doc
Route_Doc :: oa_core.Route_Doc
Security_Kind :: oa_core.Security_Kind
Security_Doc :: oa_core.Security_Doc
Openapi_Info :: oa_core.Openapi_Info

// openapi serves the OpenAPI 3.1 document at path with GET. The document is built once when the app
// starts (app_compile), kept in memory and sent with an ETag, so it costs other requests nothing.
// It is made from the routes and from the text given to `describe`. mws run before the document is sent.
// Fails: false for a nil app, a bad or parameterized path, a second call, bad info, or after start.
// Memory: path and info texts are copied into the app. See: describe, openapi_json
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
	if reason := oa_core.head_render(&d.head, info); len(reason) > 0 {
		oa_core.head_destroy(&d.head)
		oa_core.head_init(&d.head, d.allocator)
		app_note(root, "openapi", path, reason)
		return false
	}
	// The document lists the routes of the app, not of a host, so only an app route has to hide itself.
	if a._host == 0 {
		sp, ok := oa_core.blob_put(&d.blob, final_path)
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
	head: oa_core.Doc_Head
	oa_core.head_init(&head, d.allocator)
	defer oa_core.head_destroy(&head)
	if reason := oa_core.head_render(&head, info); len(reason) > 0 {
		app_note(root, "openapi", info.title, reason)
		return "", false
	}
	out := make([dynamic]u8, 0, 0, allocator)
	f: oa_core.Fail
	if !oa_core.docs_build(d, &head, root.router.defs[:], &out, &f) {
		delete(out)
		openapi_note_fail(root, &f)
		return "", false
	}
	return string(out[:]), true
}

@(private)
openapi_note_fail :: proc(root: ^App($S), f: ^oa_core.Fail) {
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
	f: oa_core.Fail
	if !d.has_head {
		if !oa_core.docs_check(d, nil, root.router.defs[:], &f) {
			openapi_note_fail(root, &f)
		}
		return true
	}
	out := make([dynamic]u8, 0, 0, d.allocator)
	if !oa_core.docs_build(d, &d.head, root.router.defs[:], &out, &f) {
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

// describe adds the OpenAPI text of one route. The pattern is the one of the route, and on a group it
// is joined with the prefix as for the route. A problem (an unknown method or pattern, a route
// described twice, an id used twice, a param that the pattern has not) is noted for app_error.
// All text and rules are copied, so the rules may live on the stack. A route that does not exist is found at start.
// Fails: false for a nil app, a host view, or after start. See: openapi, Route_Doc
describe :: proc(a: ^App($S), method, pattern: string, doc: Route_Doc) -> bool {
	root := app_root(a)
	if root == nil || a._bad {
		return false
	}
	if !app_writable(root, "describe", pattern) {
		return false
	}
	final_pattern := pattern
	builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 {
		builder = strings.builder_make(root.allocator)
		final_pattern, joined = join_group_pattern(a.prefix, pattern, &builder)
	}
	defer if joined {
		strings.builder_destroy(&builder)
	}
	label_buf: [200]u8
	label := fmt.bprintf(label_buf[:], "%s %s", method, final_pattern)
	if a._host > 0 {
		app_note(root, "describe", label, "routes of a host are not part of the OpenAPI document")
		return false
	}
	d := docs_get(root)
	if d == nil {
		app_note(root, "describe", label, "out of memory")
		return false
	}
	if reason := oa_core.docs_add(d, method, final_pattern, doc); len(reason) > 0 {
		app_note(root, "describe", label, reason)
		return false
	}
	return true
}

// docs_get returns the documents of the app, made on first use. It returns nil when memory runs out.
@(private)
docs_get :: proc(root: ^App($S)) -> ^oa_core.Openapi_Docs {
	if root._docs != nil {
		return root._docs
	}
	alloc := root.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	d, err := new(oa_core.Openapi_Docs, alloc)
	if err != nil {
		return nil
	}
	d.allocator = alloc
	// Arrays with no capacity only carry the allocator: a failed allocation shows at the first append.
	d.blob = make([dynamic]u8, 0, 0, alloc)
	d.entries = make([dynamic]oa_core.Doc_Entry, 0, 0, alloc)
	d.params = make([dynamic]oa_core.Doc_Param, 0, 0, alloc)
	d.answers = make([dynamic]oa_core.Doc_Answer, 0, 0, alloc)
	d.names = make([dynamic]oa_core.Span, 0, 0, alloc)
	oa_core.head_init(&d.head, alloc)
	root._docs = d
	return d
}

// openapi_destroy frees the documents of the app.
@(private)
openapi_destroy :: proc(root: ^App($S), alloc: mem.Allocator) {
	d := root._docs
	if d == nil {
		return
	}
	delete(d.blob)
	delete(d.entries)
	delete(d.params)
	delete(d.answers)
	delete(d.names)
	oa_core.head_destroy(&d.head)
	if d.text != nil {
		delete(d.text, d.allocator)
	}
	free(d, alloc)
	root._docs = nil
}
