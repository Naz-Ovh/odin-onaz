# Content folders

`index.yaml` holds the site data, the list of key libraries, and the menu
of the general part. The general pages live in `pages/`. Each key library
(`ono`, `valo`, `clio`, `ui`, `chain`, `pack`) has its own folder.

`<lib>/site.yaml` holds the brand, the landing page, and the menu.
`start.yaml`, `think.yaml`, `why-fast.yaml`, `decisions.yaml` and
`mistakes.yaml` sit in the library folder when they exist. One guide is
one file in `<lib>/guides/`. One recipe is one file in `<lib>/recipes/`.
`reference/` in a library folder holds one reference file per package.
`packages/` holds one file per package.

A menu entry with no file fails validation. A page file in no menu fails
validation. Two pages with one address fail validation.

Addresses: a library page is `/<lib>/docs/<file path without .yaml>`.
A reference page is `/<lib>/docs/reference/<package path>`. A package of
no key library is `/docs/reference/<package path>`. General pages keep
their address. A moved page keeps its old address in `legacy_path`.
The export writes the old address to `data/redirects.json`.

# AI guide style rules (`ai:` blocks)

Every `ai:` block in `docs/content/packages/**/*.yaml` follows these rules:

- Fields: `purpose`, `use_when`, `not_when`, `memory`, `errors`,
  `example_runs` (`true` or `false`), `example` (at most 45 lines) and
  `mistakes` (2 to 4 bullets).
- Write short, plain sentences. State facts only, read from the package
  source and its README; no marketing words or guesses.
- `purpose` says the package's main job in one or two sentences. Put the
  main job first in the example; helpers and advanced paths come later.
- `use_when` and `not_when` name concrete jobs; `not_when` points to the
  better package or approach when one exists.
- `memory` says who owns each value, what must be destroyed or freed, and
  what is borrowed. `errors` names the error type and the common kinds.
- `example` is a complete compiling Odin program. Always free or destroy
  everything it owns on every return path. Asynchronous examples keep their
  state alive and handle the result in the callback; before a callback destroys anything, check the README's callback rules.
- Never write `if cond { defer cleanup() }`: a `defer` runs at the end of its block, so write `defer if cond { cleanup() }`.
- Set `example_runs: true` only when the example needs no network, files
  or window; `check-examples` builds and runs it under a tracking
  allocator. Otherwise set `example_runs: false`.
- Each `mistakes` bullet is one wrong habit followed by the right way:
  `wrong habit -> right way`. Keep every bullet actionable.
- Run `just docs-validate` after editing; it validates fields, checks
  API names and import paths in `lib/`, and checks every example.

## Code block check keys (`setup`, `check`, `check_reason`)

`check-examples` compiles every `lang: odin` code block of every page.
For a `do_dont` item it compiles only the `do` side; the `dont` side is
never compiled. A failure reports the page key, the block title and the
compiler message.

- A complete program (`package main` with a `main` procedure) is checked
  as it is.
- A fragment is checked with what it needs around it. The checker adds
  the `package` line and merges import lines, dropping duplicates. Names
  declared by the first complete program of the page are available to
  later fragments that reference them (transitively), unless the fragment
  declares the same name itself. A fragment made of statements is put
  into one procedure.
- `setup` gives a fragment its surroundings: Odin declarations
  (imports, types, small procedures, package-level variables) placed
  before the block. It is used only by the check and is never shown, on
  the website or in the AI output. Put `setup` on the page for the whole
  page, or on one code or `do_dont` item when that block needs different
  surroundings. Prefer no `setup` when the first complete program of the
  page already provides the names.
- A `setup` may end with one open procedure header, ending in `{`, to
  give statements their context (parameters and return type). The
  checker writes the statements inside it and closes it, adding a zero
  return when the header has results and the fragment falls through.
  Without a header, statements go into a plain procedure.
- A text drawing can name a picture: `lang: text` with `svg: task-choose`. The
  website shows `docs/website/src/lib/diagrams/task-choose.svg`. The terminal and
  the AI text show `code`, so keep both the same.
- A block that really cannot compile alone gets `check: false` with a
  short `check_reason` next to it. Validation fails without the reason,
  with a reason of more than 120 characters, with `setup` on a skipped
  block, or with `setup` on a block whose `lang` is not `odin`. There
  should be very few skipped blocks.
- Checking is compile only (`odin check`, no running). Blocks run in
  batched workspace calls, with a per-package rerun when a chunk fails,
  so the whole command stays fast.

## Symbol comments in code

Reference entries are read from the comment above each public name in
`lib/`. Names and signatures come from the code, so they cannot be wrong.
Write at most five comment lines. The text before the first label is
"Does". A comment without labels is all "Does".

```odin
// param returns the decoded value of a route parameter.
// Fails: 400 when the route has no such parameter or its encoding is bad.
// Memory: valid until the request ends. Copy it to keep it.
// Use: id := ono.param(c, "id") or_return
param :: proc(...)
```

Labels: `Fails:`, `Memory:`, `Thread:`, `Use:`, `See:`. Say what it
does, then when it fails, then who owns the memory. A leading
`<name> returns` becomes "Returns" in the entry.

Run `onaz docs symbol ono.param` to see one entry and
`onaz docs symbols ono --missing` to list names without a comment.

The CLI entry keeps dashed lines and labels.
The text files use a compact form:

```text
### ono.param  lib/ono/extract.odin:16
param :: proc(c: ^Ctx($S), name: string) -> (string, Res)
Returns the decoded value of a route parameter.
Fails: 400 when the route has no such parameter or its encoding is bad.
Memory: valid until the request ends. Copy it to keep it.
Use: id := ono.param(c, "id") or_return
```

An entry with no comment has no comment lines.
An alias entry shows the real symbol.
Only the file path in its heading is the alias file.

Only listed packages go into the exported files.
A library file holds the packages in its `site.yaml` `packages` list.
The general part holds the packages in `packages/` that belong to no
library.
One `symbols.txt` is written for each top folder in `lib/`.
A package that no list names is not exported.
`onaz docs symbol` still finds it.

Internal names go to `<lib>/symbols-internal.txt`.
The last line of `symbols.txt` says so.
Internal means one of these:
a name in the `internal` list of a reference file,
a name that starts with `_`, or
a comment whose text starts with `Internal:`.

A constant or variable value over 14 lines or 600 characters is cut
after its first three lines in every output.
The cut ends with `... // N more lines`.
A struct field that starts with `_` is left out in every output.
The struct then has a `// + N internal fields` line.

## Extra facts in reference files

`docs/content/<library>/reference/<name>.yaml` adds groups, order and
traps that the code comment cannot say.
Each file has its own `package:` line.
The old single `docs/content/<library>/reference.yaml` still works.
Two files for one package are an error:

```yaml
package: onaz:clio
groups:
  - title: Main
    names: [parse_command]
advanced: [lexer_init]
internal: [helper_name]
symbols:
  parse_command:
    use: "res, perr := clio.parse_command(&cmd, args)"
    trap:
      wrong: "..."
      right: "..."
      why: "..."
```

A name that is not in the code is an error. Names in no list belong to
the "main" group. `docs/content/symbols-checked.yaml` lists the
packages where every public name needs a comment; `just docs-validate`
runs `onaz docs check-symbols` and fails when one is missing.
