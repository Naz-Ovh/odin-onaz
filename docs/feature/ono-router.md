# The `onaz:ono` router

`router_add` stores definitions. `router_compile` builds flat read-only tables in one block of
the router's allocator. `router_match` reads those tables, allocates nothing, and may run on many
threads at once. A router that is not compiled, or whose compile ran out of memory, finds nothing.

## Match rules

- At every level the order is: static text, then `:param`, then a trailing `*`. A search that
  fails below a node goes back to the next choice. A method that is missing on the best path is
  searched on the next path.
- `HEAD` takes a `HEAD` route if one fits, else the `GET` route.
- A 405 carries `allow`: the methods of all routes that fit the path, in the order of
  `Router_Method`. `GET` adds `HEAD`.
- `*` also matches nothing: `/files/*` matches `/files` and `/files/`, with an empty value.
- A `:param` never matches an empty segment. Trailing and double slashes count as segments.
- Of equal patterns, the first registered wins.

## Tables

| Table | Holds |
| --- | --- |
| slots, text | Routes without parameters, in an open-addressing hash table of the whole path. At most half of the slots are used. Compile tries 16 seeds and keeps the one with the shortest run of used slots (`max_probe`). A hit is always confirmed byte by byte. Up to 4 such routes are scanned without a hash. |
| nodes, kid_bytes, wides | The compressed prefix tree. A node is 32 bytes. Its static children are contiguous. Up to 16 children are found with one 16-byte compare of their first bytes, more with a 256-bit map and a popcount. |
| edges | The `:param` edges of a node, tried in order. Each edge owns the leaf for routes that end with it and the node that follows. Rules for a segment (a pattern, an optional segment) will be more fields here. |
| back | For each node, the nearest ancestor with a choice left, so the search needs no stack. |
| leaves, entries, routes, keys | The routes that end at one place, at most one per method, and the names of their parameters. |

A `:param` edge takes the segment and the slash after it, so the node behind it starts with the
text of the next segment. A route that ends in `*` also puts a key for its base path in the hash
table (for a static base) or a second leaf on the edge or node (for a parameter base), which is
how `*` matches nothing.

## Search

`tree_search` is the straight walk: it follows static children and the only parameter edge of a
node, and returns at the first route that fits. For everything else (several edges, a `*`
that is not alone, a leaf without the wanted method, no way on) it hands over to `search_full`
at the node where it stopped. `search_full` is the same walk with a state machine and the
`back` table. Neither calls itself.

Parameter values are written straight into the caller's `params`; their names are filled in at
the end from the route. Only `param_count` entries are written. A caller reads no others.

## Worst case

- A node is entered at most once. At each node the search tries the static child, then each
  parameter edge, then the `*`, each once.
- A node costs one scan of the segment it takes. So a request costs at most the nodes whose
  text matches the path, times the length of the path. Both are bounded by the table and the
  request size, never by the shape an attacker chooses: no backtracking over pairs of segments.
- The stack is constant. A path takes at most `MAX_PARAMS` values; compile refuses a node where
  more would be needed.
- A hash lookup looks at no more slots than the longest run of used slots, `max_probe`.
  1,000 routes on one level give 14, 10,000 give 12.

## Memory

Size of the one block, measured with `router_compiled_bytes`:

| Routes | Slots | Bytes |
| --- | --- | --- |
| 1 (whole-path routes, 1 to 10,000 on one level) | 1 | 48 |
| 20 | 64 | 1,676 |
| 100 | 256 | 7,324 |
| 1,000 | 2,048 | 65,684 |
| 10,000 | 32,768 | 859,832 |
| 130 (the GitHub REST API shape of the benchmark) | 128 | 10,912 |

`router_compiled_bytes` returns the size of the block. Compile also uses a growing virtual
arena for scratch, freed before it returns.

## Limits

- `MAX_PARAMS` parameters per route. Total pattern text of one router: 256 MiB (`MAX_PATTERN_BYTES`).
- Bounds checks stay on for slices. Turning them off in the search gained under 2%, inside the
  noise of the benchmark, so it was not done. The search also reads through raw pointers (the
  path, the node text, the first bytes of the children). `tables_check` (`router_check.odin`)
  proves at compile time that every index and offset it follows is in range and that the
  padding after the text and first-byte tables exists. If it finds one that is not, compile
  fails and `compiled` stays false.

## Tests and speed

`odin test lib/ono` runs a random comparison with a plain reference matcher in
`router_ref_test.odin` (a failing seed is printed with the table), hostile and mutated paths,
and hash tables up to 10,000 routes. `tools/bench_ono` has the `router-` cases, among them
`router-github-130-*`; `--compare <other binary>` measures against another build.
