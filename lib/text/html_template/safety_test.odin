// Safety rules: escaping, URL checks, script JSON and forbidden places.
package html_template

import "core:strings"
import "core:testing"

@(test)
test_url_attributes_block_hostile_schemes :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(
		t,
		&s,
		"t",
		`<a href="{{ x }}" src="{{ x }}" action="{{ x }}" formaction="{{ x }}" poster="{{ x }}" cite="{{ x }}" data="{{ x }}" background="{{ x }}" ping="{{ x }}" manifest="{{ x }}" xlink:href="{{ x }}">`,
	)
	bad_values := []string{
		"javascript:alert(1)",
		" JaVaScRiPt:alert(1)",
		"java\tscript:alert(1)",
		"java\nscript:alert(1)",
		"java\x00script:alert(1)",
		"java script:alert(1)",
		"data:text/html,<script>alert(1)</script>",
		"vbscript:msgbox(1)",
		"file:///etc/passwd",
		"&#106;avascript:alert(1)",
		"java&#x73;cript:alert(1)",
		"java&Tab;script:alert(1)",
	}
	invalid := `<a href="about:invalid" src="about:invalid" action="about:invalid" formaction="about:invalid" poster="about:invalid" cite="about:invalid" data="about:invalid" background="about:invalid" ping="about:invalid" manifest="about:invalid" xlink:href="about:invalid">`
	for value in bad_values {
		data := Test_Simple{x = value}
		expect_render(t, &s, "t", &data, invalid)
	}
	good_values := []string{
		"/relative",
		"relative/path",
		"//cdn.example/x",
		"http://example.com",
		"https://example.com/a?b=1",
		"mailto:a@example.com",
		"tel:+1234",
		"?q=1",
		"#frag",
	}
	attrs := []string{"href", "src", "action", "formaction", "poster", "cite", "data", "background", "ping", "manifest", "xlink:href"}
	for value in good_values {
		data := Test_Simple{x = value}
		b: strings.Builder
		strings.builder_init(&b)
		strings.write_byte(&b, '<')
		strings.write_byte(&b, 'a')
		for attr in attrs {
			strings.write_byte(&b, ' ')
			strings.write_string(&b, attr)
			strings.write_string(&b, `="`)
			strings.write_string(&b, value)
			strings.write_byte(&b, '"')
		}
		strings.write_byte(&b, '>')
		expect_render(t, &s, "t", &data, strings.to_string(b))
		strings.builder_destroy(&b)
	}
	// Ampersand in an allowed URL is still HTML escaped.
	data := Test_Simple{x = "https://example.com/?a=1&b=2"}
	want := `<a href="https://example.com/?a=1&amp;b=2" src="https://example.com/?a=1&amp;b=2" action="https://example.com/?a=1&amp;b=2" formaction="https://example.com/?a=1&amp;b=2" poster="https://example.com/?a=1&amp;b=2" cite="https://example.com/?a=1&amp;b=2" data="https://example.com/?a=1&amp;b=2" background="https://example.com/?a=1&amp;b=2" ping="https://example.com/?a=1&amp;b=2" manifest="https://example.com/?a=1&amp;b=2" xlink:href="https://example.com/?a=1&amp;b=2">`
	expect_render(t, &s, "t", &data, want)
}

@(test)
test_url_query_and_fragment_percent_encoding :: proc(t: ^testing.T) {
	Data :: struct {
		q, p, f: string,
	}
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `<a href="/s?q={{ q }}&p={{ p }}#{{ f }}">`)
	d := Data{q = "a b&c=d/é", p = "<x>", f = "a b"}
	expect_render(t, &s, "t", &d, `<a href="/s?q=a%20b%26c%3Dd%2F%C3%A9&p=%3Cx%3E#a%20b">`)
}

@(test)
test_url_path_value_is_attr_escaped :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `<a href="/u/{{ name }}">`)
	data := Test_User{name = `a b"c`}
	expect_render(t, &s, "t", &data, `<a href="/u/a b&quot;c">`)
}

@(test)
test_script_json_escapes_breakout :: proc(t: ^testing.T) {
	Data :: struct {
		val: string,
	}
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "t", `<script>const x = {{json val}};</script>`)
	data := Data{val = "</script><b>&\u2028\u2029"}
	want := `<script>const x = "\u003c\/script\u003e\u003cb\u003e\u0026\u2028\u2029";</script>`
	expect_render(t, &s, "t", &data, want)
}

