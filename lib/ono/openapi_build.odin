package ono

import "core:fmt"
import "core:mem"
import vmem "core:mem/virtual"
import "core:slice"
import "core:strings"
import se "onaz:valo/schema_export"

@(private)
Allocator :: mem.Allocator

// OPENAPI_KEYS are the keys of the operations in the order of OPENAPI_ORDER.
@(private)
OPENAPI_KEYS := [len(Router_Method)]string{"get", "put", "post", "delete", "options", "head", "patch"}

// Fail says why a document was not built: a label such as "GET /users/:id" and a plain reason.
@(private)
Fail :: struct {
	subject: [200]u8,
	n:       int,
	reason:  string,
}

@(private)
fail_set :: proc(f: ^Fail, bit: u8, pattern, reason: string) {
	f.n = len(fmt.bprintf(f.subject[:], "%s %s", router_method_name(Router_Method(bit)), pattern))
	f.reason = reason
}

// OPENAPI_ORDER is the order of the operations of one path in the document.
@(private)
OPENAPI_ORDER := [len(Router_Method)]Router_Method{.Get, .Put, .Post, .Delete, .Options, .Head, .Patch}

@(private)
method_order :: proc(bit: u8) -> u8 {
	for m, i in OPENAPI_ORDER {
		if u8(m) == bit {
			return u8(i)
		}
	}
	return 0
}

// Op is one operation of the document: a route, one of its path variants and its method.
// path is the path of its shape in the document, and canon the names of the parameters there.
@(private)
Op :: struct {
	path:  string,
	shape: string, // The path with every parameter written as `{}`.
	canon: []string,
	order: u8,
	drop:  u8, // How many optional parameters this variant leaves out.
	def:   int,
	entry: int, // The index of the describe entry, or -1.
}

// op_rank puts the operations that have a describe text before the ones that have none.
@(private)
op_rank :: proc(op: Op) -> int {
	return 0 if op.entry >= 0 else 1
}

// op_less_shape orders the operations of one shape: described first, then by registration.
@(private)
op_less_shape :: proc(a, b: Op) -> bool {
	switch {
	case a.shape != b.shape:
		return a.shape < b.shape
	case op_rank(a) != op_rank(b):
		return op_rank(a) < op_rank(b)
	case a.def != b.def:
		return a.def < b.def
	case a.order != b.order:
		return a.order < b.order
	}
	return a.drop < b.drop
}

// op_less is the order of the document: by path and method; of two operations for the same
// path and method the described one, then the first registered, comes first and stays.
@(private)
op_less :: proc(a, b: Op) -> bool {
	switch {
	case a.path != b.path:
		return a.path < b.path
	case a.order != b.order:
		return a.order < b.order
	case op_rank(a) != op_rank(b):
		return op_rank(a) < op_rank(b)
	case a.def != b.def:
		return a.def < b.def
	}
	return a.drop < b.drop
}

@(private)
entry_find :: proc(d: ^Openapi_Docs, bit: u8, pattern: string) -> int {
	for e, i in d.entries {
		if e.bit == bit && span_str(d.blob[:], e.pattern) == pattern {
			return i
		}
	}
	return -1
}

@(private)
def_find :: proc(defs: []Router_Def, bit: u8, pattern: string) -> bool {
	for def in defs {
		if def.bit == bit && def.pattern == pattern {
			return true
		}
	}
	return false
}

// docs_check finds a described route that does not exist, and a security name that the head does not have.
@(private)
docs_check :: proc(d: ^Openapi_Docs, head: ^Doc_Head, defs: []Router_Def, f: ^Fail) -> bool {
	for e in d.entries {
		pattern := span_str(d.blob[:], e.pattern)
		if !def_find(defs, e.bit, pattern) && !def_find(defs, u8(ALL_BIT), pattern) {
			fail_set(f, e.bit, pattern, "no route has this method and pattern")
			return false
		}
		if head == nil {
			continue
		}
		for sp in d.names[e.security.first:e.security.first + e.security.count] {
			name := span_str(d.blob[:], sp)
			known := false
			for hn in head.names {
				known = known || span_str(head.blob[:], hn) == name
			}
			if !known {
				fail_set(f, e.bit, pattern, "a security name is not in Openapi_Info.security")
				return false
			}
		}
	}
	return true
}

