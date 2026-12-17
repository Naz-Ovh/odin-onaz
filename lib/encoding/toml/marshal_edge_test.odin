// Focused tests for marshal/unmarshal edge types: enums, bit_sets, non-string
// map keys, pointers, Maybe(T), multi-variant unions, nested struct slices,
// and integer narrowing overflow diagnostics with exact line and column.
package toml

import "core:strings"
import "core:testing"

@(private)
Edge_Mode :: enum u8 {
	Fast = 1,
	Balanced = 5,
	Strict = 12,
}

@(private)
Edge_Perm :: enum u8 {
	Read,
	Write,
	Exec,
}

@(private)
Edge_Enum_Box :: struct {
	mode: Edge_Mode,
}

@(private)
Edge_Bit_Sets :: struct {
	perms: bit_set[Edge_Perm],
	nums:  bit_set[1 ..= 8],
}

@(private)
Edge_Sub :: struct {
	label: string,
	port:  u16,
}

@(private)
Edge_Val :: union {
	string,
	i64,
	bool,
	Edge_Sub,
}

@(private)
Edge_Ptr_Maybe :: struct {
	ptr_num:  ^i64,
	ptr_nil:  ^i64,
	ptr_sub:  ^Edge_Sub,
	opt_name: Maybe(string),
	opt_none: Maybe(int),
}

@(private)
Edge_Union_Holder :: struct {
	a: Edge_Val,
	b: Edge_Val,
	c: Edge_Val,
	d: Edge_Val,
}

@(private)
Edge_Item :: struct {
	id:   i32,
	name: string,
}

@(private)
Edge_Group :: struct {
	title: string,
	items: []Edge_Item,
}

@(private)
Edge_Cluster :: struct {
	groups: []Edge_Group,
}

@(private)
Edge_Narrow :: struct {
	port:  u8,
	delta: i8,
	code:  u16,
	rules: []Edge_Sub,
}

@(test)
test_marshal_unmarshal_enums :: proc(t: ^testing.T) {
	in_box := Edge_Enum_Box{mode = .Balanced}

	named_toml, merr1 := marshal_string(&in_box)
	testing.expect(t, merr1 == .None)
	defer delete(named_toml)
	testing.expect(t, strings.contains(named_toml, "mode = 'Balanced'"))

	out1: Edge_Enum_Box
	uerr1 := unmarshal_string(named_toml, &out1)
	testing.expect(t, uerr1.kind == .None && out1.mode == .Balanced)

	num_opts := MARSHAL_DEFAULT
	num_opts.use_enum_names = false
	num_toml, merr2 := marshal_string(&in_box, num_opts)
	testing.expect(t, merr2 == .None)
	defer delete(num_toml)
	testing.expect(t, strings.contains(num_toml, "mode = 5"))

	out2: Edge_Enum_Box
	uerr2 := unmarshal_string(num_toml, &out2)
	testing.expect(t, uerr2.kind == .None && out2.mode == .Balanced)

	bad_out: Edge_Enum_Box
	bad_err := unmarshal_string("\nmode = 'Bogus'\n", &bad_out)
	testing.expect(t, bad_err.kind == .Type_Mismatch)
	testing.expect(t, bad_err.line == 2 && bad_err.column == 8)
}

@(test)
test_marshal_unmarshal_bit_set :: proc(t: ^testing.T) {
	in_bs := Edge_Bit_Sets{
		perms = {.Read, .Exec},
		nums  = {1, 3, 8},
	}
	text, merr := marshal_string(&in_bs)
	testing.expect(t, merr == .None)
	defer delete(text)

	out_bs: Edge_Bit_Sets
	uerr := unmarshal_string(text, &out_bs)
	testing.expect(t, uerr.kind == .None)
	testing.expect(t, out_bs.perms == in_bs.perms)
	testing.expect(t, out_bs.nums == in_bs.nums)

	bad_bs: Edge_Bit_Sets
	bad_err := unmarshal_string("perms = ['Read']\nnums = [1, 9]\n", &bad_bs)
	testing.expect(t, bad_err.kind == .Integer_Overflow)
	testing.expect(t, bad_err.line == 2 && bad_err.column == 12)
	testing.expect(t, unmarshal_error_path(&bad_err) == "nums[1]")
}