@(test)
test_unsafe_place_errors :: proc(t: ^testing.T) {
	sources := []string{
		`<style>{{ x }}</style>`,
		`<div style="{{ x }}">`,
		`<div onclick="{{ x }}">`,
		`<div ONLOAD="{{ x }}">`,
		`<img srcset="{{ x }}">`,
		`<iframe srcdoc="{{ x }}">`,
		`<a href={{ x }}>`,
		`<a class={{ x }}>`,
		`<{{ x }}>`,
		`<div{{ x }}>`,
		`<div {{ x }}="a">`,
		`<div class{{ x }}="a">`,
		`<!-- {{ x }} -->`,
		`<script>{{ x }}</script>`,
		`{{json x}}`,
	}
	cols := []int{8, 13, 15, 14, 14, 17, 9, 10, 2, 5, 6, 11, 6, 9, 1}
	for src, i in sources {
		s: Set
		set_init(&s)
		add_template(t, &s, "bad", src)
		expect_view_error(t, &s, "bad", Test_Simple, .Unsafe_Place, 1, cols[i], "bad")
		set_destroy(&s)
	}
}

@(test)
test_safe_html_only_in_text :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "text", `{{ safe }}`)
	add_template(t, &s, "attr", `<a title="{{ safe }}">`)
	add_template(t, &s, "area", `<textarea>{{ safe }}</textarea>`)
	add_template(t, &s, "url", `<a href="{{ safe }}">`)
	add_template(t, &s, "script", `<script>{{ safe }}</script>`)
	add_template(t, &s, "script_json", `<script>{{json safe}}</script>`)
	data := Test_Flag{safe = Safe_Html("<b>ok</b>")}
	expect_render(t, &s, "text", &data, "<b>ok</b>")
	expect_view_error(t, &s, "attr", Test_Flag, .Unsafe_Place, 1, 11, "attr")
	expect_view_error(t, &s, "area", Test_Flag, .Unsafe_Place, 1, 11, "area")
	expect_view_error(t, &s, "url", Test_Flag, .Unsafe_Place, 1, 10, "url")
	expect_view_error(t, &s, "script", Test_Flag, .Unsafe_Place, 1, 9, "script")
	expect_view_error(t, &s, "script_json", Test_Flag, .Unsafe_Place, 1, 9, "script_json")
}

@(test)
test_invalid_utf8_escaping :: proc(t: ^testing.T) {
	Data :: struct {
		x: string,
	}
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "html", `<p>{{ x }}</p>`)
	add_template(t, &s, "js", `<script>{{json x}}</script>`)
	raw := [5]u8{0xff, '<', '>', '&', 0xfe}
	data := Data{x = string(raw[:])}
	eh: strings.Builder
	strings.builder_init(&eh)
	defer strings.builder_destroy(&eh)
	strings.write_string(&eh, `<p>`)
	strings.write_byte(&eh, 0xff)
	strings.write_string(&eh, `&lt;&gt;&amp;`)
	strings.write_byte(&eh, 0xfe)
	strings.write_string(&eh, `</p>`)
	expect_render(t, &s, "html", &data, strings.to_string(eh))
	ej: strings.Builder
	strings.builder_init(&ej)
	defer strings.builder_destroy(&ej)
	strings.write_string(&ej, `<script>"\ufffd\u003c\u003e\u0026\ufffd"</script>`)
	expect_render(t, &s, "js", &data, strings.to_string(ej))
}

@(test)
test_branch_loop_block_include_place_mismatch :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "bad_if", `<div>{{#if truth}}<span{{/if}}</div>`)
	expect_view_error(t, &s, "bad_if", Test_Flag, .Place_Mismatch, 1, 6, "bad_if")
	add_template(t, &s, "bad_else", `{{#if truth}}ok{{else}}<b{{/if}}`)
	expect_view_error(t, &s, "bad_else", Test_Flag, .Place_Mismatch, 1, 16, "bad_else")
	add_template(t, &s, "bad_loop", `{{#each items as it}}{{it}}<b{{/each}}`)
	expect_view_error(t, &s, "bad_loop", Test_Simple, .Place_Mismatch, 1, 1, "bad_loop")
	add_template(t, &s, "part_bad", `<span`)
	add_template(t, &s, "bad_include", `A{{> part_bad}}B`)
	expect_view_error(t, &s, "bad_include", Test_Simple, .Place_Mismatch, 1, 2, "bad_include")
	add_template(t, &s, "bad_block", `{{#block x}}<p{{/block}}`)
	expect_view_error(t, &s, "bad_block", Test_Simple, .Place_Mismatch, 1, 1, "bad_block")
	// Balanced branch in text and attributes is accepted.
	add_template(t, &s, "good_branch", `<div>{{#if truth}}<span>ok</span>{{/if}}</div>`)
	add_template(t, &s, "good_attr", `<a href="{{#if truth}}/x{{/if}}">{{ safe }}</a>`)
	data := Test_Flag{truth = true, safe = Safe_Html("<b>ok</b>")}
	expect_render(t, &s, "good_branch", &data, `<div><span>ok</span></div>`)
	expect_render(t, &s, "good_attr", &data, `<a href="/x"><b>ok</b></a>`)
}

