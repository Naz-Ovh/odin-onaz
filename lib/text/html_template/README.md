# `onaz:text/html_template`

Safe, precompiled HTML templates for server pages.

Values cannot break out of their place in the page. Parsing, name lookup,
type checks and HTML place checks happen once in `view_make`. `render` walks
one flat list of operations. It never compares names. It allocates only when
`dst` grows.

## API

```odin
Safe_Html :: distinct string           // trusted HTML, written without escaping
Set :: struct { ... }                  // named templates, read-only after adding
View :: struct($T: typeid) { ... }     // one template resolved for data type T

set_init(s: ^Set, allocator := context.allocator)
set_add(s: ^Set, name, source: string) -> (err: Error, ok: bool)
set_destroy(s: ^Set)
view_make(s: ^Set, name: string, $T: typeid) -> (v: View(T), err: Error, ok: bool)
view_destroy(v: ^View($T))
render(v: ^View($T), data: ^T, dst: ^[dynamic]u8) -> bool
```

`set_add` copies the name and source and checks the template syntax.
`view_make` resolves layouts, blocks and includes, checks every path against
the fields of `T`, and checks every value place. All startup errors carry the
template name, a one-based line and column, and a short detail.

A `View` holds no mutable state. Many threads may render one `View` at the
same time, each into its own buffer. `render` returns `false` only when
memory runs out.

`View` includes a small starting reserve estimate for a fresh buffer. For a
hot page, reserve your request buffer once before the call, then reuse it
with `clear(&buf)`.

## Template language

| Form | Meaning |
| --- | --- |
| `{{ user.name }}` | value, escaped for its place |
| `{{#if a.b}} … {{else if !c}} … {{else}} … {{/if}}` | true: `true`, number not 0, non-empty string or list, non-nil pointer |
| `{{#each items as item}} … {{else}} … {{/each}}` | loop; `else` runs for an empty list |
| `{{#each items as item, i}} … {{/each}}` | `i` counts from 0 |
| `{{> name}}` | include another template with current names in scope |
| `{{#extends layout}}` | first thing in a page; fills layout blocks |
| `{{#block title}} … {{/block}}` | block placeholder and default content |
| `{{json path}}` | value as JSON inside `<script>` |
| `{{! note }}` | comment, removed |
| `{{#raw}} … {{/raw}}` | fixed text copied as it is |

Supported value types are `string`, all integer and float types, `bool`,
enums (their name), `Safe_Html`, nested structs, pointers to structs, slices,
dynamic and fixed arrays, and `Maybe(T)`. A nil pointer or an empty `Maybe`
is false and renders as nothing. Field paths pass through pointers and
`Maybe` values. Fields promoted by `using` are found by their short name.

## Safety rules

- Text between tags and quoted attribute values escape `&`, `<`, `>`, `"`, `'`.
- URL attributes (`href`, `src`, `action`, `formaction`, `poster`, `cite`,
  `data`, `background`, `ping`, `manifest`, `xlink:href`) allow only relative
  URLs or `http`, `https`, `mailto`, `tel` at the start. Anything else becomes
  `about:invalid`. Values after a `?` or `#` in fixed text are percent-encoded.
- Inside `<script>` only `{{json …}}` is allowed. It escapes `<`, `>`, `&`,
  U+2028 and U+2029 as `\u` escapes.
- A value is an error inside `<style>`, in `style=`, `on…=`, `srcset=` or
  `srcdoc=`, in an unquoted attribute value, as a tag or attribute name, or
  in an HTML comment.
- `Safe_Html` is allowed only in normal text between tags.
- Every branch of an `if`, a loop body, an include and a block must end in the
  same place (text, tag or attribute) as it began.
- `<textarea>` and `<title>` hold text only. Tags inside them do not change
  the place.
- Include cycles, layout cycles and nesting past the fixed limit are errors.

The package does not know attributes of front-end libraries that run code
(`x-data`, `hx-on`, `@click`) and cannot check them. A value inside
`<script src>` or `<base href>` can still point to another `https` site, so
only trusted values belong there.

## Refused value places

| Place | Result |
| --- | --- |
| Tag or attribute name, HTML comment, markup declaration | error |
| `<style>` element or `style=` attribute | error |
| `on…=` event handler attribute | error |
| `srcset=` or `srcdoc=` attribute | error |
| Unquoted attribute value | error |
| `Safe_Html` outside normal text between tags | error |
| URL attribute with an unsafe fixed scheme, `&` in the fixed scheme, or a bad scheme | error |
| Any attribute of `animate`, `animateMotion`, `animateTransform` or `set` | error |
| `content=` value in a `meta` tag that also has `http-equiv` | error |
| Tag or attribute name split across a directive, or differing branch names before `=` | error |
| `<script>` value without `json`, value in a JS string, template literal, comment or regular expression, or directly after an ambiguous `/` | error |
| `<!--` in fixed text inside `<script>` | error |

## Full example

```odin
package main

import "core:fmt"
import tmpl "onaz:text/html_template"

Row :: struct {
	name:  string,
	qty:   int,
	price: f64,
}

Page :: struct {
	title: string,
	rows:  []Row,
}

main :: proc() {
	s: tmpl.Set
	tmpl.set_init(&s)
	defer tmpl.set_destroy(&s)

	_, _ = tmpl.set_add(&s, "layout", `<!doctype html>
<html>
<head><title>{{#block title}}Site{{/block}}</title></head>
<body>{{#block body}}{{/block}}</body>
</html>`)

	_, _ = tmpl.set_add(&s, "products", `{{#extends layout}}
{{#block title}}{{ title }}{{/block}}
{{#block body}}
<table>
{{#each rows as row, i}}
  <tr><td>{{ i }}</td><td>{{ row.name }}</td><td>{{ row.qty }}</td><td>{{ row.price }}</td></tr>
{{else}}
  <tr><td colspan="4">No rows.</td></tr>
{{/each}}
</table>
{{/block}}`)

	rows := []Row{{name = "apple", qty = 3, price = 1.5}}
	data := Page{title = "Products", rows = rows}

	view, err, ok := tmpl.view_make(&s, "products", Page)
	if !ok {
		fmt.println(err.template, err.line, err.column, err.detail)
		return
	}
	defer tmpl.view_destroy(&view)

	buf: [dynamic]u8
	defer delete(buf)
	for _ in 0 ..< 100 {
		clear(&buf)
		if !tmpl.render(&view, &data, &buf) {
			fmt.println("out of memory")
			return
		}
		fmt.print(string(buf[:]))
	}
}
```

## Tests

From the repository root:

```sh
odin test lib/text/html_template -collection:onaz=lib \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param \
  -vet-nil-deref -vet-uninitialized -vet-atomic-access \
  -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -out:build/.tmp/test_html_template
```