@(test)
test_marshal_unmarshal_non_string_map_keys :: proc(t: ^testing.T) {
	in_signed := make(map[i32]string)
	defer delete(in_signed)
	in_signed[-7] = "neg"
	in_signed[42] = "pos"

	mopts := MARSHAL_DEFAULT
	mopts.sort_maps_by_key = true
	s_toml, merr1 := marshal_string(&in_signed, mopts)
	testing.expect(t, merr1 == .None)
	defer delete(s_toml)

	out_signed: map[i32]string
	defer {
		for _, v in out_signed {
			delete(v)
		}
		delete(out_signed)
	}
	uerr1 := unmarshal_string(s_toml, &out_signed)
	testing.expect(t, uerr1.kind == .None && out_signed[-7] == "neg" && out_signed[42] == "pos")

	in_u16 := make(map[u16]int)
	defer delete(in_u16)
	in_u16[80] = 1
	in_u16[443] = 2
	u_toml, merr2 := marshal_string(&in_u16, mopts)
	testing.expect(t, merr2 == .None)
	defer delete(u_toml)

	out_u16: map[u16]int
	defer delete(out_u16)
	uerr2 := unmarshal_string(u_toml, &out_u16)
	testing.expect(t, uerr2.kind == .None && out_u16[80] == 1 && out_u16[443] == 2)

	bad_u8: map[u8]string
	defer delete(bad_u8)
	bad_err := unmarshal_string("\n\"300\" = \"bad\"\n", &bad_u8)
	testing.expect(t, bad_err.kind == .Integer_Overflow)
	testing.expect(t, bad_err.line == 2 && bad_err.column == 9)

	bad_key_map := make(map[bool]int)
	defer delete(bad_key_map)
	bad_key_map[true] = 1
	_, merr_bad := marshal_string(&bad_key_map)
	testing.expect(t, merr_bad == .Invalid_Key)
}

@(test)
test_marshal_unmarshal_pointers_and_maybe :: proc(t: ^testing.T) {
	num := i64(77)
	sub := Edge_Sub{label = "edge", port = 8080}
	src_val := Edge_Ptr_Maybe{
		ptr_num  = &num,
		ptr_nil  = nil,
		ptr_sub  = &sub,
		opt_name = string("present"),
		opt_none = nil,
	}

	text, merr := marshal_string(&src_val)
	testing.expect(t, merr == .None)
	defer delete(text)

	dst: Edge_Ptr_Maybe
	defer {
		if dst.ptr_num != nil {
			free(dst.ptr_num)
		}
		if dst.ptr_sub != nil {
			delete(dst.ptr_sub.label)
			free(dst.ptr_sub)
		}
		if name, has := dst.opt_name.?; has {
			delete(name)
		}
	}
	uerr := unmarshal_string(text, &dst)
	testing.expect(t, uerr.kind == .None)
	testing.expect(t, dst.ptr_num != nil && dst.ptr_num^ == 77)
	testing.expect(t, dst.ptr_nil == nil)
	testing.expect(t, dst.ptr_sub != nil && dst.ptr_sub.label == "edge" && dst.ptr_sub.port == 8080)
	name, ok := dst.opt_name.?
	testing.expect(t, ok && name == "present")
	_, has_none := dst.opt_none.?
	testing.expect(t, !has_none)
}

