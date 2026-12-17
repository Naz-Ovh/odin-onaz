#+build !freestanding
#+build !js

// Tests for onaz:text/markdown: CommonMark, GFM, safety, limits, ANSI, memory.
package markdown

import "core:mem"
import "core:strings"
import "core:testing"

@(private)
expect_html :: proc(t: ^testing.T, src, want: string, opts := DEFAULT_OPTIONS) {
	got, err := to_html(src, opts)
	defer delete(got)
	if err != .None {
		testing.expectf(t, false, "to_html(%q) error: %v", src, err)
		return
	}
	if got != want {
		testing.expectf(t, false, "to_html(%q)\n got: %q\nwant: %q", src, got, want)
	}
}

@(private)
strip_ansi :: proc(s: string) -> string {
	b: strings.Builder
	strings.builder_init(&b)
	i := 0
	for i < len(s) {
		if s[i] == 0x1b && i + 1 < len(s) && s[i + 1] == '[' {
			i += 2
			for i < len(s) && s[i] != 'm' {
				i += 1
			}
			if i < len(s) {
				i += 1
			}
			continue
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b)
}

@(private)
expect_zero_leaks :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, label: string) {
	if len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
		testing.expectf(
			t,
			false,
			"%s: leaks=%d bad_frees=%d",
			label,
			len(track.allocation_map),
			len(track.bad_free_array),
		)
	}
}

@(test)
test_default_options :: proc(t: ^testing.T) {
	o := DEFAULT_OPTIONS
	testing.expect(t, o.gfm_tables && o.gfm_strikethrough && o.gfm_task_lists && o.gfm_autolinks, "GFM defaults")
	testing.expect(t, !o.allow_raw_html, "safe default")
	testing.expect_value(t, o.max_nesting, 64)
}

@(test)
test_headings_and_paragraphs :: proc(t: ^testing.T) {
	expect_html(t, "# One\n## Two ##\n###### Six\n", "<h1>One</h1>\n<h2>Two</h2>\n<h6>Six</h6>\n")
	expect_html(t, "Title\n=====\n\nSub\n---\n", "<h1>Title</h1>\n<h2>Sub</h2>\n")
	expect_html(t, "hello world\n", "<p>hello world</p>\n")
	expect_html(t, "line one\nline two\n", "<p>line one\nline two</p>\n")
	expect_html(t, "a\r\nb\r\n", "<p>a\nb</p>\n")
	expect_html(t, "", "")
}

@(test)
test_emphasis_and_strikethrough :: proc(t: ^testing.T) {
	expect_html(t, "*em* _em_ **strong** __strong__\n", "<p><em>em</em> <em>em</em> <strong>strong</strong> <strong>strong</strong></p>\n")
	expect_html(t, "***both*** **a *b* c**\n", "<p><em><strong>both</strong></em> <strong>a <em>b</em> c</strong></p>\n")
	expect_html(t, "foo_bar_baz a**b**c\n", "<p>foo_bar_baz a<strong>b</strong>c</p>\n")
	expect_html(t, "~~gone~~ ~keep~\n", "<p><del>gone</del> ~keep~</p>\n")
	expect_html(t, "*a _b* c_\n", "<p><em>a _b</em> c_</p>\n")
	off := DEFAULT_OPTIONS
	off.gfm_strikethrough = false
	expect_html(t, "~~gone~~\n", "<p>~~gone~~</p>\n", off)
}

@(test)
test_code_and_escapes :: proc(t: ^testing.T) {
	expect_html(t, "`a < b` and `` ` ``\n", "<p><code>a &lt; b</code> and <code>`</code></p>\n")
	expect_html(t, "`x\ny`\n", "<p><code>x y</code></p>\n")
	expect_html(t, "```odin\nfmt.println(\"hi\")\n```\n", "<pre><code class=\"language-odin\">fmt.println(&quot;hi&quot;)\n</code></pre>\n")
	expect_html(t, "    indented\n    code\n", "<pre><code>indented\ncode\n</code></pre>\n")
	expect_html(t, "~~~\ntilde\n~~~\n", "<pre><code>tilde\n</code></pre>\n")
	expect_html(t, "\\*not em\\* \\<tag> &amp; &#65;\n", "<p>*not em* &lt;tag&gt; &amp; A</p>\n")
	expect_html(t, "a &copy; &#x1F600;\n", "<p>a \xc2\xa9 \xf0\x9f\x98\x80</p>\n")
}

