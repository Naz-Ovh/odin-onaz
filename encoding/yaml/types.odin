// Core types, chunked node pool, and document/stream lifecycle for onaz:encoding/yaml.
// Ported from cyaml (MIT License, Copyright (c) 2025 Andrew Sampson) to pure,
// platform-independent Odin.
package yaml

import "base:runtime"

POOL_CHUNK_SIZE :: 64
MAX_TAG_DIRECTIVES :: 8
SEQ_INIT_CAP :: 8
MAP_INIT_CAP :: 8
EMIT_INIT_CAP :: 256
DEFAULT_MAX_DEPTH :: 1000
DEFAULT_MAX_ALIAS_NODES :: 1_000_000

// Node_Kind identifies the structural category of a YAML node.
Node_Kind :: enum u8 {
	None = 0,
	Null,
	Scalar,
	Seq,
	Map,
	Alias,
}

// Scalar_Style identifies how a scalar was or should be written in YAML.
Scalar_Style :: enum u8 {
	Plain = 0,
	Single,
	Double,
	Literal,
	Folded,
}

// Coll_Style identifies block vs. flow collection formatting.
Coll_Style :: enum u8 {
	Block = 0,
	Flow,
}

// Chomp specifies trailing newline handling for literal/folded block scalars.
Chomp :: enum u8 {
	Clip = 0,
	Strip,
	Keep,
}

// Spec_Version selects the target YAML specification version.
Spec_Version :: enum u8 {
	Auto = 0,
	V1_1,
	V1_2,
	V1_3,
}

// Scalar_Flag represents per-scalar parser flags.
Scalar_Flag :: enum u8 {
	Explicit_Empty,
}

Scalar_Flags :: bit_set[Scalar_Flag; u8]

// Scalar_Kind represents the resolved YAML 1.2 Core Schema value type.
Scalar_Kind :: enum u8 {
	Null = 0,
	Bool,
	Int,
	Float,
	String,
}

// Doc_Flag records document-level markers and directive state.
Doc_Flag :: enum u8 {
	Doc_Start,
	Doc_End,
	Has_Directive,
	Doc_Tab_Sep,
	Has_Yaml_Directive,
}

Doc_Flags :: bit_set[Doc_Flag; u8]

// Doc_Mode distinguishes borrowed-source parsed docs from owned-buffer built docs.
Doc_Mode :: enum u8 {
	Parsing = 0,
	Building,
}

// Error_Code enumerates YAML parse, compose, and emit failure reasons.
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

// Span is a zero-copy byte range and 1-based source location into document text.
Span :: struct {
	off:        u32,
	len:        u32,
	start_line: u32,
	start_col:  u32,
	end_line:   u32,
	end_col:    u32,
}

// Pair stores a key/value entry inside a mapping node.
Pair :: struct {
	key: ^Node,
	val: ^Node,
}

// Node represents a single parsed or programmatically constructed YAML value.
Node :: struct {
	kind:            Node_Kind,
	style:           Scalar_Style,
	coll:            Coll_Style,
	chomp:           Chomp,
	indent:          u8,
	leading_breaks:  u8,
	trailing_breaks: u8,
	scalar_flags:    Scalar_Flags,
	span:            Span,
	tag:             Span,
	anchor:          Span,
	seq:             [dynamic]^Node,
	map_pairs:       [dynamic]Pair,
	alias_target:    ^Node,
}

// Tag_Directive maps a YAML %TAG handle (e.g. "!") to its prefix URI.
Tag_Directive :: struct {
	handle: Span,
	prefix: Span,
}

// Node_Pool stores nodes in fixed-size chunks so node pointers remain stable.
Node_Pool :: struct {
	chunks: [dynamic][]Node,
	count:  u32,
}

// Version_Tag holds major/minor numbers from a %YAML directive.
Version_Tag :: struct {
	major: u8,
	minor: u8,
}

// Document holds a single YAML document, its node pool, and source buffer.
Document :: struct {
	mode:         Doc_Mode,
	borrowed_src: string,
	owned_src:    [dynamic]u8,
	root:         ^Node,
	pool:         Node_Pool,
	version:      Version_Tag,
	tags:         [MAX_TAG_DIRECTIVES]Tag_Directive,
	tag_count:    u8,
	flags:        Doc_Flags,
	comments:        [dynamic]Span,
	max_alias_nodes: u32,
	allocator:       runtime.Allocator,
}

// Stream holds one or more YAML documents sharing a source string.
Stream :: struct {
	src:       string,
	docs:      [dynamic]Document,
	allocator: runtime.Allocator,
}

// Error describes a parse/compose failure with byte/line/col location and message.
Error :: struct {
	code: Error_Code,
	span: Span,
	msg:  string,
}

// Parse_Opts configures parser and composer behavior.
Parse_Opts :: struct {
	dup_keys:          bool,
	preserve_comments: bool,
	max_depth:         u32,
	max_size:          u32,
	max_alias_nodes:   u32,
	spec:              Spec_Version,
}

