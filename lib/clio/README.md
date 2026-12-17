# onaz:clio

Pure-Odin, zero-allocation CLI parser with a `lexopt`-class tokenizer,
declarative subcommand trees, struct-tag binding, aligned help/version
output, environment fallback, and shell completions.

The core files (`types`, `command`, `lexer`, `parse`, `bind`, `help`,
`complete`) never import `core:os` and build on `js_wasm32` and freestanding
targets. The optional `os.odin` adapter is guarded by `#+build !freestanding`
and `#+build !js`.

```odin
import clio "onaz:clio"
```

## Layers

### 1. Zero-allocation lexer (`lexer.odin`)

`lexer_init(args)` walks `argv[1:]` and yields borrowed slices through
`Token{kind, text, value, has_value}`. `Token_Kind` is `.Short`, `.Long`,
`.Value`, or `.End`.

- Short flag clustering: `-abc` yields `.Short` `a`, `b`, `c`.
- Short attached values: `-ofile` and `-o=file`, or `-o file` through
  `lexer_take_value`.
- Long values: `--port=8080` exposes `token.has_value/token.value`, and
  `lexer_take_value` returns it or consumes the next argument for
  `--port 8080`.
- `--no-flag` is yielded as `.Long` text `"no-flag"`; the parser resolves
  negated booleans.
- `-`, negative numbers (`-1`, `-3.14`, `-1e-9`), and everything after
  `--` are `.Value` tokens.
- `lexer_take_value` never allocates. The lexer keeps no ownership of
  `args`.

### 2. Declarative command tree (`command.odin`, `parse.odin`)

`Command` holds flat slices: `flags: []Flag`, `positionals: []Positional`,
`subcommands: []Command`, plus `name`, `version`, `about`, `aliases`,
`subcommand_required`, and `hidden`. Static tables need no setup or heap.

`Flag` supports `name`, `short`, `kind` (`Bool`, `Int`, `Uint`, `Float`,
`String`, `Count`), `help`, `value_name`, `default_value`, `env`,
`choices`, `aliases`, `required`, `global`, `multiple`, and `hidden`.
`Positional` supports `name`, `kind`, `help`, `value_name`,
`default_value`, `choices`, `required`, `multiple`, and `hidden`.

Parsing entry points:

```odin
res, err := clio.parse_command(&cmd, args, env_fn, env_data, allocator)
defer clio.match_destroy(&res)

res, err := clio.parse_command_into(&cmd, args, slots[:], pos_buf[:], env_fn, env_data)
```

`parse_command` owns its slot and positional storage through `allocator`
and `match_destroy` frees it. `parse_command_into` writes into caller
storage with **zero allocations**. Repeated string flags keep up to four
values inline in `Match_Value` for zero-allocation parsing; `parse_command`
can grow past four with its allocator, while `parse_command_into` returns
`.Out_Of_Memory` when the inline capacity is exceeded.

Lookup helpers: `match_string`, `match_int`, `match_uint`, `match_float`,
`match_bool`, `match_count`, `match_strings`, `match_positional`,
`match_positionals`, `match_subcommand`.

Behavior:

- Global flags (`global = true`) on ancestors are accepted at any nested
  subcommand. Non-global parent flags are rejected after descending.
- The first positional token selects a subcommand when one matches; with
  no positionals declared, unknown tokens return `.Unknown_Subcommand`.
- Bool flags accept `--no-name`. Inline values on bool/count flags return
  `.Too_Many_Values`.
- Resolution order for each flag: explicit argument, then `env` through
  `Env_Lookup_Proc`, then required check, then `default_value`. Positional
  required checks run after flags.
- Choices are validated against `choices`; typos within Damerau-Levenshtein
  distance 2 produce `Parse_Error.suggestion` for flags, subcommands, and
  choices.
- `-h`/`--help` and `-V`/`--version` (when a version is present in the
  command chain) return `.Help_Requested` / `.Version_Requested` with
  `Match_Result.command` pointing at the active command.

`Env_Lookup_Proc` matches `onaz:encoding/dotenv`'s lookup signature. Any
adapter works without making `clio` depend on `core:os`:

```odin
lookup_dotenv :: proc(user_data: rawptr, key: string) -> (string, bool) {
	doc := cast(^dotenv.Document)user_data
	return dotenv.get(doc, key)
}
```