@(test)
test_breaks_and_rules :: proc(t: ^testing.T) {
	expect_html(t, "line  \nbreak\\\nnext\n", "<p>line<br />\nbreak<br />\nnext</p>\n")
	expect_html(t, "***\n\n---\n\n___\n", "<hr />\n<hr />\n<hr />\n")
	expect_html(t, "* * *\n", "<hr />\n")
}

@(test)
test_links_images_and_autolinks :: proc(t: ^testing.T) {
	expect_html(t, "[x](https://e.com \"T\")\n", "<p><a href=\"https://e.com\" title=\"T\">x</a></p>\n")
	expect_html(t, "[x](</a b>)\n", "<p><a href=\"/a b\">x</a></p>\n")
	expect_html(t, "![alt *text*](i.png)\n", "<p><img src=\"i.png\" alt=\"alt text\" /></p>\n")
	expect_html(t, "[a [b](u)](v)\n", "<p>[a <a href=\"u\">b</a>](v)</p>\n")
	expect_html(t, "[![alt](i.png)](https://l)\n", "<p><a href=\"https://l\"><img src=\"i.png\" alt=\"alt\" /></a></p>\n")
	expect_html(t, "[foo]\n\n[foo]: /url \"title\"\n", "<p><a href=\"/url\" title=\"title\">foo</a></p>\n")
	expect_html(t, "[bar][foo] [foo][]\n\n[foo]: /u\n", "<p><a href=\"/u\">bar</a> <a href=\"/u\">foo</a></p>\n")
	expect_html(t, "[missing]\n", "<p>[missing]</p>\n")
	expect_html(t, "[MiXeD  Case][  Foo   Bar ]\n\n[foo bar]: /u\n", "<p><a href=\"/u\">MiXeD  Case</a></p>\n")
	expect_html(t, "<https://x.y> <me@x.com>\n", "<p><a href=\"https://x.y\">https://x.y</a> <a href=\"mailto:me@x.com\">me@x.com</a></p>\n")
	expect_html(t, "see www.example.com/a and https://x.test/q.\n", "<p>see <a href=\"http://www.example.com/a\">www.example.com/a</a> and <a href=\"https://x.test/q\">https://x.test/q</a>.</p>\n")
	off := DEFAULT_OPTIONS
	off.gfm_autolinks = false
	expect_html(t, "www.example.com https://x.test\n", "<p>www.example.com https://x.test</p>\n", off)
}

@(test)
test_blockquotes_lists_and_tasks :: proc(t: ^testing.T) {
	expect_html(t, "> a\n> > b\n", "<blockquote>\n<p>a</p>\n<blockquote>\n<p>b</p>\n</blockquote>\n</blockquote>\n")
	expect_html(t, "> lazy\nline\n", "<blockquote>\n<p>lazy\nline</p>\n</blockquote>\n")
	expect_html(t, "- a\n- b\n", "<ul>\n<li>a</li>\n<li>b</li>\n</ul>\n")
	expect_html(t, "1. a\n2. b\n", "<ol>\n<li>a</li>\n<li>b</li>\n</ol>\n")
	expect_html(t, "3. a\n4. b\n", "<ol start=\"3\">\n<li>a</li>\n<li>b</li>\n</ol>\n")
	expect_html(t, "- a\n\n- b\n", "<ul>\n<li><p>a</p>\n</li>\n<li><p>b</p>\n</li>\n</ul>\n")
	want_nested := "<ul>\n<li>a\n<ol>\n<li>x</li>\n<li>y</li>\n</ol>\n</li>\n<li>b</li>\n</ul>\n"
	expect_html(t, "- a\n  1. x\n  2. y\n- b\n", want_nested)
	expect_html(t, "- [x] done\n- [ ] todo\n", "<ul>\n<li><input type=\"checkbox\" disabled checked /> done</li>\n<li><input type=\"checkbox\" disabled /> todo</li>\n</ul>\n")
	off := DEFAULT_OPTIONS
	off.gfm_task_lists = false
	expect_html(t, "- [x] done\n", "<ul>\n<li>[x] done</li>\n</ul>\n", off)
}

