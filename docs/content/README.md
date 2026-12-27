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

## Extra facts in reference.yaml

`docs/content/<library>/reference.yaml` adds groups, order and traps
that the code comment cannot say:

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