@(test)
test_js_json_inside_string_attack :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "attack", `<script>var a = "{{json a}}";</script>`)
	expect_view_error(t, &s, "attack", Test_Attack, .Unsafe_Place, 1, 18, "attack")
	add_template(t, &s, "app_json", `<script type="application/json">"{{json a}}"</script>`)
	expect_view_error(t, &s, "app_json", Test_Attack, .Unsafe_Place, 1, 34, "app_json")
}

@(test)
test_js_json_refused_in_strings_templates_comments_regex :: proc(t: ^testing.T) {
	cases := []struct {
		name: string,
		src:  string,
		col:  int,
	}{
		{"single", `<script>var a = '{{json a}}';</script>`, 18},
		{"template", "<script>var a = `{{json a}}`;</script>", 18},
		{"template_expr", "<script>var a = `${ {{json a}} }`;</script>", 21},
		{"line_comment", "<script>// {{json a}}\n</script>", 12},
		{"block_comment", `<script>/* {{json a}} */</script>`, 12},
		{"regex", `<script>var r = /{{json a}}/;</script>`, 18},
		{"regex_return", `<script>return /{{json a}}/;</script>`, 17},
		{"escaped_quote", `<script>var a = "x\"{{json a}}";</script>`, 21},
	}
	for c in cases {
		s: Set
		set_init(&s)
		add_template(t, &s, c.name, c.src)
		expect_view_error(t, &s, c.name, Test_Attack, .Unsafe_Place, 1, c.col, c.name)
		set_destroy(&s)
	}
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "division", `<script>var r = a / {{ json a }} / 2;</script>`)
	add_template(t, &s, "after_value", `<script>{{ json a }} / 2;</script>`)
	data := Test_Attack{a = "x"}
	expect_render(t, &s, "division", &data, `<script>var r = a / "x" / 2;</script>`)
	expect_render(t, &s, "after_value", &data, `<script>"x" / 2;</script>`)
}

@(test)
test_js_state_branch_must_match :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "bad", `<script>{{#if truth}}"{{/if}}{{json a}}</script>`)
	expect_view_error(t, &s, "bad", Test_Attack, .Place_Mismatch, 1, 9, "bad")
	add_template(t, &s, "good", `<script>{{#if truth}}"x";{{/if}}{{json a}}</script>`)
	data := Test_Attack{a = "v", truth = true}
	expect_render(t, &s, "good", &data, `<script>"x";"v"</script>`)
}

@(test)
test_url_fixed_prefix_colon_encoded :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "attack", `<a href="j{{a}}">`)
	data := Test_Attack{a = "avascript:alert(1)"}
	expect_render(t, &s, "attack", &data, `<a href="javascript%3Aalert(1)">`)
}

@(test)
test_url_fixed_scheme_value_error :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "attack", `<a href="javascript:go('{{a}}')">`)
	data := Test_Attack{a = `');alert(1)//`}
	expect_view_error(t, &s, "attack", Test_Attack, .Unsafe_Place, 1, 25, "attack")
	add_template(t, &s, "amp_scheme", `<a href="j&a:{{a}}">`)
	expect_view_error(t, &s, "amp_scheme", Test_Attack, .Unsafe_Place, 1, 14, "amp_scheme")
	add_template(t, &s, "allowed", `<a href="https://x/{{a}}">`)
	expect_render(t, &s, "allowed", &data, `<a href="https://x/&#39;);alert(1)//">`)
	add_template(t, &s, "case_space", `<a href="  HT	TP://x/{{a}}">`)
	expect_render(t, &s, "case_space", &data, "<a href=\"  HT\tTP://x/&#39;);alert(1)//\">")
}

@(test)
test_svg_animation_attribute_error :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "attack", `<animate attributeName="href" to="{{a}}"/>`)
	expect_view_error(t, &s, "attack", Test_Attack, .Unsafe_Place, 1, 35, "attack")
}

