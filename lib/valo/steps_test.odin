package valo

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"

@(private)
Nums :: struct {
	s:    string,
	b:    bool,
	i8v:  i8,
	i16v: i16,
	i32v: i32,
	i64v: i64,
	iv:   int,
	u8v:  u8,
	u16v: u16,
	u32v: u32,
	u64v: u64,
	uv:   uint,
	f32v: f32,
	f64v: f64,
}

@(private)
Seq :: struct {
	ss:  []string,
	sb:  []bool,
	si8: []i8,
	si64: []i64,
	si:  []int,
	su8: []u8,
	su64: []u64,
	su:  []uint,
	sf32: []f32,
	sf64: []f64,
	ds:  [dynamic]string,
	db:  [dynamic]bool,
	di16: [dynamic]i16,
	du16: [dynamic]u16,
	df32: [dynamic]f32,
	fs:  [3]string,
	fb:  [2]bool,
	fi32: [4]i32,
	fu64: [2]u64,
	ff64: [3]f64,
}

@(private)
Item :: struct {
	id:   i64,
	name: string,
}

@(private)
Holder :: struct {
	items:     []Item,
	items_dyn: [dynamic]Item,
}

@(private)
Nested :: struct {
	name:  string,
	count: i64,
}

@(private)
Outer :: struct {
	nested: Nested,
}

@(private)
bind_item :: proc(item: ^Item, buf: []Field) -> []Field {
	buf[0] = field("id", &item.id, .Required, .Positive)
	buf[1] = field("name", &item.name, .Required, .Trim)
	return buf[:2]
}

@(private)
make_inline_fields :: proc() -> [2]Field {
	return [2]Field{
		str("email", .Required, .Trim, .Email),
		i64_rule("age", .Required, .Positive, min(1)),
	}
}

@(test)
test_numeric_and_scalar_fields :: proc(t: ^testing.T) {
	n: Nums
	fields := [14]Field{
		field("s", &n.s, .Required, .Trim, .Email),
		field("b", &n.b, .Required, .Must_Be_True),
		field("i8v", &n.i8v, .Required, .Positive),
		field("i16v", &n.i16v, .Required, .Positive),
		field("i32v", &n.i32v, .Required, .Positive),
		field("i64v", &n.i64v, .Required, .Positive),
		field("iv", &n.iv, .Required, .Positive),
		field("u8v", &n.u8v, .Required, .Positive),
		field("u16v", &n.u16v, .Required, .Positive),
		field("u32v", &n.u32v, .Required, .Positive),
		field("u64v", &n.u64v, .Required, .Positive),
		field("uv", &n.uv, .Required, .Positive),
		field("f32v", &n.f32v, .Required, .Finite, .Positive),
		field("f64v", &n.f64v, .Required, .Finite, .Positive),
	}
	kinds := [14]Target_Kind{
		.String, .Bool,
		.I8, .I16, .I32, .I64, .Int,
		.U8, .U16, .U32, .U64, .Uint,
		.F32, .F64,
	}
	targets := [14]rawptr{
		rawptr(&n.s), rawptr(&n.b),
		rawptr(&n.i8v), rawptr(&n.i16v), rawptr(&n.i32v), rawptr(&n.i64v), rawptr(&n.iv),
		rawptr(&n.u8v), rawptr(&n.u16v), rawptr(&n.u32v), rawptr(&n.u64v), rawptr(&n.uv),
		rawptr(&n.f32v), rawptr(&n.f64v),
	}
	for f, i in fields {
		testing.expectf(t, f.kind == kinds[i], "field %d kind %v", i, f.kind)
		testing.expectf(t, f.target == targets[i], "field %d target", i)
		testing.expectf(t, f.fixed_len == 0, "field %d fixed_len", i)
	}
	str_spec := fields[0].spec.(Str_Spec)
	testing.expect(t, str_spec.steps.len == 3)
	act, act_ok := str_spec.steps.data[2].(Str_Action)
	testing.expect(t, act_ok && act == .Email)
	bool_spec := fields[1].spec.(Bool_Spec)
	act_b, act_b_ok := bool_spec.steps.data[1].(Bool_Action)
	testing.expect(t, act_b_ok && act_b == .Must_Be_True)
}

