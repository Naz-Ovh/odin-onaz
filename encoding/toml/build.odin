// Stack-based TOML Document builder matching emit's formatting rules (arrays
// of tables auto-promote to [[section]] when the first element is a table, or
// stay inline with builder_open_inline_array). Ported from teptris/build.c.
package toml

BUILDER_MAX_DEPTH :: DEFAULT_MAX_DEPTH

@(private)
Arr_Nature :: enum u8 {
	Undecided = 0,
	Inline,
	Aot_Sections,
}

@(private)
Builder_Frame :: struct {
	node:     ^Node,
	is_array: bool,
	nature:   Arr_Nature,
}

// Builder constructs an arena-backed TOML Document procedurally.
Builder :: struct {
	doc:     Document,
	has_doc: bool,
	stack:   [BUILDER_MAX_DEPTH]Builder_Frame,
	depth:   int,
}

@(private, require_results)
datetime_valid :: proc(kind: Kind, dt: Datetime) -> bool {
	if dt.hour > 23 || dt.minute > 59 || dt.second > 60 ||
	   dt.nanosecond > 999_999_999 ||
	   dt.offset_seconds < -86399 || dt.offset_seconds > 86399 {
		return false
	}
	if kind == .Time_Local {
		return dt.year == 0 && dt.month == 0 && dt.day == 0 && dt.offset_seconds == 0
	}
	if dt.year < 0 || dt.year > 9999 || dt.month < 1 || dt.month > 12 {
		return false
	}
	dim := days_in_month(dt.year, dt.month)
	if dt.day < 1 || dt.day > dim {
		return false
	}
	if kind == .Date_Local && (dt.hour != 0 || dt.minute != 0 || dt.second != 0 || dt.nanosecond != 0) {
		return false
	}
	if kind != .Datetime_Offset && dt.offset_seconds != 0 {
		return false
	}
	return true
}

@(private, require_results)
builder_attach :: proc(b: ^Builder, key: string, element_is_table: bool, n: ^Node) -> Status {
	f := &b.stack[b.depth]
	if f.is_array {
		if element_is_table {
			if f.nature == .Undecided {
				f.nature = .Aot_Sections
				f.node.flags += {.Aot}
			}
		} else if f.nature == .Aot_Sections {
			return .Err_Arg
		} else if f.nature == .Undecided {
			f.nature = .Inline
		}
		return dom_array_push(&b.doc, f.node, n)
	}
	kcopy, aok := arena_copy_str(&b.doc.arena, key)
	if !aok {
		return .Err_Alloc
	}
	h := key_hash(kcopy)
	existing, slot := dom_table_probe_slot(f.node, h, kcopy)
	if existing != nil {
		return .Err_Arg
	}
	return dom_table_insert_slot(&b.doc, f.node, kcopy, h, n, slot)
}

@(private, require_results)
builder_put_scalar :: proc(b: ^Builder, key: string, kind: Kind) -> (^Node, Status) {
	if b == nil || !b.has_doc {
		return nil, .Err_State
	}
	n, aok := dom_new_node(&b.doc, kind)
	if !aok {
		return nil, .Err_Alloc
	}
	st := builder_attach(b, key, false, n)
	if st != .Ok {
		return nil, st
	}
	return n, .Ok
}

@(private, require_results)
builder_push_container :: proc(b: ^Builder, key: string, n: ^Node, is_array: bool) -> Status {
	st := builder_attach(b, key, !is_array, n)
	if st != .Ok {
		return st
	}
	if b.depth + 1 >= BUILDER_MAX_DEPTH {
		return .Err_Depth
	}
	b.depth += 1
	b.stack[b.depth] = Builder_Frame{
		node     = n,
		is_array = is_array,
		nature   = .Undecided,
	}
	return .Ok
}

// builder_init initializes b with an empty root table backed by allocator.
@(require_results)
builder_init :: proc(b: ^Builder, allocator := context.allocator) -> Status {
	if b == nil {
		return .Err_Arg
	}
	b^ = {}
	arena_init(&b.doc.arena, allocator)
	b.doc.max_depth = BUILDER_MAX_DEPTH
	root, ok := dom_new_table(&b.doc, {.Explicit})
	if !ok {
		arena_destroy(&b.doc.arena)
		return .Err_Alloc
	}
	b.doc.root = root
	b.has_doc = true
	b.stack[0] = Builder_Frame{node = root}
	b.depth = 0
	return .Ok
}