@(test)
test_meta_refresh_content_value_error :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "attack", `<meta http-equiv="refresh" content="0;url={{a}}">`)
	expect_view_error(t, &s, "attack", Test_Attack, .Unsafe_Place, 1, 43, "attack")
	add_template(t, &s, "reverse", `<meta content="0;url={{a}}" http-equiv="refresh">`)
	expect_view_error(t, &s, "reverse", Test_Attack, .Unsafe_Place, 1, 27, "reverse")
	add_template(t, &s, "description", `<meta name="description" content="{{a}}">`)
	data := Test_Attack{a = "<b>x</b>"}
	expect_render(t, &s, "description", &data, `<meta name="description" content="&lt;b&gt;x&lt;/b&gt;">`)
}

@(test)
test_prefixed_attribute_names :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "url1", `<a x:href="{{a}}">`)
	add_template(t, &s, "url2", `<a xlink:href="{{a}}">`)
	data := Test_Attack{a = "javascript:alert(1)"}
	expect_render(t, &s, "url1", &data, `<a x:href="about:invalid">`)
	expect_render(t, &s, "url2", &data, `<a xlink:href="about:invalid">`)
	cases := []struct {
		name: string,
		src:  string,
		col:  int,
	}{
		{"style", `<div x:style="{{a}}">`, 15},
		{"srcset", `<img x:srcset="{{a}}">`, 16},
		{"srcdoc", `<iframe x:srcdoc="{{a}}">`, 19},
		{"last_colon", `<div x:y:style="{{a}}">`, 17},
	}
	for c in cases {
		add_template(t, &s, c.name, c.src)
		expect_view_error(t, &s, c.name, Test_Attack, .Unsafe_Place, 1, c.col, c.name)
	}
}

@(test)
test_split_name_across_directive_refused :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "click", `<a {{#if a}}on{{/if}}click="{{a}}">`)
	expect_view_error(t, &s, "click", Test_Attack, .Unsafe_Place, 1, 22, "click")
	add_template(t, &s, "href", `<a {{#if a}}hr{{else}}x{{/if}}ef="{{a}}">`)
	expect_view_error(t, &s, "href", Test_Attack, .Unsafe_Place, 1, 31, "href")
	add_template(t, &s, "diff_eq", `<a {{#if a}}hr{{else}}x{{/if}}="{{a}}">`)
	expect_view_error(t, &s, "diff_eq", Test_Attack, .Unsafe_Place, 1, 31, "diff_eq")
	add_template(t, &s, "tag", `<scr{{#if a}}{{/if}}ipt>{{a}}</script>`)
	expect_view_error(t, &s, "tag", Test_Attack, .Unsafe_Place, 1, 21, "tag")
	add_template(t, &s, "endtag", `</di{{#if a}}{{/if}}v>`)
	expect_view_error(t, &s, "endtag", Test_Attack, .Unsafe_Place, 1, 21, "endtag")
	add_template(t, &s, "script_close", `<script>var x=1;</scr{{#if a}}{{/if}}ipt>{{a}}</script>`)
	expect_view_error(t, &s, "script_close", Test_Attack, .Unsafe_Place, 1, 38, "script_close")
	add_template(t, &s, "include", `<a {{> part_on}}click="{{a}}">`)
	add_template(t, &s, "part_on", `on`)
	expect_view_error(t, &s, "include", Test_Attack, .Unsafe_Place, 1, 17, "include")
	add_template(t, &s, "loop", `<a {{#each items as f}}on{{/each}}click="{{x}}">`)
	expect_view_error(t, &s, "loop", Test_Simple, .Unsafe_Place, 1, 35, "loop")
	add_template(t, &s, "block", `<a {{#block x}}on{{/block}}click="{{a}}">`)
	expect_view_error(t, &s, "block", Test_Attack, .Unsafe_Place, 1, 28, "block")
}