@(test)
test_sequences_and_element_pipes :: proc(t: ^testing.T) {
	s: Seq
	fields := [?]Field{
		field("ss", &s.ss, .Required, .Unique, each_str(.Trim, .Email)),
		field("sb", &s.sb, .Unique, each_bool(.Must_Be_True)),
		field("si8", &s.si8, .Required, each_int(.Positive)),
		field("si64", &s.si64, .Required, each_int(.Positive)),
		field("si", &s.si, .Required, each_int(.Non_Negative)),
		field("su8", &s.su8, .Required, each_uint(.Positive)),
		field("su64", &s.su64, .Required, each_uint(.Positive)),
		field("su", &s.su, .Required, each_uint(.Positive)),
		field("sf32", &s.sf32, .Required, each_float(.Finite)),
		field("sf64", &s.sf64, .Required, each_float(.Non_Negative)),
		field("ds", &s.ds, .Required, .Unique, each_str(.Non_Empty)),
		field("db", &s.db, .Unique, each_bool(.Must_Be_False)),
		field("di16", &s.di16, .Required, each_int(.Negative)),
		field("du16", &s.du16, .Required, each_uint(.Positive)),
		field("df32", &s.df32, .Required, each_float(.Finite)),
		field("fs", &s.fs, .Required, .Unique, each_str(.Trim)),
		field("fb", &s.fb, .Required, each_bool(.Must_Be_True)),
		field("fi32", &s.fi32, .Required, each_int(.Positive)),
		field("fu64", &s.fu64, .Required, each_uint(.Positive)),
		field("ff64", &s.ff64, .Required, each_float(.Finite)),
	}
	kinds := [?]Target_Kind{
		.Slice_String, .Slice_Bool,
		.Slice_I8, .Slice_I64, .Slice_Int,
		.Slice_U8, .Slice_U64, .Slice_Uint,
		.Slice_F32, .Slice_F64,
		.Dyn_String, .Dyn_Bool, .Dyn_I16, .Dyn_U16, .Dyn_F32,
		.Fixed_String, .Fixed_Bool, .Fixed_I32, .Fixed_U64, .Fixed_F64,
	}
	fixed_lens := [?]int{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 2, 4, 2, 3}
	for f, i in fields {
		testing.expectf(t, f.kind == kinds[i], "seq field %d kind %v", i, f.kind)
		testing.expectf(t, f.fixed_len == fixed_lens[i], "seq field %d fixed_len", i)
	}
	ss := fields[0].spec.(Str_Array_Spec)
	testing.expect(t, ss.steps.len == 3)
	act, act_ok := ss.steps.data[1].(Array_Action)
	testing.expect(t, act_ok && act == .Unique)
	each, each_ok := ss.steps.data[2].(Each_Str)
	testing.expect(t, each_ok && each.steps.len == 2)
	e0, e0_ok := each.steps.data[0].(Str_Action)
	testing.expect(t, e0_ok && e0 == .Trim)
}

