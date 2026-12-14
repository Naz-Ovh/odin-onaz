// Core types, flat node storage, and tree lifecycle for onaz:encoding/yaml.
// Design follows rapidyaml (MIT, Copyright (c) biojppm): one flat node array,
// zero-copy scalar views, no token queue, explicit state stack.
package yaml

import "base:runtime"

Node_Id :: distinct u32
NO_NODE :: Node_Id(0)

DEFAULT_MAX_DEPTH :: 1000
DEFAULT_MAX_ALIAS_NODES :: 1_000_000
MAX_TAG_DIRECTIVES :: 16

// Node_Kind identifies a node's structural category. Null is an untagged,
// plain scalar in the YAML 1.2 Core Schema null set (empty, ~, null, Null, NULL).
Node_Kind :: enum u8 {
	Null = 0,
	Scalar,
	Seq,
	Map,
	Alias,
}

Chomp :: enum u8 {
	Clip = 0,
	Strip,
	Keep,
}

// Scalar_Style records how a scalar was written in YAML.
Scalar_Style :: enum u8 {
	Plain = 0,
	Single,
	Double,
	Literal,
	Folded,
}

// Node stores one value plus, for mapping entries, its key scalar. Scalars are
// views into the caller's source or into tree-owned filtered storage. For
// collections, bit 7 of style marks flow style (scalar styles occupy bits 0..2).
Node :: struct {
	key:          string,
	val:          string,
	tag:          string,
	anchor:       string,
	key_tag:      string,
	key_anchor:   string,
	parent:       Node_Id,
	first_child:  Node_Id,
	last_child:   Node_Id,
	next_sibling: Node_Id,
	alias_target: Node_Id,
	line:         u32,
	col:          u32,
	kind:         Node_Kind,
	style_bits:   u8,
	doc_index:    u16,
}

@(private, require_results)
node_val_style :: #force_inline proc(n: ^Node) -> Scalar_Style {
	return Scalar_Style(n.style_bits & 0x7)
}

@(private)
node_set_val_style :: #force_inline proc(n: ^Node, s: Scalar_Style) {
	n.style_bits = (n.style_bits & ~u8(0x7)) | (u8(s) & 0x7)
}

@(private, require_results)
node_key_style :: #force_inline proc(n: ^Node) -> Scalar_Style {
	return Scalar_Style((n.style_bits >> 3) & 0x7)
}

@(private)
node_set_key_style :: proc(n: ^Node, s: Scalar_Style) {
	n.style_bits = (n.style_bits & ~u8(0x38)) | ((u8(s) & 0x7) << 3)
}

@(private, require_results)
node_key_is_null :: proc(n: ^Node) -> bool {
	return (n.style_bits & 0x40) != 0
}

@(private)
node_set_key_null :: proc(n: ^Node, v: bool) {
	if v {
		n.style_bits |= 0x40
	} else {
		n.style_bits &= ~u8(0x40)
	}
}

@(private, require_results)
coll_is_flow :: #force_inline proc(n: ^Node) -> bool {
	return (n.style_bits & 0x80) != 0
}

@(private)
coll_set_flow :: #force_inline proc(n: ^Node, flow: bool) {
	if flow {
		n.style_bits |= 0x80
	} else {
		n.style_bits &= ~u8(0x80)
	}
}

// Scalar_Kind is the YAML 1.2 Core Schema type of a scalar value.
Scalar_Kind :: enum u8 {
	Null = 0,
	Bool,
	Int,
	Float,
	String,
}

Error_Code :: enum u8 {
	None = 0,
	No_Mem,
	Syntax,
	Eof,
	Indent,
	Escape,
	Anchor,
	Alias,
	Tag,
	Dup_Key,
	Io,
	Limit,
}

Error :: struct {
	code:   Error_Code,
	line:   u32,
	col:    u32,
	offset: u32,
	msg:    string,
}

// Parse_Opts configures parsing safety checks. OPTS_DEFAULT enables all of them.
Parse_Opts :: struct {
	allow_dup_keys: bool,
	max_depth:      u32,
	max_alias_nodes: u32,
	max_size:       u32,
}

OPTS_DEFAULT :: Parse_Opts{
	allow_dup_keys  = false,
	max_depth       = DEFAULT_MAX_DEPTH,
	max_alias_nodes = DEFAULT_MAX_ALIAS_NODES,
	max_size        = 0,
}

Tag_Directive :: struct {
	handle: string,
	prefix: string,
}

Doc_Info :: struct {
	root:           Node_Id,
	flags:          Doc_Flags,
	tags_off:       u32,
	tag_count:      u32,
	version_major:  u8,
	version_minor:  u8,
}

Doc_Flag :: enum u8 {
	Explicit_Start,
	Explicit_End,
	Has_Directive,
	Has_Yaml_Directive,
}

Doc_Flags :: bit_set[Doc_Flag; u8]

// Tree owns the flat node array, filtered scalar bytes, per-document metadata,
// and tag directives. The source string passed to parse is borrowed: all scalar
// views remain valid while both the source and the Tree are alive.
Complex_Key :: struct {
	entry: Node_Id,
	node:  Node_Id,
}

