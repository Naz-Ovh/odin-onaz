# The `onaz:ono` router

`router_add` stores definitions. `router_compile` builds flat read-only tables in one block of
the router's allocator. `router_match` reads those tables, allocates nothing, and may run on many
threads at once. A router that is not compiled, or whose compile ran out of memory, finds nothing.
The apps use it through `get`, `post`, `all`, `on` and `host` (see the `ono` README).

## Patterns

| Segment | Meaning |
| --- | --- |
| `text` | Static text. |
| `:name` | One non-empty segment, stored under `name`. |
| `:name?` | Like `:name`, but the segment may be missing. Only optional parameters may follow one. |
| `:name{rule}` | One segment that the whole rule matches. `{rule}?` makes it optional. |
| `*` | In the middle: exactly one non-empty segment, stored nowhere. |
| `*` or `*name` | Last: the rest of the path, also nothing. |

A rule is a small regular expression for one segment: literals, `.`, classes (`[a-z]`, `[^0-9]`),
`\d \w`, groups `( )` with `|`, and `+ * ? {m} {m,n}`. Any other special byte needs a backslash.
It has no anchors and no back references.
Rule text, number of states and repeat counts have limits (`MAX_RULE_LEN` and the others in
`lib/ono/router/router_rule.odin`); a rule over a limit is refused when the pattern is added.

## Match rules

- At every level the order is: static text, then the rules (in the order they were first added
  at that place), then the plain `:param`, then a middle `*`, then a trailing `*`. A search that
  fails below a node goes back to the next choice. A method that is missing on the best path is
  searched on the next path. A rule that does not match is not an error: the search goes on.
- A route of the exact method wins over an `all` route on the same path. A method that no route
  names, such as `PURGE`, is answered by `all`.
- `HEAD` takes a `HEAD` route if one fits, else the `GET` route, else the `all` route of the
  place where no `GET` route is.
- A 405 carries `allow`: the methods of all routes that fit the path, standard names first (in the
  order of `Router_Method`), then the custom names in the order they were registered. `GET` adds `HEAD`.
- `*` also matches nothing: `/files/*` matches `/files` and `/files/`, with an empty value.
- A `:param` never matches an empty segment. Trailing and double slashes count as segments.
- Of equal patterns, the first registered wins. A route made from a pattern as written wins over
  one that is only a shorter or slash-toggled form of another pattern.
- Methods are case sensitive. A custom name is an HTTP token of at most 24 bytes; a router can
  have 24 of them. Bit 31 of a method mask is `all`.

## Forms made at compile time

The search has no code for optional parameters or for a trailing slash. `router_compile` adds one
extra pattern for each form (`build_def`):

- `/posts/:type?` is added as `/posts/:type` and as `/posts`. The shorter form takes fewer values.
- With `ignore_slash` (`App_Options.trailing_slash = .Ignore`) each pattern is also added with its
  trailing slash toggled. A pattern that ends in `*` and the root have no such form.

These forms are second in line at their place: a route written out wins over them.

## Tables

| Table | Holds |
| --- | --- |
| slots, text | Routes without parameters, in an open-addressing hash table of the whole path. At most half of the slots are used. Compile tries 16 seeds and keeps the one with the shortest run of used slots (`max_probe`). A hit is always confirmed byte by byte. Up to 4 such routes are scanned without a hash. |
| nodes, kid_bytes, wides | The compressed prefix tree. A node is 32 bytes. Its static children are contiguous. Up to 16 children are found with one 16-byte compare of their first bytes, more with a 256-bit map and a popcount. |
| edges, edge_rules | The `:param` and `*` edges of a node, tried in order. Each edge owns the leaf for routes that end with it and the node that follows. `edge_rules` has, for each edge, the rule it needs, or says plain or middle `*`. A node with such an edge has `NPARAM_RULES` in its `nparam`, so the straight walk leaves it to `search_full`. |
| rules, rule_trans, rule_cls | One DFA for each distinct rule: 256 bytes of byte classes and a table of 16-bit moves, with the accepting states last. `rule_match` reads one byte at a time and allocates nothing. |
| back | For each node, the nearest ancestor with a choice left, so the search needs no stack. |
| leaves, entries, routes, keys | The routes that end at one place, at most one per method (`all` is the last), and the names of their parameters. A route with a middle `*` has `ROUTE_DROPS`: that value is not kept. |
| customs | The custom method names. They belong to the `Router`, not to the block. |