@(test)
test_untyped_literals_and_parameterized_steps :: proc(t: ^testing.T) {
	uv: uint
	u64v: u64
	fv: f64
	i32v: i32
	fields := [4]Field{
		field("uv", &uv, .Positive, min(0), max(5), range(0, 5), default(1)),
		field("u64v", &u64v, .Positive, min_u64(0), max_u64(9), range_u64(0, 9), default_u64(0)),
		field("fv", &fv, .Finite, min(0), max(2.5), range(0, 2.5), default(1.5)),
		field("i32v", &i32v, .Non_Negative, min(0), default(0), gt(1), lt(9), multiple_of(2)),
	}
	u_spec := fields[0].spec.(Uint_Spec)
	testing.expect(t, u_spec.steps.len == 5)
	_, ok_min := u_spec.steps.data[1].(Min_I64)
	_, ok_def := u_spec.steps.data[4].(Default_I64)
	rng, rng_ok := u_spec.steps.data[3].(Range_I64)
	testing.expect(t, rng_ok && rng.min == 0 && rng.max == 5 && rng.msg == "")
	testing.expect(t, ok_min && ok_def)
	u64_spec := fields[1].spec.(Uint_Spec)
	testing.expect(t, u64_spec.steps.len == 5)
	_, ok_minu := u64_spec.steps.data[1].(Min_U64)
	_, ok_defu := u64_spec.steps.data[4].(Default_U64)
	testing.expect(t, ok_minu && ok_defu)
	f_spec := fields[2].spec.(Float_Spec)
	testing.expect(t, f_spec.steps.len == 5)
	_, ok_mini := f_spec.steps.data[1].(Min_I64)
	_, ok_maxf := f_spec.steps.data[2].(Max_F64)
	_, ok_rangef := f_spec.steps.data[3].(Range_F64)
	_, ok_deff := f_spec.steps.data[4].(Default_F64)
	testing.expect(t, ok_mini && ok_maxf && ok_rangef && ok_deff)
	i_spec := fields[3].spec.(Int_Spec)
	testing.expect(t, i_spec.steps.len == 6)
	_, ok_gti := i_spec.steps.data[3].(Gt_I64)
	_, ok_lti := i_spec.steps.data[4].(Lt_I64)
	_, ok_mult := i_spec.steps.data[5].(Multiple_Of_I64)
	testing.expect(t, ok_gti && ok_lti && ok_mult)
}

@(test)
test_custom_messages :: proc(t: ^testing.T) {
	s: string
	f := field("s", &s, .Required, required("need it"), .Trim, msg("trim failed"), .Email, email("bad email"))
	spec := f.spec.(Str_Spec)
	testing.expect(t, spec.steps.len == 6)
	_, _ = spec.steps.data[0].(Str_Action)
	req := spec.steps.data[1].(Required_Msg)
	msg_step := spec.steps.data[3].(Step_Msg)
	em := spec.steps.data[5].(Email_Msg)
	testing.expect(t, req.msg == "need it" && msg_step.msg == "trim failed" && em.msg == "bad email")
	testing.expect(t, type_msg("wrong").msg == "wrong")
	testing.expect(t, url("bad url").msg == "bad url")
	testing.expect(t, uuid("bad uuid").msg == "bad uuid")
	testing.expect(t, min(3, "small").msg == "small")
	testing.expect(t, max(7, "big").msg == "big")
	testing.expect(t, range(1, 9, "span").msg == "span")
	testing.expect(t, exact_len(4, "len").msg == "len")
	testing.expect(t, prefix("a", "pre").msg == "pre")
	testing.expect(t, suffix("z", "suf").msg == "suf")
	testing.expect(t, contains("mid", "con").msg == "con")
	testing.expect(t, one_of([]string{"a", "b"}, "choice").msg == "choice")
	testing.expect(t, min_u64(2, "u").msg == "u")
	testing.expect(t, max_u64(2, "u").msg == "u")
	testing.expect(t, range_u64(1, 2, "u").msg == "u")
	testing.expect(t, gt(1, "g").msg == "g")
	testing.expect(t, lt(1, "l").msg == "l")
	testing.expect(t, multiple_of(2, "m").msg == "m")
	pred := check(proc(v: i64) -> bool { return v > 0 }, "custom check")
	testing.expect(t, pred.msg == "custom check" && pred.fn(1))
}