@(test)
test_valid_names_around_directives :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "option", `<option {{#if truth}}selected{{/if}}>`)
	add_template(t, &s, "b", `<b {{#if truth}}title{{/if}}>`)
	add_template(t, &s, "loop", `<input {{#each items as f}}hidden {{/each}}>`)
	add_template(t, &s, "same_eq", `<a {{#if truth}}href{{else}}href{{/if}}="{{a}}">`)
	add_template(t, &s, "comment", `<a da{{! c }}ta-x="{{a}}">{{a}}</a>`)
	yes := Test_Flag{truth = true}
	no := Test_Flag{truth = false}
	expect_render(t, &s, "option", &yes, `<option selected>`)
	expect_render(t, &s, "option", &no, `<option >`)
	expect_render(t, &s, "b", &yes, `<b title>`)
	expect_render(t, &s, "b", &no, `<b >`)
	list := Test_Simple{items = []string{"a", "b"}}
	expect_render(t, &s, "loop", &list, `<input hidden hidden >`)
	attack := Test_Attack{a = "javascript:alert(1)", truth = true}
	expect_render(t, &s, "same_eq", &attack, `<a href="about:invalid">`)
	comment_data := Test_Attack{a = "<b>"}
	expect_render(t, &s, "comment", &comment_data, `<a data-x="&lt;b&gt;">&lt;b&gt;</a>`)
	add_template(t, &s, "tight", `<li{{#if truth}} title="{{a}}"{{/if}}>{{a}}</li>`)
	expect_render(t, &s, "tight", &attack, `<li title="javascript:alert(1)">javascript:alert(1)</li>`)
	attack.truth = false
	expect_render(t, &s, "tight", &attack, `<li>javascript:alert(1)</li>`)
	add_template(t, &s, "tight_script", `<script{{#if truth}} async{{/if}}>{{a}}</script>`)
	expect_view_error(t, &s, "tight_script", Test_Attack, .Unsafe_Place, 1, 35, "tight_script")
	add_template(t, &s, "tight_name", `<li{{#if truth}} title="x"{{/if}}onclick="{{a}}">`)
	expect_view_error(t, &s, "tight_name", Test_Attack, .Unsafe_Place, 1, 34, "tight_name")
	add_template(t, &s, "tight_equals", `<li{{#if truth}}="{{a}}"{{/if}}>`)
	expect_view_error(t, &s, "tight_equals", Test_Attack, .Unsafe_Place, 1, 17, "tight_equals")
}

@(test)
test_json_after_ambiguous_slash_refused :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "paren", `<script>if (x) /{{json a}}/.test(y)</script>`)
	expect_view_error(t, &s, "paren", Test_Attack, .Unsafe_Place, 1, 17, "paren")
	add_template(t, &s, "brace", `<script>if (x) {} /{{json a}}/.test(y)</script>`)
	expect_view_error(t, &s, "brace", Test_Attack, .Unsafe_Place, 1, 20, "brace")
	add_template(t, &s, "slash", `<script>{{json a}}</script>`)
	data := Test_Attack{a = "a/b"}
	expect_render(t, &s, "slash", &data, `<script>"a\/b"</script>`)
}

@(test)
test_extended_url_attributes :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(
		t,
		&s,
		"urls",
		`<a longdesc="{{a}}" codebase="{{a}}" classid="{{a}}" archive="{{a}}" usemap="{{a}}" icon="{{a}}" profile="{{a}}" lowsrc="{{a}}" dynsrc="{{a}}">`,
	)
	data := Test_Attack{a = "javascript:alert(1)"}
	expect_render(
		t,
		&s,
		"urls",
		&data,
		`<a longdesc="about:invalid" codebase="about:invalid" classid="about:invalid" archive="about:invalid" usemap="about:invalid" icon="about:invalid" profile="about:invalid" lowsrc="about:invalid" dynsrc="about:invalid">`,
	)
}

@(test)
test_url_slash_prefix_leading_slash_encoded :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "attack", `<a href="/{{a}}">`)
	data := Test_Attack{a = "/evil.example/"}
	expect_render(t, &s, "attack", &data, `<a href="/%2Fevil.example/">`)
	data.a = "\\evil.example/"
	expect_render(t, &s, "attack", &data, `<a href="/%5Cevil.example/">`)
	data.a = "\t\r\n/\\evil.example/"
	expect_render(t, &s, "attack", &data, `<a href="/%09%0D%0A%2F%5Cevil.example/">`)
	data.a = "ok/path"
	expect_render(t, &s, "attack", &data, `<a href="/ok/path">`)
}

@(test)
test_script_html_comment_refused :: proc(t: ^testing.T) {
	s: Set
	set_init(&s)
	defer set_destroy(&s)
	add_template(t, &s, "attack", `<script><!-- <script> </script> {{a}}</script>`)
	expect_view_error(t, &s, "attack", Test_Attack, .Unsafe_Place, 1, 1, "attack")
	add_template(t, &s, "alone", `<script><!-- x --></script>`)
	expect_view_error(t, &s, "alone", Test_Attack, .Unsafe_Place, 1, 1, "alone")
}
