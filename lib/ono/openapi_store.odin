package ono

import "core:mem"

// ETAG_LEN is the size of a quoted 64-bit hash in hex: two quotes and 16 digits.
@(private)
ETAG_LEN :: 18

// Span is a piece of a blob: all text of the documents lives in one byte array, so it is a flat layout.
@(private)
Span :: struct {
	off, len: u32,
}

@(private)
Pool_Range :: struct {
	first, count: u32,
}

@(private)
Param_Place :: enum u8 {
	Path,
	Query,
	Header,
}

// Doc_Param is one described parameter. schema is the JSON schema of the value.
@(private)
Doc_Param :: struct {
	place:    Param_Place,
	required: bool,
	name:     Span,
	schema:   Span,
	note:     Span, // Rules the schema cannot say, in words.
}

// Doc_Answer is one described answer. schema is empty when the answer has no body.
@(private)
Doc_Answer :: struct {
	status:       u16,
	description:  Span,
	content_type: Span,
	schema:       Span,
}

// Doc_Entry is the stored text of one describe call.
@(private)
Doc_Entry :: struct {
	bit:           u8, // Router_Method of the method.
	pattern:       Span,
	id:            Span,
	summary:       Span,
	description:   Span,
	tags:          Span, // A JSON array of texts, or empty.
	deprecated:    bool,
	hidden:        bool,
	params:        Pool_Range,
	answers:       Pool_Range,
	security:      Pool_Range,
	body:          Span, // The JSON schema of the body, or empty.
	body_type:     Span,
	body_note:     Span,
	body_optional: bool,
}

// Doc_Head is the head of a document, already written as JSON: the info object, the servers
// array and the security schemes object. names are the security names in order.
@(private)
Doc_Head :: struct {
	blob:                [dynamic]u8,
	info, servers:       Span,
	schemes:             Span,
	names:               [dynamic]Span,
	include_undescribed: bool,
}

// Openapi_Docs holds everything that describe and openapi were told, and the built document.
@(private)
Openapi_Docs :: struct {
	allocator: mem.Allocator,
	blob:      [dynamic]u8,
	entries:   [dynamic]Doc_Entry,
	params:    [dynamic]Doc_Param,
	answers:   [dynamic]Doc_Answer,
	names:     [dynamic]Span, // Security names of the routes.
	head:      Doc_Head,
	has_head:  bool,
	doc_path:  Span, // The path of the document route, which stays out of the document.
	text:      []u8, // The built document, or nil.
	etag:      [ETAG_LEN]u8,
}

// Docs_Mark is the size of every pool, to cut them back when one describe call fails.
@(private)
Docs_Mark :: struct {
	blob, entries, params, answers, names: int,
}

@(private)
docs_mark :: proc(d: ^Openapi_Docs) -> Docs_Mark {
	return {len(d.blob), len(d.entries), len(d.params), len(d.answers), len(d.names)}
}

@(private)
docs_rollback :: proc(d: ^Openapi_Docs, m: Docs_Mark) {
	resize(&d.blob, m.blob)
	resize(&d.entries, m.entries)
	resize(&d.params, m.params)
	resize(&d.answers, m.answers)
	resize(&d.names, m.names)
}

// blob_put appends text and returns where it is. It fails when the blob would pass 4 GiB or memory runs out.
@(private)
blob_put :: proc(blob: ^[dynamic]u8, text: string) -> (sp: Span, ok: bool) {
	if len(blob^) + len(text) > int(max(u32)) {
		return {}, false
	}
	sp = Span{u32(len(blob^)), u32(len(text))}
	if _, err := append_string(blob, text); err != nil {
		return {}, false
	}
	return sp, true
}

// span_str returns the text of a span. It is valid until the blob grows.
@(private)
span_str :: proc(blob: []u8, sp: Span) -> string {
	return string(blob[sp.off:sp.off + sp.len])
}

// docs_get returns the documents of the app, made on first use. It returns nil when memory runs out.
@(private)
docs_get :: proc(root: ^App($S)) -> ^Openapi_Docs {
	if root._docs != nil {
		return root._docs
	}
	alloc := root.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	d, err := new(Openapi_Docs, alloc)
	if err != nil {
		return nil
	}
	d.allocator = alloc
	// Arrays with no capacity only carry the allocator: a failed allocation shows at the first append.
	d.blob = make([dynamic]u8, 0, 0, alloc)
	d.entries = make([dynamic]Doc_Entry, 0, 0, alloc)
	d.params = make([dynamic]Doc_Param, 0, 0, alloc)
	d.answers = make([dynamic]Doc_Answer, 0, 0, alloc)
	d.names = make([dynamic]Span, 0, 0, alloc)
	head_init(&d.head, alloc)
	root._docs = d
	return d
}

@(private)
head_init :: proc(h: ^Doc_Head, alloc: mem.Allocator) {
	h.blob = make([dynamic]u8, 0, 0, alloc)
	h.names = make([dynamic]Span, 0, 0, alloc)
}

// put_str appends text to out. A failed allocation clears ok, and ok is never set again.
@(private)
put_str :: proc(out: ^[dynamic]u8, text: string, ok: ^bool) {
	if _, err := append_string(out, text); err != nil {
		ok^ = false
	}
}

@(private)
put_chr :: proc(out: ^[dynamic]u8, c: u8, ok: ^bool) {
	if _, err := append_elem(out, c); err != nil {
		ok^ = false
	}
}

@(private)
head_destroy :: proc(h: ^Doc_Head) {
	delete(h.blob)
	delete(h.names)
	h^ = {}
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
	head_destroy(&d.head)
	if d.text != nil {
		delete(d.text, d.allocator)
	}
	free(d, alloc)
	root._docs = nil
}
