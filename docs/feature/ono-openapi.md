# The OpenAPI document of `onaz:ono`

`describe` stores the text of one route. `openapi` registers a GET route that sends the document.
`openapi_json` returns the same text. They are in `lib/ono/openapi.odin`;
the document builder is in `lib/ono/middleware/openapi/`.

## When the work happens

- `describe` runs while the app is set up. It writes the schemas at once (through
  `valo/schema_export`) and copies every text into one byte array of the app. The rules are not kept,
  so they may live on the stack of the caller.
- `app_compile` (called by `start`) checks the text against the routes and builds the document.
  The document is kept in memory with an `ETag` (a hash of the text).
- A request for the document sends that text. No other request does any extra work, and an app that
  never calls `describe` or `openapi` keeps one null pointer in `App`.

## One rule list for the check and for the document

The document needs rules only: `v.str("name", ...)`. A rule with a target
(`v.field_str("name", &name, ...)`) points into the stack of a handler, so `describe` refuses it.
Keep one list of rules without targets (as package data or built in the setup proc) for `describe`,
and bind the targets in the handler for the real check. The steps are the same in both.

## Paths

| Pattern | OpenAPI |
| --- | --- |
| `/users/:id{[0-9]+}` | `/users/{id}`, with `pattern: "^(?:[0-9]+)$"` on `id` |
| `/posts/:year?/:month?` | three paths: `/posts`, `/posts/{year}`, `/posts/{year}/{month}`; the ids are `<id>`, `<id>_without_month`, `<id>_without_year_month` |
| `/files/*` or `/files/*rest` | `/files/{wildcard}` or `/files/{rest}`, with a note that it takes the rest of the path |
| `/wild/*/card` | `/wild/{wildcard}/card`, with a note |

Path parameters that `params` does not describe are plain text. A parameter in `params` that the
pattern does not have is an error. Paths are sorted by their text, and operations follow the order
get, put, post, delete, options, head, patch, so the text is the same on every start.

## Paths of one shape

OpenAPI 3.1 treats `/users/{id}` and `/users/{name}` as the same path, so a document may have only
one of them. The shape of a path is the path with every parameter written as `{}`. The document has
one path item for each shape:

- The names come from the first route of the shape. Routes with a `describe` text come first, then
  the routes in the order they were registered. A name that would be used twice in one path gets
  `_2`, `_3` and so on.
- The other routes of the shape keep their own rule, schema and note. Their parameters take the
  names of the path by position, and the description of a renamed parameter says
  "The route calls it name."
- When two routes give the same shape and the same method, one operation stays: the one with a
  `describe` text, else the first registered. This also covers a path that an optional part leaves
  out, such as `/o` from `/o/:x?` and a route `/o`.
- The tests refuse a document that has two paths of one shape.

## Groups and hosts

`openapi` on a group serves the document at the joined path (`/api/openapi.json`), and that route
stays out of the document. `openapi` on a host view serves the document on that host only. The
document still lists the routes of the app, not those of the host, so a route of the app with the
same path stays in it.

## What is left out

- Routes of a host (`host(...)`): `describe` on a host view is an error.
- Custom methods such as `PURGE`: OpenAPI 3.1 has no operation for them. Describing one is an error.
- `all` routes: describe the methods you want (`describe(&app, "GET", pattern, ...)`); an `all` route
  that is not described is not listed.
- Rules that a schema cannot say (`v.check`, `.Trim` and so on) are listed in the `description` of
  the field, in the words of `schema_export`. See its README for the full list.

## Answers of checked input

A route with a `body` gets the answers 400 (not JSON), 415 (wrong content type) and 422 (a rule is
broken). A route that only has `params`, `query` or `headers` gets 422. They use
`application/problem+json` with the schemas `Problem` and `Validation_Problem` in `components`.
Describe an answer with the same status to replace one. Gaps of an answer body that belong to no
field are added to the description of that answer.

## Memory

Every allocation of the build is checked. When memory runs out, `describe` returns false (and the
problem is noted), and `openapi_json` returns `"", false`. A test with an allocator that fails after
n allocations, for n = 0, 1, 2 and so on, checks that each run gives the right document or false,
without a leak.

## Errors

All are noted for `app_error` with the method and pattern, and `start` returns `.Invalid`:

| Problem | When it is found |
| --- | --- |
| route does not exist | start |
| unknown security name | start (or `openapi_json`) |
| route described twice, id used twice, bad method or pattern, parameter not in the pattern, rule with a target, two answers of one status | `describe` |
| `openapi` called twice, path with parameters, bad security name | `openapi` |

The document builder lives in `lib/ono/middleware/openapi/`. App registration, `describe` and serving are in `lib/ono/openapi.odin`.