OPTS_DEFAULT :: Parse_Opts{
	dup_keys          = false,
	preserve_comments = false,
	max_depth         = DEFAULT_MAX_DEPTH,
	max_size          = 0,
	max_alias_nodes   = DEFAULT_MAX_ALIAS_NODES,
	spec              = .Auto,
}

// Emit_Opts configures YAML emission formatting.
Emit_Opts :: struct {
	indent:            u8,
	width:             u8,
	doc_start:         bool,
	doc_end:           bool,
	preserve_comments: bool,
	preserve_style:    bool,
	style:             Scalar_Style,
	coll:              Coll_Style,
}

EMIT_DEFAULT :: Emit_Opts{
	indent            = 2,
	width             = 80,
	doc_start         = false,
	doc_end           = false,
	preserve_comments = false,
	preserve_style    = false,
	style             = .Plain,
	coll              = .Block,
}

DUMP_DEFAULT :: Emit_Opts{
	indent            = 2,
	width             = 0,
	doc_start         = false,
	doc_end           = false,
	preserve_comments = false,
	preserve_style    = false,
	style             = .Plain,
	coll              = .Block,
}

@(require_results)
doc_alloc :: proc(doc: ^Document) -> runtime.Allocator {
	if doc != nil && doc.allocator.procedure != nil {
		return doc.allocator
	}
	return context.allocator
}

// pool_alloc allocates one zero-initialized Node from doc's chunked pool.
@(require_results)
pool_alloc :: proc(doc: ^Document) -> (^Node, bool) {
	if doc == nil {
		return nil, false
	}
	alloc := doc_alloc(doc)
	if doc.allocator.procedure == nil {
		doc.allocator = alloc
	}
	chunk_idx := int(doc.pool.count / POOL_CHUNK_SIZE)
	node_idx := int(doc.pool.count % POOL_CHUNK_SIZE)

	if chunk_idx >= len(doc.pool.chunks) {
		if doc.pool.chunks.allocator.procedure == nil {
			chunks, merr := make([dynamic][]Node, 0, 4, alloc)
			if merr != nil {
				return nil, false
			}
			doc.pool.chunks = chunks
		}
		chunk, cerr := make([]Node, POOL_CHUNK_SIZE, alloc)
		if cerr != nil {
			return nil, false
		}
		if _, aerr := append(&doc.pool.chunks, chunk); aerr != nil {
			delete(chunk, alloc)
			return nil, false
		}
	}

	n := &doc.pool.chunks[chunk_idx][node_idx]
	doc.pool.count += 1
	return n, true
}

// doc_src returns the underlying UTF-8 source buffer for doc (parsed or built).
@(require_results)
doc_src :: proc(doc: ^Document) -> string {
	if doc == nil {
		return ""
	}
	if doc.mode == .Parsing {
		return doc.borrowed_src
	}
	return string(doc.owned_src[:])
}

// span_slice returns the substring of doc referenced by s, or "" if out of range.
@(require_results)
span_slice :: proc(doc: ^Document, s: Span) -> string {
	src := doc_src(doc)
	if s.len == 0 {
		return ""
	}
	start := int(s.off)
	end := start + int(s.len)
	if start < 0 || end > len(src) || start > end {
		return ""
	}
	return src[start:end]
}

// doc_append_src appends str to a .Building document buffer and returns its offset.
@(require_results)
doc_append_src :: proc(doc: ^Document, str: string) -> (off: u32, ok: bool) {
	if doc == nil || doc.mode != .Building {
		return 0, false
	}
	alloc := doc_alloc(doc)
	if doc.owned_src.allocator.procedure == nil {
		buf, merr := make([dynamic]u8, 0, 256, alloc)
		if merr != nil {
			return 0, false
		}
		doc.owned_src = buf
	}
	if u64(len(doc.owned_src)) + u64(len(str)) > u64(max(u32)) {
		return 0, false
	}
	off = u32(len(doc.owned_src))
	if len(str) > 0 {
		if _, aerr := append(&doc.owned_src, ..transmute([]u8)str); aerr != nil {
			return 0, false
		}
	}
	return off, true
}

// document_destroy frees all pool nodes, collections, comments, and owned buffers.
document_destroy :: proc(doc: ^Document) {
	if doc == nil {
		return
	}
	alloc := doc_alloc(doc)
	remaining := doc.pool.count
	for chunk in doc.pool.chunks {
		count_in_chunk := min(remaining, POOL_CHUNK_SIZE)
		for i in 0 ..< int(count_in_chunk) {
			n := &chunk[i]
			delete(n.seq)
			delete(n.map_pairs)
		}
		delete(chunk, alloc)
		remaining -= count_in_chunk
	}
	delete(doc.pool.chunks)
	delete(doc.owned_src)
	delete(doc.comments)
	doc^ = {}
}

// stream_destroy frees every Document owned by stream.
stream_destroy :: proc(stream: ^Stream) {
	if stream == nil {
		return
	}
	for &doc in stream.docs {
		document_destroy(&doc)
	}
	delete(stream.docs)
	stream^ = {}
}

// error_string returns a human-readable label for an Error_Code.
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