@(test)
test_pure_rules_inline_storage_and_no_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	fields := make_inline_fields()
	allocs := track.total_allocation_count
	testing.expect(t, allocs == 0)
	sp := fields[0].spec.(Str_Spec)
	testing.expect(t, fields[0].target == nil && sp.steps.len == 3)
	act, ok := sp.steps.data[2].(Str_Action)
	testing.expect(t, ok && act == .Email)
	ip := fields[1].spec.(Int_Spec)
	testing.expect(t, fields[1].target == nil && ip.steps.len == 3)
	rules := [?]Field{
		str("s", .Trim),
		bool_rule("b", .Must_Be_True),
		i8_rule("i8", .Positive), i16_rule("i16", .Positive), i32_rule("i32", .Positive),
		i64_rule("i64", .Positive), int_rule("i", .Positive),
		u8_rule("u8", .Positive), u16_rule("u16", .Positive), u32_rule("u32", .Positive),
		u64_rule("u64", .Positive), uint_rule("u", .Positive),
		f32_rule("f32", .Finite), f64_rule("f64", .Finite),
		array_str("as", .Unique), array_i64("ai", .Unique), array_u64("au", .Unique),
		array_f64("af", .Unique), array_bool("ab", .Unique),
	}
	names := [?]string{
		"s", "b", "i8", "i16", "i32", "i64", "i",
		"u8", "u16", "u32", "u64", "u", "f32", "f64",
		"as", "ai", "au", "af", "ab",
	}
	kinds := [?]Target_Kind{
		.String, .Bool,
		.I8, .I16, .I32, .I64, .Int,
		.U8, .U16, .U32, .U64, .Uint,
		.F32, .F64,
		.Array_Of_Pure, .Array_Of_Pure, .Array_Of_Pure, .Array_Of_Pure, .Array_Of_Pure,
	}
	for r, i in rules {
		testing.expectf(t, r.kind == kinds[i] && r.name == names[i] && r.target == nil, "rule %d", i)
	}
	testing.expect(t, track.total_allocation_count == 0)
}

@(test)
test_object_and_array_of :: proc(t: ^testing.T) {
	holder: Holder
	outer: Outer
	child_fields := [2]Field{
		field("name", &outer.nested.name, .Required, .Trim),
		field("count", &outer.nested.count, .Required, .Positive),
	}
	nested := object("nested", child_fields[:], .Required, .Strict)
	root_children := [1]Field{nested}
	obj := object("root", root_children[:], .Required, .Nullable)
	testing.expect(t, obj.kind == .Object && obj.target == nil)
	ospec := obj.spec.(Object_Spec)
	testing.expect(t, len(ospec.children) == 1 && ospec.steps.len == 2)
	oadt, oaok := ospec.steps.data[1].(Object_Action)
	testing.expect(t, oaok && oadt == .Nullable)
	nested_spec := nested.spec.(Object_Spec)
	testing.expect(t, len(nested_spec.children) == 2 && nested_spec.children[0].target == rawptr(&outer.nested.name))
	sa_act, sa_ok := nested_spec.steps.data[1].(Object_Action)
	testing.expect(t, sa_ok && sa_act == .Strict)
	slice_field := array_of("items", &holder.items, bind_item, .Required, .Unique)
	dyn_field := array_of("items_dyn", &holder.items_dyn, bind_item, .Required)
	testing.expect(t, slice_field.kind == .Array_Of_Slice && slice_field.target == rawptr(&holder.items))
	testing.expect(t, dyn_field.kind == .Array_Of_Dyn && dyn_field.target == rawptr(&holder.items_dyn))
	sspec := slice_field.spec.(Array_Of_Spec)
	dspec := dyn_field.spec.(Array_Of_Spec)
	testing.expect(t, sspec.elem_size == size_of(Item) && sspec.elem_align == align_of(Item))
	testing.expect(t, dspec.elem_size == size_of(Item) && dspec.elem_align == align_of(Item))
	testing.expect(t, sspec.bind_fn != nil && sspec.bind_trampoline != nil)
	testing.expect(t, dspec.steps.len == 1)
	item: Item
	buf: [4]Field
	bound := sspec.bind_trampoline(rawptr(&item), sspec.bind_fn, buf[:])
	testing.expect(t, len(bound) == 2 && bound[0].name == "id" && bound[1].name == "name")
	testing.expect(t, bound[0].target == rawptr(&item.id) && bound[1].target == rawptr(&item.name))
	testing.expect(t, sspec.bind_trampoline(nil, sspec.bind_fn, buf[:]) == nil)
	// Streaming ops are exercised by test_streaming_array_ops.
	_ = sspec
	_ = dspec
	_ = holder
}