// ops_add adds the operations of one route, one for each path variant. It returns false when memory ran out.
@(private)
ops_add :: proc(ops: ^[dynamic]Op, def: Router_Def, def_index, entry: int, bit: u8, alloc: Allocator) -> bool {
	for drop in 0 ..= int(def.optional) {
		text := make([dynamic]u8, 0, len(def.pattern) + 8, alloc)
		params := make([dynamic]Path_Param, 0, 8, alloc)
		names := make([dynamic]u8, 0, 512, alloc)
		shape := make([dynamic]u8, 0, len(def.pattern) + 8, alloc)
		if text == nil || params == nil || names == nil || shape == nil {
			return false
		}
		ok := path_variant(def.pattern, drop, &text, &params, &names)
		shape_of(string(text[:]), &shape, &ok)
		op := Op{path = string(text[:]), shape = string(shape[:]), order = method_order(bit), drop = u8(drop), def = def_index, entry = entry}
		if _, err := append(ops, op); err != nil || !ok {
			return false
		}
	}
	return true
}

// ops_gather lists the operations that the document has. Hidden routes, custom methods and the
// route of the document itself stay out; a route with no description is in only for include_undescribed.
@(private)
ops_gather :: proc(d: ^Openapi_Docs, head: ^Doc_Head, defs: []Router_Def, alloc: Allocator) -> (ops: [dynamic]Op, ok: bool) {
	ops = make([dynamic]Op, 0, len(defs) + 8, alloc)
	if ops == nil && len(defs) + 8 > 0 {
		return ops, false
	}
	doc_path := span_str(d.blob[:], d.doc_path)
	for def, i in defs {
		if def.bit == u8(ALL_BIT) {
			for e, ei in d.entries {
				if span_str(d.blob[:], e.pattern) == def.pattern && !def_find(defs, e.bit, def.pattern) && !e.hidden {
					ops_add(&ops, def, i, ei, e.bit, alloc) or_return
				}
			}
			continue
		}
		if int(def.bit) >= len(Router_Method) || (def.bit == u8(Router_Method.Get) && len(doc_path) > 0 && def.pattern == doc_path) {
			continue
		}
		ei := entry_find(d, def.bit, def.pattern)
		if (ei >= 0 && !d.entries[ei].hidden) || (ei < 0 && head.include_undescribed) {
			ops_add(&ops, def, i, ei, def.bit, alloc) or_return
		}
	}
	return ops, true
}

// names_unique makes the names of one path differ: a name seen before gets `_2`, `_3` and so on.
@(private)
names_unique :: proc(names: []string, alloc: Allocator) -> bool {
	for i in 1 ..< len(names) {
		for n := 2; ; n += 1 {
			clash := false
			for other in names[:i] {
				clash = clash || other == names[i]
			}
			if !clash {
				break
			}
			names[i] = fmt.aprintf("%s_%d", names[i], n, allocator = alloc)
			if len(names[i]) == 0 {
				return false
			}
		}
	}
	return true
}

// ops_canonical gives all operations of one path shape one path text. The names are those of the
// first operation of the shape (described ones first, then in order of registration). The
// parameters of the others take these names by position.
@(private)
ops_canonical :: proc(ops: []Op, defs: []Router_Def, alloc: Allocator) -> bool {
	slice.sort_by(ops, op_less_shape)
	text := make([dynamic]u8, 0, 128, alloc)
	params := make([dynamic]Path_Param, 0, 8, alloc)
	names := make([dynamic]u8, 0, 512, alloc)
	if text == nil || params == nil || names == nil {
		return false
	}
	i := 0
	for i < len(ops) {
		j := i + 1
		for j < len(ops) && ops[j].shape == ops[i].shape {
			j += 1
		}
		clear(&text)
		clear(&params)
		clear(&names)
		if !path_variant(defs[ops[i].def].pattern, int(ops[i].drop), &text, &params, &names) {
			return false
		}
		canon, cerr := make([]string, len(params), alloc)
		if cerr != nil {
			return false
		}
		for p, k in params {
			name, nerr := strings.clone(p.name, alloc)
			if nerr != nil {
				return false
			}
			canon[k] = name
		}
		names_unique(canon, alloc) or_return
		path := make([dynamic]u8, 0, len(ops[i].shape) + 16, alloc)
		ok := path != nil
		shape_fill(ops[i].shape, canon, &path, &ok)
		if !ok {
			return false
		}
		for k in i ..< j {
			ops[k].path = string(path[:])
			ops[k].canon = canon
		}
		i = j
	}
	slice.sort_by(ops, op_less)
	return true
}

