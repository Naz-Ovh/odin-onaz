// Language table tests: values, conditions, loops, includes and raw text.
package html_template

import "core:testing"

Test_Nums :: struct {
	a: i8,
	b: i16,
	c: i32,
	d: i64,
	e: u8,
	f: u16,
	g: u32,
	h: u64,
	x: f32,
	y: f64,
	r: rune,
}

Test_If_Data :: struct {
	b:     bool,
	n:     int,
	s:     string,
	list:  []string,
	p:     ^Test_Row,
	maybe: Maybe(int),
}

Test_Row_Tags :: struct {
	name: string,
	tags: []string,
}

Test_Json_Data :: struct {
	s:     string,
	n:     int,
	ok:    bool,
	list:  []string,
	maybe: Maybe(int),
}

Test_Raw :: struct {
	x: string,
}

@(test)
test_interpolation_values :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `{{ name }}|{{ age }}|{{ score }}|{{ active }}|{{ role }}|{{ safe }}|{{ addr.city }}`)
	data := Test_User{
		name   = "Ada",
		age    = 36,
		score  = 3.5,
		active = true,
		role   = .Admin,
		safe   = Safe_Html("<b>ok</b>"),
		addr   = Test_Addr{city = "Paris"},
	}
	expect_render(t, &s, "t", &data, "Ada|36|3.5|true|Admin|<b>ok</b>|Paris")
}

@(test)
test_number_types :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `{{ a }},{{ b }},{{ c }},{{ d }},{{ e }},{{ f }},{{ g }},{{ h }},{{ x }},{{ y }},{{ r }}`)
	data := Test_Nums{
		a = -8,
		b = -1600,
		c = -320000,
		d = -7000000000,
		e = 250,
		f = 65000,
		g = 3000000000,
		h = 18000000000000000000,
		x = 1.25,
		y = 2.5,
		r = 'A',
	}
	expect_render(t, &s, "t", &data, "-8,-1600,-320000,-7000000000,250,65000,3000000000,18000000000000000000,1.25,2.5,65")
}

@(test)
test_text_escaping_in_values :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `<p title="{{ name }}">{{ name }}</p>`)
	data := Test_User{name = `"><script>'&`}
	expect_render(t, &s, "t", &data, `<p title="&quot;&gt;&lt;script&gt;&#39;&amp;">&quot;&gt;&lt;script&gt;&#39;&amp;</p>`)
}

@(test)
test_if_else_if_else_and_not :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `{{#if b}}T{{else if !b}}N{{else}}E{{/if}}`)
	yes := Test_If_Data{b = true}
	no := Test_If_Data{b = false}
	expect_render(t, &s, "t", &yes, "T")
	expect_render(t, &s, "t", &no, "N")
	add_template(t, &s, "t2", `{{#if b}}T{{else if n }}N{{else}}E{{/if}}`)
	expect_render(t, &s, "t2", &Test_If_Data{b = false, n = 3}, "N")
	expect_render(t, &s, "t2", &Test_If_Data{b = false, n = 0}, "E")
}

@(test)
test_condition_kinds :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `{{#if n}}N{{/if}}{{#if s}}S{{/if}}{{#if list}}L{{/if}}{{#if p}}P{{/if}}{{#if maybe}}M{{/if}}`)
	row := Test_Row{name = "r"}
	empty := Test_If_Data{n = 0, s = "", list = nil, p = nil}
	expect_render(t, &s, "t", &empty, "")
	full := Test_If_Data{
		n = 1,
		s = "x",
		list = []string{"a"},
		p = &row,
	}
	full.maybe = 5
	expect_render(t, &s, "t", &full, "NSLPM")
	full.maybe = 0
	expect_render(t, &s, "t", &full, "NSLP")
}

@(test)
test_each_and_else :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `{{#each items as it, i}}{{i}}:{{it.name}}={{it.qty}};{{else}}empty{{/each}}`)
	items := []Test_Item{{name = "a", qty = 2}, {name = "b", qty = 5}}
	data := Test_User{items = items}
	expect_render(t, &s, "t", &data, "0:a=2;1:b=5;")
	empty := Test_User{}
	expect_render(t, &s, "t", &empty, "empty")
}