@(test)
test_marshal_unmarshal_unions :: proc(t: ^testing.T) {
	in_u := Edge_Union_Holder{
		a = string("hello"),
		b = i64(-99),
		c = true,
		d = Edge_Sub{label = "srv", port = 443},
	}
	text, merr := marshal_string(&in_u)
	testing.expect(t, merr == .None)
	defer delete(text)

	out_u: Edge_Union_Holder
	defer {
		if s, ok := out_u.a.(string); ok {
			delete(s)
		}
		if sub, ok := out_u.d.(Edge_Sub); ok {
			delete(sub.label)
		}
	}
	uerr := unmarshal_string(text, &out_u)
	testing.expect(t, uerr.kind == .None)
	sa, oka := out_u.a.(string)
	ib, okb := out_u.b.(i64)
	bc, okc := out_u.c.(bool)
	sd, okd := out_u.d.(Edge_Sub)
	testing.expect(t, oka && sa == "hello")
	testing.expect(t, okb && ib == -99)
	testing.expect(t, okc && bc)
	testing.expect(t, okd && sd.label == "srv" && sd.port == 443)

	bad_holder: Edge_Union_Holder
	bad_err := unmarshal_string("\na = [1, 2]\n", &bad_holder)
	testing.expect(t, bad_err.kind == .Type_Mismatch)
	testing.expect(t, bad_err.line == 2 && bad_err.column == 5)
}

@(test)
test_marshal_unmarshal_nested_struct_slices :: proc(t: ^testing.T) {
	items_a := []Edge_Item{
		{id = 1, name = "one"},
		{id = 2, name = "two"},
	}
	groups := []Edge_Group{
		{title = "primary", items = items_a},
		{title = "empty", items = nil},
	}
	in_c := Edge_Cluster{groups = groups}

	text, merr := marshal_string(&in_c)
	testing.expect(t, merr == .None)
	defer delete(text)

	out_c: Edge_Cluster
	defer {
		for g in out_c.groups {
			delete(g.title)
			for it in g.items {
				delete(it.name)
			}
			delete(g.items)
		}
		delete(out_c.groups)
	}
	uerr := unmarshal_string(text, &out_c)
	testing.expect(t, uerr.kind == .None)
	testing.expect(t, len(out_c.groups) == 2)
	testing.expect(t, out_c.groups[0].title == "primary" && len(out_c.groups[0].items) == 2)
	testing.expect(t, out_c.groups[0].items[1].id == 2 && out_c.groups[0].items[1].name == "two")
	testing.expect(t, out_c.groups[1].title == "empty" && len(out_c.groups[1].items) == 0)
}

@(test)
test_unmarshal_integer_narrowing_overflow_line_col :: proc(t: ^testing.T) {
	src1 := "# c\nport = 300\n"
	out1: Edge_Narrow
	err1 := unmarshal_string(src1, &out1)
	testing.expect(t, err1.kind == .Integer_Overflow)
	testing.expect(t, err1.line == 2 && err1.column == 8)
	testing.expect(t, unmarshal_error_path(&err1) == "port")

	src2 := "port = 80\ndelta = 200\n"
	out2: Edge_Narrow
	err2 := unmarshal_string(src2, &out2)
	testing.expect(t, err2.kind == .Integer_Overflow)
	testing.expect(t, err2.line == 2 && err2.column == 9)
	testing.expect(t, unmarshal_error_path(&err2) == "delta")

	src3 := "port = 80\ndelta = -10\ncode = -5\n"
	out3: Edge_Narrow
	err3 := unmarshal_string(src3, &out3)
	testing.expect(t, err3.kind == .Integer_Overflow)
	testing.expect(t, err3.line == 3 && err3.column == 8)
	testing.expect(t, unmarshal_error_path(&err3) == "code")

	src4 := "port = 80\ndelta = 10\ncode = 1\n\n[[rules]]\nlabel = \"high\"\nport = 70000\n"
	out4: Edge_Narrow
	defer {
		for r in out4.rules {
			delete(r.label)
		}
		delete(out4.rules)
	}
	err4 := unmarshal_string(src4, &out4)
	testing.expect(t, err4.kind == .Integer_Overflow)
	testing.expect(t, err4.line == 7 && err4.column == 8)
	testing.expect(t, unmarshal_error_path(&err4) == "rules[0].port")
}