// builder_destroy frees any unfinished document state owned by b.
builder_destroy :: proc(b: ^Builder) {
	if b == nil {
		return
	}
	if b.has_doc {
		document_destroy(&b.doc)
	}
	b^ = {}
}

@(require_results)
builder_put_string :: proc(b: ^Builder, key, val: string) -> Status {
	n, st := builder_put_scalar(b, key, .String)
	if st != .Ok {
		return st
	}
	vcopy, ok := arena_copy_str(&b.doc.arena, val)
	if !ok {
		return .Err_Alloc
	}
	n.str = vcopy
	return .Ok
}

@(require_results)
builder_put_int :: proc(b: ^Builder, key: string, val: i64) -> Status {
	n, st := builder_put_scalar(b, key, .Integer)
	if st != .Ok {
		return st
	}
	n.i = val
	return .Ok
}

@(require_results)
builder_put_float :: proc(b: ^Builder, key: string, val: f64) -> Status {
	n, st := builder_put_scalar(b, key, .Float)
	if st != .Ok {
		return st
	}
	n.f = val
	return .Ok
}

@(require_results)
builder_put_bool :: proc(b: ^Builder, key: string, val: bool) -> Status {
	n, st := builder_put_scalar(b, key, .Boolean)
	if st != .Ok {
		return st
	}
	n.b = val
	return .Ok
}

@(require_results)
builder_put_datetime :: proc(b: ^Builder, key: string, kind: Kind, dt: Datetime) -> Status {
	if b == nil || !b.has_doc {
		return .Err_State
	}
	#partial switch kind {
	case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
	case:
		return .Err_Arg
	}
	if !datetime_valid(kind, dt) {
		return .Err_Arg
	}
	n, st := builder_put_scalar(b, key, kind)
	if st != .Ok {
		return st
	}
	n.dt = dt
	return .Ok
}

@(require_results)
builder_open_table :: proc(b: ^Builder, key: string) -> Status {
	if b == nil || !b.has_doc {
		return .Err_State
	}
	f := &b.stack[b.depth]
	flags := Node_Flags{.Explicit}
	if f.is_array {
		if f.nature == .Inline {
			flags = {.Inline}
		}
	} else if .Inline in f.node.flags {
		flags = {.Inline}
	}
	t, ok := dom_new_table(&b.doc, flags)
	if !ok {
		return .Err_Alloc
	}
	return builder_push_container(b, key, t, false)
}

@(require_results)
builder_open_array :: proc(b: ^Builder, key: string) -> Status {
	if b == nil || !b.has_doc {
		return .Err_State
	}
	a, ok := dom_new_array(&b.doc)
	if !ok {
		return .Err_Alloc
	}
	st := builder_push_container(b, key, a, true)
	if st != .Ok {
		return st
	}
	parent := &b.stack[b.depth - 1]
	in_inline := (parent.is_array && parent.nature == .Inline) || (!parent.is_array && (.Inline in parent.node.flags))
	if in_inline {
		b.stack[b.depth].nature = .Inline
	}
	return .Ok
}

@(require_results)
builder_open_inline_array :: proc(b: ^Builder, key: string) -> Status {
	if b == nil || !b.has_doc {
		return .Err_State
	}
	a, ok := dom_new_array(&b.doc)
	if !ok {
		return .Err_Alloc
	}
	st := builder_push_container(b, key, a, true)
	if st != .Ok {
		return st
	}
	b.stack[b.depth].nature = .Inline
	return .Ok
}

@(require_results)
builder_close :: proc(b: ^Builder) -> Status {
	if b == nil || !b.has_doc || b.depth == 0 {
		return .Err_State
	}
	b.depth -= 1
	return .Ok
}

// builder_finish transfers ownership of the built Document to the caller.
@(require_results)
builder_finish :: proc(b: ^Builder) -> (Document, Status) {
	if b == nil || !b.has_doc {
		return {}, .Err_State
	}
	if b.depth != 0 {
		return {}, .Err_State
	}
	doc := b.doc
	b.doc = {}
	b.has_doc = false
	return doc, .Ok
}