@(test)
test_gfm_tables :: proc(t: ^testing.T) {
	src := "| a | b | c |\n|:--|:-:|--:|\n| 1 | 2 | 3 |\n| x \\| y | `z` | 4 |\n"
	want := "<table>\n<thead>\n<tr>\n<th align=\"left\">a</th>\n<th align=\"center\">b</th>\n<th align=\"right\">c</th>\n</tr>\n</thead>\n<tbody>\n<tr>\n<td align=\"left\">1</td>\n<td align=\"center\">2</td>\n<td align=\"right\">3</td>\n</tr>\n<tr>\n<td align=\"left\">x | y</td>\n<td align=\"center\"><code>z</code></td>\n<td align=\"right\">4</td>\n</tr>\n</tbody>\n</table>\n"
	expect_html(t, src, want)
	off := DEFAULT_OPTIONS
	off.gfm_tables = false
	expect_html(t, "| a | b |\n|---|---|\n", "<p>| a | b |\n|---|---|</p>\n", off)
}

@(test)
test_safe_mode_and_xss :: proc(t: ^testing.T) {
	expect_html(t, "[x](javascript:alert(1))\n", "<p><a href=\"\">x</a></p>\n")
	expect_html(t, "[x](JaVaScRiPt:alert(1))\n", "<p><a href=\"\">x</a></p>\n")
	expect_html(t, "[x](vbscript:msgbox(1))\n", "<p><a href=\"\">x</a></p>\n")
	expect_html(t, "[x](data:text/html,hi)\n", "<p><a href=\"\">x</a></p>\n")
	expect_html(t, "[x](file:///etc/passwd)\n", "<p><a href=\"\">x</a></p>\n")
	expect_html(t, "<javascript:alert(1)>\n", "<p><a href=\"\">javascript:alert(1)</a></p>\n")
	expect_html(t, "[x](java&#115;cript:alert(1))\n", "<p><a href=\"\">x</a></p>\n")
	expect_html(t, "![i](javascript:x)\n", "<p><img src=\"\" alt=\"i\" /></p>\n")
	expect_html(t, "[ok](https://ok)\n", "<p><a href=\"https://ok\">ok</a></p>\n")
	expect_html(t, "<b>bold</b> <script>x</script>\n", "<p>bold x</p>\n")
	expect_html(t, "<div>hidden</div>\n", "")
	raw := DEFAULT_OPTIONS
	raw.allow_raw_html = true
	expect_html(t, "<b>bold</b>\n", "<p><b>bold</b></p>\n", raw)
	expect_html(t, "[x](javascript:alert(1))\n", "<p><a href=\"javascript:alert(1)\">x</a></p>\n", raw)
	expect_html(t, "a < b && \"c\" > d\n", "<p>a &lt; b &amp;&amp; &quot;c&quot; &gt; d</p>\n")
}

@(test)
test_event_stream_and_zero_copy :: proc(t: ^testing.T) {
	src := "hello *world*\n"
	events, err := parse_events(src)
	testing.expect_value(t, err, Error.None)
	defer events_destroy(events)
	testing.expect(t, len(events) == 6, "expected six events")
	testing.expect_value(t, events[0].kind, Event_Kind.Start)
	testing.expect_value(t, events[0].tag, Tag_Kind.Paragraph)
	testing.expect_value(t, events[1].text, "hello ")
	base := uintptr(raw_data(src))
	p := uintptr(raw_data(events[1].text))
	testing.expect(t, p >= base && p < base + uintptr(len(src)), "plain text must borrow src")
	testing.expect_value(t, events[2].tag, Tag_Kind.Emphasis)
	testing.expect_value(t, events[3].text, "world")
	testing.expect_value(t, events[5].tag, Tag_Kind.Paragraph)
	esc, e2 := parse_events("a \\* b\n")
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, esc[1].kind, Event_Kind.Text)
	testing.expect_value(t, esc[1].text, "a ")
	testing.expect_value(t, esc[2].text, "*")
	events_destroy(esc)
	doc, e3 := parse_events("# h\n\n> q\n\n- [x] t\n")
	testing.expect_value(t, e3, Error.None)
	defer events_destroy(doc)
	saw_heading := false
	saw_quote := false
	saw_task := false
	for ev in doc {
		if ev.kind == .Start && ev.tag == .Heading && ev.level == 1 {
			saw_heading = true
		}
		if ev.kind == .Start && ev.tag == .Block_Quote {
			saw_quote = true
		}
		if ev.kind == .Task_Marker && ev.checked {
			saw_task = true
		}
	}
	testing.expect(t, saw_heading && saw_quote && saw_task, "expected heading, quote and task events")
}

