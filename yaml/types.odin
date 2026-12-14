// Public DOM types, error reporting, destruction helpers, and typed
// accessors for onaz:yaml (YAML 1.2 Core Schema).
package yaml

import "base:runtime"

Error_Kind :: enum u8 {
	None = 0,
	Alloc_Failed,
	Io_Failed,
	Bad_Utf8,
	Unexpected_Tab,
	Unclosed_Quote,
	Bad_Escape,
	Bad_Indent,
	Unexpected_Token,
	Unknown_Alias,
	Cyclic_Alias,
	Bad_Block_Header,
	Bad_Anchor,
	Nesting_Limit,
}

Mark :: struct {
	line:   int,
	col:    int,
	offset: int,
}

Error :: struct {
	kind:    Error_Kind,
	mark:    Mark,
	message: string,
}

Scalar_Style :: enum u8 {
	Plain,
	Single_Quoted,
	Double_Quoted,
	Literal,
	Folded,
}

Node_Kind :: enum u8 {
	Null,
	Bool,
	Int,
	Float,
	String,
	Sequence,
	Mapping,
}

Map_Entry :: struct {
	key:   ^Node,
	value: ^Node,
}

Node :: struct {
	kind:   Node_Kind,
	mark:   Mark,
	tag:    string,
	anchor: string,
	style:  Scalar_Style,
	bval:   bool,
	ival:   i64,
	fval:   f64,
	sval:   string,
	seq:    []^Node,
	pairs:  []Map_Entry,
}

Document :: struct {
	root:      ^Node,
	allocator: runtime.Allocator,
}

Stream :: struct {
	docs:      []Document,
	allocator: runtime.Allocator,
}

// document_destroy recursively frees all nodes, strings, and slices in doc.
document_destroy :: proc(doc: ^Document) {
	if doc == nil {
		return
	}
	if doc.root != nil {
		node_destroy(doc.root, doc.allocator)
	}
	doc^ = {}
}

// stream_destroy frees every document inside a parsed YAML stream.
stream_destroy :: proc(s: ^Stream) {
	if s == nil {
		return
	}
	for i in 0 ..< len(s.docs) {
		document_destroy(&s.docs[i])
	}
	if s.docs != nil {
		delete(s.docs, s.allocator)
	}
	s^ = {}
}

@(private)
node_destroy :: proc(n: ^Node, alloc: runtime.Allocator) {
	if n == nil {
		return
	}
	if len(n.tag) > 0 {
		delete(n.tag, alloc)
	}
	if len(n.anchor) > 0 {
		delete(n.anchor, alloc)
	}
	if len(n.sval) > 0 {
		delete(n.sval, alloc)
	}
	for ch in n.seq {
		node_destroy(ch, alloc)
	}
	if n.seq != nil {
		delete(n.seq, alloc)
	}
	for p in n.pairs {
		node_destroy(p.key, alloc)
		node_destroy(p.value, alloc)
	}
	if n.pairs != nil {
		delete(n.pairs, alloc)
	}
	free(n, alloc)
}

// map_get returns the value node for key in a mapping node, or nil if absent.
@(require_results)
map_get :: proc(n: ^Node, key: string) -> ^Node {
	if n == nil || n.kind != .Mapping {
		return nil
	}
	for p in n.pairs {
		if p.key != nil && p.key.kind == .String && p.key.sval == key {
			return p.value
		}
	}
	return nil
}

@(require_results)
as_string :: proc(n: ^Node) -> (string, bool) {
	if n == nil || n.kind != .String {
		return "", false
	}
	return n.sval, true
}

@(require_results)
as_bool :: proc(n: ^Node) -> (bool, bool) {
	if n == nil || n.kind != .Bool {
		return false, false
	}
	return n.bval, true
}

@(require_results)
as_int :: proc(n: ^Node) -> (i64, bool) {
	if n == nil || n.kind != .Int {
		return 0, false
	}
	return n.ival, true
}

@(require_results)
as_float :: proc(n: ^Node) -> (f64, bool) {
	if n == nil {
		return 0, false
	}
	if n.kind == .Float {
		return n.fval, true
	}
	if n.kind == .Int {
		return f64(n.ival), true
	}
	return 0, false
}

@(require_results)
as_seq :: proc(n: ^Node) -> ([]^Node, bool) {
	if n == nil || n.kind != .Sequence {
		return nil, false
	}
	return n.seq, true
}

@(require_results)
as_map :: proc(n: ^Node) -> ([]Map_Entry, bool) {
	if n == nil || n.kind != .Mapping {
		return nil, false
	}
	return n.pairs, true
}