@(test)
test_streaming_array_ops :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	holder: Holder
	sfield := array_of("items", &holder.items, bind_item, .Required)
	dfield := array_of("items_dyn", &holder.items_dyn, bind_item, .Required)
	sops := sfield.spec.(Array_Of_Spec).slice_ops
	dops := dfield.spec.(Array_Of_Spec).slice_ops

	sbuf: runtime.Raw_Dynamic_Array
	sp, sok := sops.push_item(&sbuf, alloc)
	testing.expect(t, sok && sp != nil)
	sitem := cast(^Item)sp
	sitem.id = 42
	sitem.name = "slice item"
	sops.commit_buf(rawptr(&holder.items), &sbuf)
	testing.expect(t, sbuf.data == nil && sbuf.len == 0 && sbuf.cap == 0)
	testing.expect(t, sops.get_len(rawptr(&holder.items)) == 1)
	sep := cast(^Item)sops.elem_ptr(rawptr(&holder.items), 0)
	testing.expect(t, sep != nil && sep == &holder.items[0] && sep.id == 42)
	testing.expect(t, sops.elem_ptr(rawptr(&holder.items), 1) == nil)
	delete(holder.items, alloc)
	holder.items = nil

	sp, sok = sops.push_item(&sbuf, alloc)
	testing.expect(t, sok && sp != nil)
	sops.destroy_buf(&sbuf)
	testing.expect(t, sbuf.data == nil && sbuf.len == 0 && sbuf.cap == 0)

	dbuf: runtime.Raw_Dynamic_Array
	dp, dok := dops.push_item(&dbuf, alloc)
	testing.expect(t, dok && dp != nil)
	ditem := cast(^Item)dp
	ditem.id = 7
	ditem.name = "dyn item"
	dops.commit_buf(rawptr(&holder.items_dyn), &dbuf)
	testing.expect(t, dbuf.data == nil && dbuf.len == 0 && dbuf.cap == 0)
	testing.expect(t, dops.get_len(rawptr(&holder.items_dyn)) == 1)
	dep := cast(^Item)dops.elem_ptr(rawptr(&holder.items_dyn), 0)
	testing.expect(t, dep != nil && dep == &holder.items_dyn[0] && dep.id == 7)
	testing.expect(t, dops.elem_ptr(rawptr(&holder.items_dyn), 1) == nil)
	delete(holder.items_dyn)
	holder.items_dyn = [dynamic]Item{}

	dp, dok = dops.push_item(&dbuf, alloc)
	testing.expect(t, dok && dp != nil)
	dops.destroy_buf(&dbuf)
	testing.expect(t, dbuf.data == nil && dbuf.len == 0 && dbuf.cap == 0)
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)
}

@(test)
test_default_message_and_report_destroy :: proc(t: ^testing.T) {
	testing.expect(t, default_message(.None) == "ok")
	testing.expect(t, default_message(.Required) == "is required")
	for i in 0 ..< int(Code.Custom) + 1 {
		code := Code(i)
		testing.expectf(t, len(default_message(code)) > 0, "code %v has no message", code)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	r: Report
	r.allocator = alloc
	issues, ierr := make([dynamic]Issue, 0, alloc)
	testing.expect(t, ierr == nil)
	r.owned_issues = issues
	owned, oerr := make([dynamic]string, 0, alloc)
	testing.expect(t, oerr == nil)
	r.owned_strings = owned
	append(&r.owned_issues, Issue{path = "name", code = .Required})
	s, serr := strings.clone("owned message", alloc)
	testing.expect(t, serr == nil)
	append(&r.owned_strings, s)
	r.issues = r.owned_issues[:]
	r.overflowed = true
	report_destroy(&r)
	testing.expect(t, len(r.issues) == 0 && len(r.owned_issues) == 0 && len(r.owned_strings) == 0)
	testing.expect(t, !r.ok && !r.overflowed)
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)
}
