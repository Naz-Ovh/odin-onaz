# onaz:valo/schema_export

Turns `valo` rules into a JSON Schema (draft 2020-12, the dialect of OpenAPI 3.1).
The schema comes from the same rules the server runs, so the API document and the
checks cannot drift apart.

```odin
import v "onaz:valo"
import se "onaz:valo/schema_export"

fields := []v.Field{
	v.str("name", .Required, .Trim, v.min(3), v.max(64)),
	v.str("email", .Required, .Email),
	v.u8_rule("age", v.range(0, 120)),
}

gaps: [dynamic]se.Gap
defer se.gaps_destroy(&gaps)
buf: [dynamic]u8
defer delete(buf)
if err := se.write_schema(&buf, fields, {strict = true}, &gaps); err != .None {
	// .Too_Deep or .Out_Of_Memory
}
// string(buf[:]) is the schema; each gap says which rule was left out and where.
```

* `write_schema(dst, fields, opts, gaps)` appends one object schema to `dst`. On an
  error `dst` is cut back to its old length.
* `schema(fields, opts, allocator)` returns the same text as one string you free.
* The output is plain JSON with no `$schema` key, so you can put it into a document.
  The same rules give the same bytes. Fields keep the order you gave them.
* Call it once at start-up. It allocates a little (a path, a list of required
  names, one item buffer per `array_of`) and frees all of it.

## One rule: never refuse what valo accepts

The schema may be wider than `valo`, never narrower. When a rule cannot be said
in JSON Schema, it is left out or widened, and a `Gap` tells you where. A `Gap`
has a `path` (`user.tags[]`, `items[].name`) and a static `reason`. Free the paths
with `gaps_destroy`.

`valo` runs a pipe from left to right, and the schema follows that order:

| Step | What the schema does |
| --- | --- |
| Rules before `.Trim`, `.Lower`, `.Upper` | Written as usual. They see the raw text. |
| `.Trim`, `.Lower`, `.Upper` | Gap. The schema describes the text before the change. |
| After `.Trim` | Only a minimum length is written. A longer raw text still passes it. Maximum length, formats, patterns, choices and affixes are left out, with a gap each. |
| After `.Lower` or `.Upper` | Length, formats, `.Hex`, `.Digits`, `.Alpha`, `.Alnum` and `.Semver` are written, because they read both letter cases the same. `.Slug`, `v.prefix`, `v.suffix`, `v.contains` and `v.one_of` are left out, with a gap each. |
| `v.check(...)` | Gap. A proc cannot be written in JSON Schema. |

## Options

| Field | Meaning |
| --- | --- |
| `strict` | The parser runs with `.Strict`. Every object, also the items of `array_of`, gets `"additionalProperties": false`. A nested `v.object(..., .Strict)` is closed on its own, without this option. |
| `rune_len` | The parser runs with `.Rune_Len`. Length steps count code points, so they are written as they are. |

Without `rune_len`, `valo` counts bytes but JSON Schema counts characters. A
character takes 1 to 4 bytes, so:

* A byte maximum `n` is written as `maxLength: n`. Every text that passes the byte
  limit passes this one. (It is wider: multi-byte text can be longer than `n` bytes.)
* A byte minimum `n` is written as `minLength: ceil(n / 4)`.
* Each such step gets a gap, except a minimum of 1 and a maximum of 0, which are exact.

There is no option for "describe the input before transformations": the schema
always describes the input, as the table above shows.

## Types

| `valo` | JSON Schema |
| --- | --- |
| string | `string` |
| bool | `boolean` |
| `i8` `i16` `i32` `i64` `int` | `integer` with `minimum` and `maximum` of the width. 64-bit adds `"format": "int64"`. |
| `u8` `u16` `u32` `u64` `uint` | `integer` from 0 to the width. 64-bit adds `"format": "uint64"`. |
| `f32` `f64` | `number` (the `f32` range is not written; the schema stays wider) |
| `[]T`, `[dynamic]T`, `[N]T`, `array_*` rules | `array` with `items`. A fixed array has `minItems` and `maxItems` equal to `N`. |
| `v.object` | `object` with `properties`, `required`, and `additionalProperties` when strict |
| `v.array_of` | `array` of `object`. The item fields come from the bind proc, called with a zeroed, aligned item. |

Big integers are written as exact integers. Floats are written with the shortest
text that reads back as the same number. A limit of NaN or infinity is read as
`valo` reads it, so a not-finite number never appears.

## Rules

* **Key and null.** A key is in `required` when the field has `.Required` or a
  `v.required(...)` step, and no default. A field with a default is filled in, so
  it is optional. A field with no `.Required` and no `.Optional` is optional.
  `.Nullable` writes `["string","null"]` and adds `null` to `enum` and `const`
  lists. Elements of arrays are never null, whatever their steps say.
* **Empty text.** `.Required`, `.Non_Empty` and `v.required(...)` on text write
  `minLength: 1`. On arrays `.Required` and `.Non_Empty` write `minItems: 1`.
* **Limits.** When several steps set the same limit, the tighter one is written.
  At the same value an exclusive limit wins. Whole-number `v.gt(5)` is `minimum: 6`.
  Limits that cannot hold together are written as they are (`minimum: 1`,
  `maximum: 0`), so nothing passes. Several `multipleOf` go into `allOf`.
* **Formats.** `.Email` `email`, `.Url` `uri`, `.Uuid` `uuid`, `.Ipv4` `ipv4`,
  `.Ipv6` `ipv6`, `.Date_Iso` `date`, `.Rfc3339` `date-time`. A second format goes
  into `allOf`. Many validators treat `format` as a note only, and `valo` is a
  little looser than the RFCs in places (for example it takes `t`, `z` and a space
  in a date-time).
* **Patterns.** `.Slug`, `.Semver`, `.Hex`, `.Digits`, `.Alpha`, `.Alnum` and
  `v.prefix`, `v.suffix`, `v.contains`. Text is escaped for a regular expression,
  then for JSON. Only syntax common to ECMAScript, RE2, PCRE and Python is used.
  A second pattern goes into `allOf`.
* **Choices.** `v.one_of` writes `enum`. Several lists are cut down to the texts
  in all of them.
* **Booleans.** `.Must_Be_True` writes `const: true`.
* **Unique.** `.Unique` on scalars writes `uniqueItems`. On `array_of` it is left
  out with a gap, because `valo` compares item memory, not JSON values.
* **Duplicate names.** `valo` reads the first field of a name; so does the schema,
  and the later one is a gap.

## What the schema does not say

* Coercion (`.Coerce` lets the parser read `"5"` as a number). The schema is for the
  parser without it.
* Messages (`v.msg`, `v.type_msg`) have no meaning in the schema.
* A `Field` with no rule, or with a kind and a rule type that do not match, is
  written as `{}` with a gap.

## Limits

* Objects and `array_of` items nest at most 32 levels. A rule that contains itself
  (an `array_of` whose bind proc binds the same `array_of`) stops with `.Too_Deep`.
* The bind proc of an `array_of` gets a buffer of 32 fields, as in `valo`.
* Allocator errors give `.Out_Of_Memory`.

## Tests

`just test-changed`, or `odin test lib/valo/schema_export -collection:onaz=lib`. The tests check the
exact text for each kind and step, that `njson` reads every schema, and, on
thousands of random inputs per rule set, that whatever `valo.validate_json`
accepts also passes the schema. A small checker in the tests knows the keywords
this package writes.
