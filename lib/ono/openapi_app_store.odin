package ono

import "core:mem"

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
