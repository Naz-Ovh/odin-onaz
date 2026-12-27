// Public setup API: sets of templates, compiled views and teardown.
package html_template

import "base:runtime"
import "core:mem"

@(private)
clone_owned :: proc(s: string, a: runtime.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	buf, aerr := make([]u8, len(s), a)
	if aerr != nil {
		return "", false
	}
	copy(buf, transmute([]u8)s)
	return string(buf), true
}

// set_init prepares an empty template set with allocator.
set_init :: proc(s: ^Set, allocator := context.allocator) {
	if s == nil {
		return
	}
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	s.allocator = a
	s.templates = make([dynamic]Template_Entry, 0, 4, a)
}

// set_add stores one template after checking its syntax.
set_add :: proc(s: ^Set, name, source: string) -> (err: Error, ok: bool) {
	if s == nil {
		return Error{kind = .Syntax, detail = "nil template set"}, false
	}
	if find_template_index(s, name) >= 0 {
		return Error{kind = .Duplicate_Name, template = name, detail = "template name already exists"}, false
	}
	a := s.allocator
	if a.procedure == nil {
		a = context.allocator
		s.allocator = a
	}
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, a, a)
	defer mem.dynamic_arena_destroy(&arena)
	scratch := mem.dynamic_arena_allocator(&arena)
	_, perr, pok := parse_template(source, name, 0, scratch)
	if !pok {
		return perr, false
	}
	owned_name, nok := clone_owned(name, a)
	if !nok {
		return Error{kind = .Out_Of_Memory, template = name, detail = "out of memory"}, false
	}
	owned_source, sok := clone_owned(source, a)
	if !sok {
		delete(owned_name, a)
		return Error{kind = .Out_Of_Memory, template = name, detail = "out of memory"}, false
	}
	if s.templates.allocator.procedure == nil {
		s.templates.allocator = a
	}
	_, aerr := runtime.non_zero_append(&s.templates, Template_Entry{name = owned_name, source = owned_source})
	if aerr != nil {
		delete(owned_name, a)
		delete(owned_source, a)
		return Error{kind = .Out_Of_Memory, template = name, detail = "out of memory"}, false
	}
	return {}, true
}

// set_destroy frees every template and source owned by s.
set_destroy :: proc(s: ^Set) {
	if s == nil {
		return
	}
	a := s.allocator
	if a.procedure == nil {
		a = context.allocator
	}
	for t in s.templates {
		if len(t.name) > 0 {
			delete(t.name, a)
		}
		if len(t.source) > 0 {
			delete(t.source, a)
		}
	}
	delete(s.templates)
	s.templates = nil
	s.allocator = {}
}

@(private)
cleanup_compiled :: proc(c: ^Compiled) {
	if len(c.ops) > 0 || cap(c.ops) > 0 {
		delete(c.ops)
	}
	if len(c.paths) > 0 || cap(c.paths) > 0 {
		delete(c.paths)
	}
	if len(c.steps) > 0 || cap(c.steps) > 0 {
		delete(c.steps)
	}
	if len(c.text) > 0 || cap(c.text) > 0 {
		delete(c.text)
	}
}

// view_make resolves layout, blocks and includes and type-checks template name for T.
view_make :: proc(s: ^Set, name: string, $T: typeid) -> (v: View(T), err: Error, ok: bool) {
	if s == nil {
		return {}, Error{kind = .Unknown_Template, template = name, detail = "nil template set"}, false
	}
	root_idx := find_template_index(s, name)
	if root_idx < 0 {
		return {}, Error{kind = .Unknown_Template, template = name, detail = "unknown template"}, false
	}
	a := s.allocator
	if a.procedure == nil {
		a = context.allocator
	}
	root_ti := type_info_of(T)
	if _, is_struct := runtime.type_info_base(root_ti).variant.(^runtime.Type_Info_Struct); !is_struct {
		t := s.templates[root_idx]
		return {}, error_at(t.name, t.source, 0, .Wrong_Type, "data type must be a struct"), false
	}
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, a, a)
	defer mem.dynamic_arena_destroy(&arena)
	scratch := mem.dynamic_arena_allocator(&arena)
	c := Compiled{
		set = s,
		root_ti = root_ti,
		root_tmpl = u32(root_idx),
		alloc = a,
		scratch = scratch,
	}
	c.ops.allocator = a
	c.paths.allocator = a
	c.steps.allocator = a
	c.text.allocator = a
	c.parsed.allocator = scratch
	c.bindings.allocator = scratch
	c.include_stack.allocator = scratch
	c.overrides.allocator = scratch
	c.base_blocks.allocator = scratch
	if !scratch_push(&c.include_stack, u32(root_idx)) {
		return {}, Error{kind = .Out_Of_Memory, template = name, detail = "out of memory"}, false
	}
	compile_template_chain(&c, root_idx)
	if c.failed {
		cleanup_compiled(&c)
		return {}, c.err, false
	}
	v.allocator = a
	v.ops = c.ops
	v.paths = c.paths
	v.steps = c.steps
	v.text = c.text
	v.estimate = len(c.text) + len(c.ops) * 8
	return v, {}, true
}

// view_destroy releases a compiled view.
view_destroy :: proc(v: ^View($T)) {
	if v == nil {
		return
	}
	if len(v.ops) > 0 || cap(v.ops) > 0 {
		delete(v.ops)
	}
	if len(v.paths) > 0 || cap(v.paths) > 0 {
		delete(v.paths)
	}
	if len(v.steps) > 0 || cap(v.steps) > 0 {
		delete(v.steps)
	}
	if len(v.text) > 0 || cap(v.text) > 0 {
		delete(v.text)
	}
	v.ops = nil
	v.paths = nil
	v.steps = nil
	v.text = nil
	v.allocator = {}
	v.estimate = 0
}