The optional `os.odin` adapter provides `Os_Env_Context`,
`os_env_context_init`, `os_env_context_destroy`, and `os_env_lookup`
(with `env_data = rawptr(&ctx)`). Lookup values are borrowed; the context
owns them until `os_env_context_destroy`.

### 3. Struct-tag binding (`bind.odin`)

```odin
Cfg :: struct {
	port:    int     `clio:"short=p,long=port,env=PORT,default=8080,help=Listen port,required"`,
	verbose: bool    `clio:"short=v,long=verbose,help=Verbose"`,
	output:  string  `clio:"short=o,long=output"`,
	mode:    Mode    `clio:"long=mode,default=Fast"`,
	input:   string  `clio:"pos,help=Input file"`,
}

cfg: Cfg
err := clio.bind_args(args, &cfg, env_fn, env_data)
// parse_struct is an alias for bind_args.
```

Binding supports `bool`, signed/unsigned integer widths with range checks,
`f32`/`f64`, `string`, and enums (choices come from enum names). Tags
accept comma-separated tokens: `short=`, `long=`, `name=`, `env=`,
`default=`, `help=`, `value=`, `pos`, `required`, `optional`, `global`,
`multiple`, `hidden`, and `count`. Fields without a `clio` tag or tagged
`clio:"-"` are left untouched. Standing free stack buffers keep
`bind_args` zero-allocation; string fields borrow from `args` or the env
callback and remain valid while those stay alive. Positional fields are
bound in declaration order and required unless tagged `optional` or given
a `default`.

### 4. Help and completions (`help.odin`, `complete.odin`)

```odin
sb := strings.builder_make()
defer strings.builder_destroy(&sb)
clio.write_help(&sb, &cmd)                    // full path defaults to cmd.name
clio.write_help(&sb, &sub, []string{"app", "sub"})
clio.write_completions(&sb, &cmd, .Bash)      // .Bash, .Zsh, .Fish, .PowerShell
```

`write_help` is deterministic, skips hidden flags/positionals/subcommands,
and renders aligned `Options:`, `Arguments:`, and `Commands:` sections with
defaults, env names, choices, and auto help/version entries. Help and
completion generators keep no global mutable state.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | Errors, env callback, shell enum, match value/result types, scalar parsing, typo distance. |
| `command.odin` | Flat `Command`/`Flag`/`Positional` declarations, matchers, and flag/subcommand lookup helpers. |
| `lexer.odin` | Zero-allocation POSIX/GNU tokenizer. |
| `parse.odin` | Allocating and zero-allocation command parsers. |
| `bind.odin` | `clio` struct-tag reflection binding. |
| `help.odin` | Aligned help formatter. |
| `complete.odin` | Bash, Zsh, Fish, and PowerShell completion generators. |
| `os.odin` | Optional process-environment adapter (`!#js`, `!#freestanding`). |
| `clio_test.odin` | Lexer, parser, help, completion, env, and zero-alloc tests. |
| `clio_bind_test.odin` | Struct binding and bind zero-alloc tests. |

Tests: `odin test lib/clio -collection:onaz=lib` covers clustering,
attached values, `--`/negatives, nested subcommands, globals, choices,
defaults/env, typo suggestions, leaked allocation checks, `bind_args`,
help formatting, all four shell completion scripts, and
`mem.Tracking_Allocator` proofs of zero allocations for `lexer`,
`parse_command_into`, and `bind_args`.

## Benchmark

Release build (`odin build -o:speed -lto:thin -min-link-libs`), same
multi-flag + subcommand argv (`-vv --include src --include=include --port
8080 --ratio 1.5 --mode fast --color serve --host 0.0.0.0 --daemon`),
Ubuntu clang 22.1.8 and Rust 1.100.1, median of three runs:

| Parser | ns/op |
| --- | ---: |
| `clio.lexer` | 107.04 |
| `clio.parse_command_into` | 453.57 |
| `clio.bind_args` (flat flags + positional) | 1508.62 |
| C `getopt_long` (`clang -O3`) | 460.28 |
| Rust `clap` 4.6.10 (`-O3`, thin LTO) | 5034.94 |

The tracking-allocator tests assert zero heap allocations for `lexer`,
`parse_command_into`, and `bind_args` (and zero leaks for `parse_command`,
env fallback, and `os_env_lookup`).