@(test)
test_nesting_limit :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b)
	for _ in 0 ..< 100 {
		strings.write_string(&b, "> ")
	}
	strings.write_string(&b, "x\n")
	opts := DEFAULT_OPTIONS
	opts.max_nesting = 8
	h, err := to_html(strings.to_string(b), opts)
	delete(h)
	testing.expect_value(t, err, Error.Limit_Exceeded)
	strings.builder_reset(&b)
	for _ in 0 ..< 100 {
		strings.write_string(&b, "- ")
	}
	strings.write_string(&b, "x\n")
	h2, err2 := to_html(strings.to_string(b), opts)
	delete(h2)
	testing.expect_value(t, err2, Error.Limit_Exceeded)
	strings.builder_destroy(&b)
}

@(test)
test_ansi_renderer :: proc(t: ^testing.T) {
	src := "# Title\n\nSome **bold** and *italic* text with `code` and [link](https://e.com).\n\n- [x] item\n\n| a | b |\n|:--|--:|\n| 1 | 2 |\n\n```\ncode\n```\n"
	out, err := to_ansi(src, 60)
	testing.expect_value(t, err, Error.None)
	defer delete(out)
	testing.expect(t, strings.contains(out, "\x1b["), "expected ANSI escapes")
	plain := strip_ansi(out)
	defer delete(plain)
	testing.expect(t, strings.contains(plain, "Title"), "heading text")
	testing.expect(t, strings.contains(plain, "bold"), "bold text")
	testing.expect(t, strings.contains(plain, "[x] item"), "task marker")
	testing.expect(t, strings.contains(plain, "┌"), "box table top")
	testing.expect(t, strings.contains(plain, "│"), "box table side")
	testing.expect(t, strings.contains(plain, "└"), "box table bottom")
	testing.expect(t, strings.contains(plain, "code"), "code block text")
	long := "one two three four five six seven eight nine ten eleven twelve\n"
	wrapped, werr := to_ansi(long, 20)
	testing.expect_value(t, werr, Error.None)
	defer delete(wrapped)
	wp := strip_ansi(wrapped)
	defer delete(wp)
	lines := strings.split(wp, "\n")
	defer delete(lines)
	for line in lines {
		testing.expect(t, len(line) <= 20, "wrapped line exceeds width")
	}
}

@(test)
test_into_and_ownership :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	src := "# Hi *there* &amp; [x](javascript:alert(1))\n\n- [x] a\n- b\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n> quote\n"

	h, herr := to_html(src, DEFAULT_OPTIONS, alloc)
	testing.expect_value(t, herr, Error.None)
	delete(h, alloc)

	buf: [dynamic]u8
	buf.allocator = alloc
	testing.expect_value(t, to_html_into(&buf, "a *b*", DEFAULT_OPTIONS, alloc), Error.None)
	testing.expect_value(t, string(buf[:]), "<p>a <em>b</em></p>\n")
	testing.expect_value(t, to_html_into(&buf, "c", DEFAULT_OPTIONS, alloc), Error.None)
	testing.expect_value(t, string(buf[:]), "<p>a <em>b</em></p>\n<p>c</p>\n")
	a, aerr := to_ansi(src, 50, DEFAULT_OPTIONS, alloc)
	testing.expect_value(t, aerr, Error.None)
	delete(a, alloc)
	abuf: [dynamic]u8
	abuf.allocator = alloc
	testing.expect_value(t, to_ansi_into(&abuf, "x\n", 20, DEFAULT_OPTIONS, alloc), Error.None)
	delete(abuf)

	ev, eerr := parse_events(src, DEFAULT_OPTIONS, alloc)
	testing.expect_value(t, eerr, Error.None)
	events_destroy(ev, alloc)
	delete(buf)

	expect_zero_leaks(t, &track, "markdown ownership")
	mem.tracking_allocator_destroy(&track)
}