// docs_build writes the whole document for the routes of defs into out. It returns false and fills f
// when a described route does not exist or a security name is unknown, or when memory runs out.
@(private)
docs_build :: proc(d: ^Openapi_Docs, head: ^Doc_Head, defs: []Router_Def, out: ^[dynamic]u8, f: ^Fail) -> bool {
	if !docs_check(d, head, defs, f) {
		return false
	}
	f.reason = "out of memory"
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		return false
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	ops, ops_ok := ops_gather(d, head, defs, alloc)
	if !ops_ok || !ops_canonical(ops[:], defs, alloc) {
		return false
	}
	w := Doc_Writer{s = se.state_init(out, {}, nil), d = d, ok = true}
	defer se.state_destroy(&w.s)
	hb := head.blob[:]
	se.put(&w.s, `{"openapi":"3.1.0","info":`)
	se.put(&w.s, span_str(hb, head.info))
	if head.servers.len > 0 {
		se.put(&w.s, `,"servers":`)
		se.put(&w.s, span_str(hb, head.servers))
	}
	se.put(&w.s, `,"paths":{`)
	ops_write(&w, ops[:], d, defs, alloc)
	se.put_byte(&w.s, '}')
	if head.schemes.len > 0 || w.problem_used || w.validation_used {
		se.put(&w.s, `,"components":{`)
		first := true
		if w.problem_used || w.validation_used {
			key_str(&w.s, &first, "schemas")
			write_problem_schemas(&w)
		}
		if head.schemes.len > 0 {
			key_str(&w.s, &first, "securitySchemes")
			se.put(&w.s, span_str(hb, head.schemes))
		}
		se.put_byte(&w.s, '}')
	}
	se.put_byte(&w.s, '}')
	if w.s.err != .None || !w.ok {
		return false
	}
	f.reason = ""
	return true
}

// ops_write writes the paths object body: each path once, with its operations in a fixed order.
// A parameter whose name differs from the one of its path says so in its description.
@(private)
ops_write :: proc(w: ^Doc_Writer, ops: []Op, d: ^Openapi_Docs, defs: []Router_Def, alloc: Allocator) {
	sch := make([dynamic]u8, 0, 256, alloc)
	note := make([dynamic]u8, 0, 128, alloc)
	text := make([dynamic]u8, 0, 128, alloc)
	params := make([dynamic]Path_Param, 0, 8, alloc)
	full := make([dynamic]Path_Param, 0, 8, alloc)
	names := make([dynamic]u8, 0, 512, alloc) // Reserved: the names of stars point into it.
	if sch == nil || note == nil || text == nil || params == nil || full == nil || names == nil {
		w.ok = false
		return
	}
	first_path := true
	for op, i in ops {
		same_path := i > 0 && ops[i - 1].path == op.path
		if same_path && ops[i - 1].order == op.order {
			continue // Two routes give one operation: the first one stays.
		}
		if !same_path {
			if i > 0 {
				se.put_byte(&w.s, '}')
			}
			key_str(&w.s, &first_path, op.path)
			se.put_byte(&w.s, '{')
		} else {
			se.put_byte(&w.s, ',')
		}
		def := defs[op.def]
		clear(&text)
		clear(&params)
		clear(&full)
		clear(&names)
		w.ok = path_variant(def.pattern, int(op.drop), &text, &params, &names) && w.ok
		w.ok = path_variant(def.pattern, 0, &text, &full, &names) && w.ok
		for &p, k in params {
			if k < len(op.canon) {
				p.shown = op.canon[k]
			}
		}
		se.put_byte(&w.s, '"')
		se.put(&w.s, OPENAPI_KEYS[op.order])
		se.put(&w.s, `":`)
		e: ^Doc_Entry
		if op.entry >= 0 {
			e = &d.entries[op.entry]
		}
		write_operation(w, e, params[:], full[len(full) - int(op.drop):], &sch, &note)
	}
	if len(ops) > 0 {
		se.put_byte(&w.s, '}')
	}
}