Tree :: struct {
	nodes:          [dynamic]Node,
	docs:           [dynamic]Doc_Info,
	filter_chunks:  [dynamic][]u8,
	tags:           [dynamic]Tag_Directive,
	complex_keys:   [dynamic]Complex_Key,
	allocator:      runtime.Allocator,
	max_alias_nodes: u32,
	has_alias:      bool,
	src:            string,
}

@(require_results)
tree_alloc :: proc(t: ^Tree) -> runtime.Allocator {
	if t != nil && t.allocator.procedure != nil {
		return t.allocator
	}
	return context.allocator
}

@(require_results)
node_ok :: proc(t: ^Tree, id: Node_Id) -> bool {
	return t != nil && u32(id) > 0 && int(id) < len(t.nodes)
}

@(require_results)
node_ptr :: proc(t: ^Tree, id: Node_Id) -> ^Node {
	// Callers validate id via node_ok or pass ids created by this parser.
	return &t.nodes[int(id)]
}

@(require_results)
node_kind :: proc(t: ^Tree, id: Node_Id) -> Node_Kind {
	if !node_ok(t, id) {
		return .Null
	}
	return t.nodes[int(id)].kind
}

@(require_results)
doc_count :: proc(t: ^Tree) -> int {
	return len(t.docs) if t != nil else 0
}

@(require_results)
doc_root :: proc(t: ^Tree, i: int) -> Node_Id {
	if t == nil || i < 0 || i >= len(t.docs) {
		return NO_NODE
	}
	return t.docs[i].root
}

@(require_results)
first_child :: proc(t: ^Tree, id: Node_Id) -> Node_Id {
	if !node_ok(t, id) {
		return NO_NODE
	}
	return t.nodes[int(id)].first_child
}

@(require_results)
next_sibling :: proc(t: ^Tree, id: Node_Id) -> Node_Id {
	if !node_ok(t, id) {
		return NO_NODE
	}
	return t.nodes[int(id)].next_sibling
}

@(require_results)
child_count :: proc(t: ^Tree, id: Node_Id) -> int {
	if !node_ok(t, id) {
		return 0
	}
	n := 0
	for ch := t.nodes[int(id)].first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
		n += 1
	}
	return n
}

@(require_results)
key_text :: proc(t: ^Tree, id: Node_Id) -> string {
	if !node_ok(t, id) {
		return ""
	}
	return t.nodes[int(id)].key
}

@(require_results)
val_text :: proc(t: ^Tree, id: Node_Id) -> string {
	if !node_ok(t, id) {
		return ""
	}
	return t.nodes[int(id)].val
}

@(require_results)
tag_text :: proc(t: ^Tree, id: Node_Id) -> string {
	if !node_ok(t, id) {
		return ""
	}
	return t.nodes[int(id)].tag
}

@(require_results)
anchor_text :: proc(t: ^Tree, id: Node_Id) -> string {
	if !node_ok(t, id) {
		return ""
	}
	return t.nodes[int(id)].anchor
}

@(require_results)
alias_target :: proc(t: ^Tree, id: Node_Id) -> Node_Id {
	if !node_ok(t, id) {
		return NO_NODE
	}
	return t.nodes[int(id)].alias_target
}

@(require_results)
node_pos :: proc(t: ^Tree, id: Node_Id) -> (line, col: u32) {
	if !node_ok(t, id) {
		return 0, 0
	}
	n := t.nodes[int(id)]
	return n.line, n.col
}

@(require_results)
find_key :: proc(t: ^Tree, map_id: Node_Id, key: string) -> Node_Id {
	if !node_ok(t, map_id) || t.nodes[int(map_id)].kind != .Map {
		return NO_NODE
	}
	for ch := t.nodes[int(map_id)].first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
		if t.nodes[int(ch)].key == key {
			return ch
		}
	}
	return NO_NODE
}

// tree_destroy frees everything the tree owns. The borrowed source is untouched.
tree_destroy :: proc(t: ^Tree) {
	if t == nil {
		return
	}
	alloc := tree_alloc(t)
	delete(t.nodes)
	delete(t.docs)
	for chunk in t.filter_chunks {
		delete(chunk, alloc)
	}
	delete(t.filter_chunks)
	delete(t.tags)
	delete(t.complex_keys)
	t^ = {}
}

@(require_results)
error_string :: proc(code: Error_Code) -> string {
	switch code {
	case .None:
		return "Success"
	case .No_Mem:
		return "Out of memory"
	case .Syntax:
		return "Syntax error"
	case .Eof:
		return "Unexpected end of input"
	case .Indent:
		return "Invalid indentation"
	case .Escape:
		return "Invalid escape sequence"
	case .Anchor:
		return "Invalid anchor"
	case .Alias:
		return "Undefined alias"
	case .Tag:
		return "Invalid tag"
	case .Dup_Key:
		return "Duplicate key"
	case .Io:
		return "I/O error"
	case .Limit:
		return "Limit exceeded"
	}
	return "Unknown error"
}