A `:param` edge takes the segment and the slash after it, so the node behind it starts with the
text of the next segment. A route that ends in `*` also puts a key for its base path in the hash
table (for a static base) or a second leaf on the edge or node (for a parameter base), which is
how `*` matches nothing.

## Search

`tree_search` is the straight walk: it follows static children and the only plain parameter edge
of a node, and returns at the first route that fits. For everything else (several edges, a rule, a
`*` that is not alone, a leaf without the wanted method, no way on) it hands over to
`search_full` at the node where it stopped. `search_full` is the same walk with a state machine
and the `back` table. Neither calls itself.

A leaf that has no route of the wanted method answers with its `all` route (`leaf_all`). The
search for `HEAD` skips it; `router_match` then searches again as `GET`.

Parameter values are written straight into the caller's `params`; their names are filled in at
the end from the route. Only `param_count` entries are written. A caller reads no others.

## Worst case

- A node is entered at most once. At each node the search tries the static child, then each
  edge, then the `*`, each once.
- A node costs one scan of the segment it takes, and each rule edge one run of its DFA over that
  segment: one table read per byte, no backtracking, no allocation. So a request costs at most the
  nodes whose text matches the path, times (rules at the node + 1), times the length of the path.
  All of these are bounded by the table and the request size, never by the shape an attacker
  chooses: no backtracking over pairs of segments. A rule on 1 MiB of input is linear (tested).
- The stack is constant. A path takes at most `MAX_PARAMS` values, a middle `*` and the values of
  a host included; compile refuses a node where more would be needed.
- A hash lookup looks at no more slots than the longest run of used slots, `max_probe`.
  1,000 routes on one level give 14, 10,000 give 12.

## Memory

Size of the one block, measured with `router_compiled_bytes`, for patterns without rules:

| Routes | Slots | Bytes |
| --- | --- | --- |
| 1 (whole-path routes, 1 to 10,000 on one level) | 1 | 48 |
| 20 | 64 | 1,676 |
| 100 | 256 | 7,324 |
| 1,000 | 2,048 | 65,684 |
| 10,000 | 32,768 | 859,832 |
| 130 (the GitHub REST API shape of the benchmark) | 128 | 10,912 before the rule tables; 4 more bytes for each edge now |

A rule adds its DFA: 256 bytes of classes and 2 bytes for each state and class. `router_compiled_bytes`
returns the size of the block. Compile also uses a growing virtual arena for scratch, freed before
it returns. An app with host views has one router and one block for each host.

## Limits

- `MAX_PARAMS` values per route. Total pattern text of one router: 256 MiB (`MAX_PATTERN_BYTES`).
- A rule: 256 bytes of text, 1,024 NFA states, 1,024 DFA states, repeats up to 255, 16 levels of groups.
- Bounds checks stay on for slices. Turning them off in the search gained under 2%, inside the
  noise of the benchmark, so it was not done. The search also reads through raw pointers (the
  path, the node text, the first bytes of the children, the rule tables). `tables_check`
  (`lib/ono/router/router_check.odin`) proves at compile time that every index and offset it follows is in range,
  that every rule table has whole rows and no move leaves it, and that the padding after the text
  and first-byte tables exists. If it finds one that is not, compile fails and `compiled` stays
  false.

## Tests and speed

`odin test lib/ono/router` runs two random comparisons with plain reference matchers: `lib/ono/router/router_ref_test.odin`
(static, `:param`, `*`) and `lib/ono/router/router_ref_ext_test.odin` (rules, middle `*`, optional parameters, a
trailing slash that is ignored, custom methods and `all`). A failing seed is printed with the
table. `lib/ono/router/router_check_test.odin` damages tables and expects `tables_check` to refuse them. The app
tests (`app_routing_test.odin`, `app_host_test.odin`) send real requests.

`tools/bench_ono` has the `router-` cases, among them `router-github-130-*` and the cases for a
rule, an optional parameter and `all`; `--compare <other binary>` measures against another build.