@(test)
test_each_fixed_dynamic_and_nested :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "tags", `{{#each tags as tag, i}}{{i}}={{tag}},{{/each}}`)
	data := Test_User{tags = [3]string{"x", "y", "z"}}
	expect_render(t, &s, "tags", &data, "0=x,1=y,2=z,")
	dyn: [dynamic]Test_Item
	defer delete(dyn)
	dyn = make([dynamic]Test_Item, 0, 4, context.allocator)
	append(&dyn, Test_Item{name = "d1", qty = 1})
	append(&dyn, Test_Item{name = "d2", qty = 2})
	data.dyn = dyn
	add_template(t, &s, "dyn", `{{#each dyn as it}}{{it.name}},{{/each}}`)
	expect_render(t, &s, "dyn", &data, "d1,d2,")
	rows := []Test_Row_Tags{
		{name = "r1", tags = []string{"a", "b"}},
		{name = "r2", tags = []string{"c"}},
	}
	add_template(t, &s, "nested", `{{#each rows as row}}{{row.name}}[{{#each row.tags as tg}}{{tg}}{{/each}}]{{/each}}`)
	nested := struct{ rows: []Test_Row_Tags }{rows = rows}
	expect_render(t, &s, "nested", &nested, "r1[ab]r2[c]")
}

@(test)
test_include_loop_scope :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "item", `{{ i }}:{{ it.name }};`)
	add_template(t, &s, "page", `{{#each items as it, i}}{{> item}}{{/each}}`)
	data := Test_User{items = []Test_Item{{name = "one"}, {name = "two"}}}
	expect_render(t, &s, "page", &data, "0:one;1:two;")
}

@(test)
test_include_basic_and_names :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "part", `<b>{{ x }}</b>`)
	add_template(t, &s, "page", `A{{> part}}B`)
	data := Test_Simple{x = "v"}
	expect_render(t, &s, "page", &data, "A<b>v</b>B")
}

@(test)
test_json_in_script :: proc(t: ^testing.T) {
	Json_Root :: struct {
		data: Test_Json_Data,
	}
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "page", `<script>const data = {{json data}};</script>`)
	add_template(t, &s, "jsonpage", `<script type="application/json">{{json data}}</script>`)
	list := []string{"x", "y"}
	root := Json_Root{data = Test_Json_Data{s = "a<b>&\u2028\u2029", n = 7, ok = true, list = list}}
	want := `<script>const data = {"s":"a\u003cb\u003e\u0026\u2028\u2029","n":7,"ok":true,"list":["x","y"],"maybe":null};</script>`
	expect_render(t, &s, "page", &root, want)
	root.data.maybe = 3
	want2 := `<script type="application/json">{"s":"a\u003cb\u003e\u0026\u2028\u2029","n":7,"ok":true,"list":["x","y"],"maybe":3}</script>`
	expect_render(t, &s, "jsonpage", &root, want2)
}

@(test)
test_comment_and_raw :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "page", `a{{! hidden }}b{{#raw}}{{ x }}<b>&{{/raw}}c`)
	data := Test_Raw{x = "no"}
	expect_render(t, &s, "page", &data, "ab{{ x }}<b>&c")
}

@(test)
test_pointers_and_maybe :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `[{{ parent.name }}|{{#if parent}}yes{{else}}no{{/if}}]|[{{ maybe_str }}|{{#if maybe_str}}S{{/if}}]|[{{ maybe_num }}]`)
	data := Test_User{}
	expect_render(t, &s, "t", &data, "[|no]|[|]|[]")
	parent := Test_User{name = "P"}
	data.parent = &parent
	data.maybe_str = "hey"
	data.maybe_num = 12
	expect_render(t, &s, "t", &data, "[P|yes]|[hey|S]|[12]")
}

@(test)
test_maybe_pointer_path :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `{{ maybe_user.name }}|{{#if maybe_user}}Y{{/if}}`)
	target := Test_User{name = "M"}
	data := Test_User{}
	expect_render(t, &s, "t", &data, "|")
	data.maybe_user = &target
	expect_render(t, &s, "t", &data, "M|Y")
}

@(test)
test_using_fields :: proc(t: ^testing.T) {
	Base :: struct {
		base_name: string,
	}
	Derived :: struct {
		using base: Base,
		own:        int,
	}
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `{{ base_name }}|{{ own }}|{{ base.base_name }}`)
	data := Derived{base = Base{base_name = "B"}, own = 4}
	expect_render(t, &s, "t", &data, "B|4|B")
}
