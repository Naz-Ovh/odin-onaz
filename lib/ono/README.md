# onaz:ono

Hono-inspired, low-overhead web framework over `onaz:net/http/server`
and `onaz:compress/zstd`. Handlers and middleware share one signature:
`proc(c: ^ono.Ctx(State)) -> ono.Res`. A nil `Res` means success, so
fallible extractors work with Odin's native `or_return`. The router is a
read-only table with static > rule > `:param` > `*` > `*wildcard` precedence and
zero allocations during match (see [How route lookup works](#how-route-lookup-works)).
Each loop owns a reusable `vmem.Arena`
and a pooled `Pending_Req` slot; plaintext and `json_raw` bodyless
requests take no per-request heap allocation.

## Quick start

```odin
package main

import "core:fmt"
import "onaz:ono"

App_State :: struct {
	name: string,
}

hello :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	return ono.text(200, c.app.name)
}

echo_id :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	id := ono.param_i64(c, "id") or_return
	q := ono.query_i64(c, "q") or_return
	ono.guard(id > 0, 400, "id must be positive") or_return
	return ono.json(c, 200, struct{ id: i64, q: i64 }{id, q})
}

body_handler :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	v := ono.bind_json(c, struct{ name: string }) or_return
	return ono.text(200, v.name)
}

main :: proc() {
	app := ono.app_init(App_State, App_State{name = "onaz"})
	defer ono.app_destroy(&app)

	ono.get(&app, "/hello", hello)
	ono.get(&app, "/items/:id", echo_id)
	ono.post(&app, "/items", body_handler)

	// listen blocks until a loop ends; port 0 binds an ephemeral port.
	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 2); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

## Routes, groups and middleware

```odin
import "onaz:ono"
import "onaz:ono/middleware"

mw_log :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	_ = ono.header(c, "X-Before", "1")
	r := ono.next(c)
	_ = ono.header(c, "X-Before", "2") // replaces after inner handlers
	return r
}

app := ono.app_init(App_State, App_State{})
defer ono.app_destroy(&app)

ono.use(&app, middleware.cors, middleware.timing, middleware.zstd)
g := ono.group(&app, "/api", mw_log)
ono.group_use(&g, mw_log)
ono.get(&g, "/users/:id", echo_id)
```

Built-in middleware works with zero settings. Each one has a settings struct
(`middleware.Cors`, `middleware.Timing`, …), and the struct goes straight
into `use`, `group` or a route call. See [Middleware pattern](#middleware-pattern).

| Middleware | Effect |
| --- | --- |
| `middleware.Access_Log` | Text or JSON lines from one buffer per loop, written when full, every 4 seconds and on stop. |
| `middleware.Basic` | HTTP Basic login; `middleware.basic_user(c)` returns the accepted name. |
| `middleware.Bearer` | Token from a header, cookie or query; 401 when missing or wrong, 400 when malformed. |
| `middleware.Body_Limit` | Refuses a body over the limit before it is read. The innermost limit wins. |
| `middleware.Cache` | Keeps full `GET` answers per loop; sends `Age` and `X-Cache`. |
| `middleware.Compress` | Negotiates `zstd` or `gzip` by `Accept-Encoding`; compressor state is reused per loop. |
| `middleware.Cors` | CORS headers. A preflight (`OPTIONS` with `Access-Control-Request-Method`) is answered with 204. A plain `OPTIONS` reaches the route. |
| `middleware.Csrf` | Refuses a browser request with an unsafe method from a foreign site with 403. |
| `middleware.Etag` | `ETag`, and 304 for `If-None-Match`, for GET and HEAD answers with status 200. |
| `middleware.Idempotency` | Keeps the first answer of a keyed request and replays it. |
| `middleware.Ip_Filter` | Allows or refuses client addresses, networks and ranges. |
| `middleware.Jwt` | Verifies a JWT with one key or a replaceable `middleware.Jwt_Keys` set; the claims are on the context. |
| `middleware.Language` | Picks a language from path, query, cookie or `Accept-Language`; sets `Content-Language` and `Vary: Accept-Language`. |
| `middleware.Metrics` | Request counters per loop and a Prometheus page at `/metrics`. |
| `middleware.Proxy` | Passes requests to another HTTP server on the same loop, with kept connections and streamed answers. |
| `middleware.Rate` | Limits requests per key across all loops. |
| `middleware.Request_Id` | An ID for each request, in the answer and from `middleware.request_id(c)`. |
| `middleware.Secure_Headers` | Modern security headers; CSP, Permissions-Policy and Reporting-Endpoints when set; `secure_headers.CSP_NONCE` and `secure_headers.nonce(c)` for per-request nonces. |
| `middleware.Session` | Encrypted cookie, bounded shared memory, or Redis session; `session.get(c, key)`, `session.set(c, key, value)` and the other session calls. |
| `middleware.Timeout` | Limits late, blocking and async handlers; answers 504 Gateway Timeout by default. |
| `middleware.Timing` | `X-Response-Time-Us` (microseconds) and `Server-Timing`. Each can be turned off. |
| `middleware.Zstd` | Compresses `Body` answers, sets `Content-Encoding: zstd` and merges `Vary: Accept-Encoding`. |

`middleware.cors`, `middleware.timing` and `middleware.zstd` are ready-made
values of their settings types. `middleware.cors` and `middleware.zstd` take
their settings from `App_Options.cors` and `App_Options.zstd`, so older code
keeps working. To set them for one place, pass a struct:
`ono.use(&app, middleware.Cors{allow_origins = origins[:]})`.

```odin
origins := [2]string{"https://app.example", "https://admin.example"}
app := ono.app_init(App_State, App_State{}, ono.App_Options{
	cors = middleware.Cors{
		allow_origins = origins[:],
		allow_credentials = true,
		expose_headers = "X-Request-Id",
		max_age = 600,
	},
	zstd = middleware.Zstd{
		min_bytes = 128,
		level = 1,
	},
})
ono.use(&app, middleware.cors, middleware.zstd)
```

For a group, pass the settings struct to `group` or `group_use`. When you scope
CORS to a group instead of global `ono.use`, add `ono.options(&g, "/*path", ...)`
so preflight requests enter the group's middleware chain.

The direct calls `ono.cors_with(c, cfg)`, `ono.timing_with(c, cfg)` and
`ono.zstd_with(c, cfg)`, with a `middleware.Cors`, `middleware.Timing` or
`middleware.Zstd` value, still work inside your own middleware procedure. They
check the settings on every request, so a settings struct passed to `use` is faster.

### Language

`middleware.Language` chooses one of its `supported` tags for each request. The
first tag is the fallback. `middleware.language(c)` returns the selected tag, and
`middleware.language_index(c)` returns its place in `supported`, ready for an `onaz:i18n`
catalog in the same order. Without the middleware they return `""` and `0`.

The middleware sends `Content-Language` with the selected supported tag and
adds `Vary: Accept-Language` when the header source decided or could have
decided. A client value is never copied into a header or cookie: only the text
from `supported` is used. Empty, duplicate or invalid `supported` entries are
an `app_error` at start.

| Setting | Default | Meaning |
| --- | --- | --- |
| `supported` | required | Supported tags in order, such as `"en"`, `"pt-BR"`; the first is the fallback. |
| `from` | `Query, Cookie, Header` | Order of places to look: `.Path`, `.Query`, `.Cookie`, `.Header`. |
| `path_param` | `"lang"` | Route parameter name for `.Path`. |
| `query_name` | `"lang"` | Query key for `.Query`. |
| `cookie_name` | `"lang"` | Cookie name for `.Cookie` and `remember`. |
| `remember` | `false` | Keep a language from path or query in the cookie. |
| `skip` | `nil` | Do nothing for a request when it returns true. |

This example serves a list page with a layout, two languages from an `i18n`
catalog and a language switch. `remember = true` saves the switch in the
cookie, so later requests keep the language.

```odin
package main

import "core:fmt"
import "onaz:ono"
import "onaz:ono/middleware"
import i18n "onaz:i18n"
import tmpl "onaz:text/html_template"

Row :: struct {
	name: string,
	qty:  int,
}

Lang_Link :: struct {
	tag:  string,
	name: string,
}

Page :: struct {
	lang:  string,
	title: string,
	empty: string,
	links: []Lang_Link,
	rows:  []Row,
}

App_State :: struct {
	catalog: i18n.Catalog,
	view:    ^tmpl.View(Page),
}

products :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	links: [2]Lang_Link
	for i in 0 ..< 2 {
		info := i18n.lang_info(c.app.catalog, i)
		links[i] = Lang_Link{tag = info.code, name = info.native_name}
	}
	page := Page{
		lang = middleware.language(c),
		title = i18n.get(c.app.catalog, middleware.language_index(c), 0),
		empty = i18n.get(c.app.catalog, middleware.language_index(c), 1),
		links = links[:],
		rows = []Row{{name = "apple", qty = 3}},
	}
	return ono.render(c, c.app.view, &page)
}

main :: proc() {
	// catalog blob: codes, native names, then texts (en: Products / No products.,
	// pt-BR: Produtos / Nenhum produto.)
	blob := "enpt-BREnglishPortugueseProductsNo products.ProdutosNenhum produto."
	code_offsets := [2]u32{0, 2}
	code_lens := [2]u16{2, 5}
	native_offsets := [2]u32{7, 14}
	native_lens := [2]u16{7, 10}
	rtl := [2]bool{false, false}
	text_offsets := [4]u32{24, 32, 44, 52}
	text_lens := [4]u16{8, 12, 8, 15}
	catalog := i18n.Catalog{
		blob = blob,
		language_count = 2,
		key_count = 2,
		default_language = 0,
		lang_code_offsets = code_offsets[:],
		lang_code_lens = code_lens[:],
		lang_native_offsets = native_offsets[:],
		lang_native_lens = native_lens[:],
		lang_rtl = rtl[:],
		text_offsets = text_offsets[:],
		text_lens = text_lens[:],
	}

	set: tmpl.Set
	tmpl.set_init(&set)
	defer tmpl.set_destroy(&set)
	_, _ = tmpl.set_add(&set, "layout", `<!doctype html>
<html lang="{{ lang }}">
<head><title>{{#block title}}Site{{/block}}</title></head>
<body>
<nav>{{#each links as link}}<a href="?lang={{ link.tag }}">{{ link.name }}</a> {{/each}}</nav>
{{#block body}}{{/block}}
</body>
</html>`)
	_, _ = tmpl.set_add(&set, "products", `{{#extends layout}}
{{#block title}}{{ title }}{{/block}}
{{#block body}}
<h1>{{ title }}</h1>
<ul>
{{#each rows as row}}<li>{{ row.name }} x {{ row.qty }}</li>{{else}}<li>{{ empty }}</li>{{/each}}
</ul>
{{/block}}`)
	view, _, ok := tmpl.view_make(&set, "products", Page)
	if !ok {
		return
	}
	defer tmpl.view_destroy(&view)

	supported := [2]string{"en", "pt-BR"}
	app := ono.app_init(App_State, App_State{catalog = catalog, view = &view})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Language{
		supported = supported[:],
		remember = true,
	})
	ono.get(&app, "/products", products)

	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

### CSRF protection

`middleware.Csrf` checks browser requests with unsafe methods. GET, HEAD and OPTIONS pass.
A request with no Origin or Sec-Fetch-Site also passes. `Origin: null` is refused.

| Setting | Meaning |
| --- | --- |
| `trusted_origins` | Additional HTTP or HTTPS origins to allow. |
| `check` | Optional procedure that allows a valid origin. |
| `message` | Response text for a refused request; defaults to `Forbidden`. |
| `skip` | Optional procedure that skips the check. |

```odin
ono.use(&app, middleware.Csrf{trusted_origins = []string{"https://app.example"}})
```

### IP filter

`middleware.Ip_Filter` checks the address returned by `client_address`. A missing address is refused.
Deny entries take precedence over allow entries.

| Setting | Meaning |
| --- | --- |
| `allow` | Addresses, CIDR networks, or inclusive ranges to allow; empty allows all. |
| `deny` | Addresses, networks, or ranges to refuse. |
| `message` | Response text for a refused request; defaults to `Forbidden`. |
| `skip` | Optional procedure that skips the check. |

```odin
ono.use(&app, middleware.Ip_Filter{allow = []string{"192.0.2.0/24", "2001:db8::/32"}})
```

### Request ID

| Setting | Default | Effect |
| --- | --- | --- |
| `header` | `"X-Request-Id"` | Request and response header name. |
| `trust_incoming` | `false` | Accept an incoming ID of 1 to 128 bytes of `[A-Za-z0-9._-]`. |
| `generate` | nil | `proc(r: ^Request, buf: []u8) -> string`; nil uses 32 lower-case hex digits. |
| `skip` | nil | Leave the request untouched when it returns true. |

```odin
ono.use(&app, middleware.Request_Id{trust_incoming = true})
// in a handler: id := middleware.request_id(c)
```

### Access log

| Setting | Default | Effect |
| --- | --- | --- |
| `format` | `.Text` | `.Text` key=value lines, or `.Json` objects. |
| `fields` | seven common fields | Bit set of `.Time`, `.Method`, `.Path`, `.Query`, `.Status`, `.Bytes`, `.Duration`, `.Address`, `.User_Agent`, `.Referer`, `.Request_Id`, `.Route`. |
| `only_slow_ms` | 0 | Keep requests at least this many milliseconds; 0 keeps all. |
| `only_failed` | `false` | Keep requests with status 400 or more. |
| `output` | standard output | `proc(lines: []u8)` called with complete lines. |
| `skip` | nil | Leave the request unlogged when it returns true. |

```odin
import "onaz:ono/middleware/access_log"

ono.use(&app, middleware.Access_Log{
	format = .Json,
	fields = access_log.DEFAULT_FIELDS,
	only_failed = true,
	output = my_log_writer,
})
```

Each loop has its own fixed buffer. Full buffers are written in one call; what waits
is written at the loop's 4 s sweep and when the server stops. The path is the one the
client asked for, also after a rewrite.

### Metrics

| Setting | Default | Effect |
| --- | --- | --- |
| `path` | `"/metrics"` | GET path that serves the Prometheus text 0.0.4 output. |
| `name_prefix` | `""` | Prefix for every metric name. |
| `buckets` | standard ladder | Increasing histogram upper bounds in seconds. |
| `allow` | loopback and Unix | Addresses or networks that may read the endpoint; `"unix"` allows Unix sockets. |
| `skip` | nil | Leave the request uncounted when it returns true. |

```odin
ono.use(&app, middleware.Metrics{name_prefix = "app_"})
// scrape GET /metrics from a local client
```

Each loop counts in its own shard; scraping sums all loops of all running servers of
the app, and a stopped server keeps its totals in a kept total. Labels use the route
pattern, so a path parameter never grows the number of series.

### ETag

| Setting | Default | Effect |
| --- | --- | --- |
| `weak` | `false` | Write `W/"..."` tags instead of strong tags. |
| `hash` | XXH3-64 | `proc(data: []u8) -> u64` for the body tag. |
| `max_bytes` | 1 MiB | Bodies larger than this get no tag. |
| `skip` | nil | Leave the answer without an ETag when it returns true. |

```odin
ono.use(&app, middleware.Etag{})
// GET and HEAD 200 answers get ETag and answer If-None-Match with 304.
// A HEAD answer with an empty body gets no tag.
```

### Security headers

`middleware.Secure_Headers` sends the security headers of a modern site. The zero value
sends the modern defaults: COOP, CORP, Origin-Agent-Cluster, Referrer-Policy, HSTS,
X-Content-Type-Options, X-DNS-Prefetch-Control, X-Download-Options, X-Frame-Options,
X-Permitted-Cross-Domain-Policies and X-XSS-Protection. A header that the handler sets
itself wins over the default.

| Setting | Default | Notes |
| --- | --- | --- |
| `content_security_policy` | not sent | `secure_headers.Csp`; all CSP level 3 directives |
| `content_security_policy_report_only` | not sent | same `secure_headers.Csp` type |
| `permissions_policy` | not sent | `[]secure_headers.Permission`; `allow` takes `self`, `*` or an origin |
| `cross_origin_embedder_policy` | not sent | `true` is a setup error; set a string |
| `cross_origin_opener_policy` | `same-origin` | |
| `cross_origin_resource_policy` | `same-origin` | |
| `origin_agent_cluster` | `?1` | |
| `referrer_policy` | `no-referrer` | |
| `reporting_endpoints` | not sent | `[]secure_headers.Reporting_Endpoint` |
| `strict_transport_security` | `max-age=15552000; includeSubDomains` | |
| `x_content_type_options` | `nosniff` | |
| `x_dns_prefetch_control` | `off` | |
| `x_download_options` | `noopen` | |
| `x_frame_options` | `SAMEORIGIN` | |
| `x_permitted_cross_domain_policies` | `none` | |
| `x_xss_protection` | `0` | |
| `skip` | nil | |

Each `secure_headers.Header_Setting` is `nil` for the default, `false` to leave the header out, `true` for
the default value, or a string for another value. Wrong settings (a CSP source with a line
break, `;` or `,`, a bare keyword such as `self`, an unknown permission form) are an
`app_error`.

A source list may hold `secure_headers.CSP_NONCE`. The middleware then makes a fresh nonce of 16 random
bytes per request, from a small buffer per loop, and replaces each `CSP_NONCE` with
`'nonce-<base64>'`. `secure_headers.nonce(c)` returns the base64 text for templates. A policy without
`CSP_NONCE` is prepared whole and costs no allocation.

```odin
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/middleware/secure_headers"

policy := secure_headers.Csp{
	default_src = []string{"'self'"},
	script_src = []string{"'self'", secure_headers.CSP_NONCE},
}

page :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	nonce := secure_headers.nonce(c)
	body := strings.concatenate({"<script nonce=\"", nonce, "\">...</script>"}, c.arena)
	return ono.html(200, body)
}

ono.use(&app, middleware.Secure_Headers{
	content_security_policy = policy,
	permissions_policy = []secure_headers.Permission{
		{name = "camera"},
		{name = "geolocation", allow = []string{"self", "https://app.example"}},
	},
	reporting_endpoints = []secure_headers.Reporting_Endpoint{
		{name = "default", url = "https://app.example/reports"},
	},
	x_frame_options = "DENY",
})
```

### Compression

`middleware.Compress` picks `zstd` or `gzip` from `Accept-Encoding`, honoring quality values and `*`.
It compresses text, JSON, JavaScript, XML, SVG and similar types by default, never types that are
already compressed. `Vary: Accept-Encoding` is sent when the type could be compressed, a strong
`ETag` becomes weak, and `204`, `304`, `206`, `HEAD` (same headers as `GET`) and
`Cache-Control: no-transform` are respected. Compressor state is reused per loop.

| Field | Default | Meaning |
| --- | --- | --- |
| `encodings` | `.Zstd`, `.Gzip` | Server preference order; the client's quality values pick the encoding. |
| `level` | 0 | 0 uses zstd 3 and the gzip default; 1 to 10 sets the level. |
| `min_bytes` | 256 | Bodies smaller than this are not compressed. |
| `types` | text, JSON, JS, XML, SVG, ... | Media types, with an optional `*`: `text/*` or `application/*+json`. |
| `skip` | nil | `proc(r: ^Request) -> bool`; true passes the request on. |

```odin
ono.use(&app, middleware.Compress{min_bytes = 128, level = 1})
```

Put `compress` before (outside) `cache` and `idempotency` in the chain. The stored answer then stays
plain and canonical, so a cache key with the same encoding serves the canonical answer and a
repeated idempotency key can be compressed for whichever encoding the retry asks for. Both orders
of `cache` and `compress` are correct: the cache key always holds `Accept-Encoding`, and with
`cache` outside `compress` the compressed form is stored and sent again without recompression.

### Response cache

`middleware.Cache` keeps full `GET` answers in each loop's own memory up to `max_bytes`, serves `HEAD`
from them, and evicts the least recently used entries first. The stored answer is ready to send: a
hit rebuilds nothing and copies nothing. It sends `Age` and `X-Cache: HIT` or `MISS`. Requests with
`Authorization` or `Cookie` bypass the cache unless `share_private`; answers with `Set-Cookie`,
`Cache-Control: no-store`, `private` or `no-cache`, `Vary: *`, a per-request secret, or streams are
never stored. The key holds method, host, full path, query, the encoding, the private headers, the
`vary` headers and the custom `key`. Only response headers added or changed after the cache ran are
kept in the stored answer.

| Field | Default | Meaning |
| --- | --- | --- |
| `max_age_seconds` | 60 | Lifetime of an answer; a response `Cache-Control: max-age` can shorten it. |
| `max_bytes` | 4 MiB | Per-loop limit of stored answers. |
| `max_entry_bytes` | 1 MiB | Largest answer to keep (clamped to `max_bytes`). |
| `key` | nil | Extra key text from a `proc(r: ^Request) -> string`. |
| `vary` | nil | Request header names that are part of the key. |
| `statuses` | `{200}` | Answer codes that may be stored. |
| `share_private` | false | Cache requests with `Authorization` or `Cookie`; their values stay in the key. |
| `no_x_cache` | false | Do not send `X-Cache`. |
| `skip` | nil | `proc(r: ^Request) -> bool`; true passes the request on. |

```odin
ono.use(&app, middleware.Cache{max_age_seconds = 30, vary = []string{"Accept-Language"}})
ono.cache_purge(&app, "/users") // From any thread, for example after an update.
```

Register the cache after a login that reads anything other than `Authorization` or `Cookie`, such as an
API key header or an IP filter: a hit answers at once, and what stands behind the cache does not run.

### Idempotency

`middleware.Idempotency` watches requests with an idempotency key (default `Idempotency-Key`) and keeps
the first answer for `lifetime_seconds`. A repeated key with the same method, path, query and body
gets the stored answer with `Idempotency-Replayed: true`. The same key while the first request still
runs gets `409`; the same key with another method, path or body gets `422` (without a `scope`,
`Authorization` and `Cookie` are part of the fingerprint); `401`, `403`, `408`, `409`, `425`, `429`
and `5xx` answers are not kept. Put `compress` before (outside) `idempotency`, so one stored answer
serves different encodings. A repeated key gets the stored page as it was, so inline scripts with an old
CSP nonce do not run in it. All loops agree through sharded locks, `max_bytes` is the shared memory
limit, and an entry in progress is never dropped. With `redis` set, several servers share the keys
through Redis or Valkey instead; see the package README for claims and failure rules.

| Field | Default | Meaning |
| --- | --- | --- |
| `header` | `"Idempotency-Key"` | Request header that carries the key. |
| `required` | false | Refuse a watched request without the key with `400`. |
| `lifetime_seconds` | 86400 | How long a completed entry is kept. |
| `max_bytes` | 4 MiB | Shared memory limit of the store. |
| `methods` | `POST` | HTTP methods that are watched. |
| `scope` | nil | Extra key part from a `proc(r: ^Request) -> string`, such as the user. |
| `skip` | nil | `proc(r: ^Request) -> bool`; true passes the request on. |
| `redis` | nil | A shared `redis_store.Store`; nil keeps the answers in this server's memory. |

```odin
ono.use(&app, middleware.Idempotency{required = true, methods = []string{"POST"}})
```

### Rate limit

`middleware.Rate` limits requests per key across all loops of the server. The table is split into
16 shards (one shard when `max_keys` is below 16), each with its own lock and its part of
`max_keys`, so loops rarely wait on one another. The least recently used key is removed when its
shard is full. The default key is the client address, with IPv6 grouped by /64.

| Setting | Meaning |
| --- | --- |
| `limit` | Requests allowed in the window; defaults to 100. |
| `window_seconds` | Window in seconds; defaults to 60. |
| `key` | Optional procedure that returns the request key. |
| `max_keys` | Maximum remembered keys; defaults to 4096. |
| `on_limit` | Optional answer when the limit is reached; defaults to 429. |
| `no_headers` | Suppress rate-limit headers. |
| `skip` | Optional procedure that skips the limiter. |

```odin
ono.use(&app, middleware.Rate{limit = 100, window_seconds = 60, max_keys = 4096})
```

### Body limit

`middleware.Body_Limit` refuses an oversized request before its body is read. The innermost limit wins,
also across a mounted app, and may be above or below `App_Options.max_body_bytes`.

| Setting | Meaning |
| --- | --- |
| `max_bytes` | Maximum body size in bytes. Zero permits an empty body. |
| `message` | Response text for an oversized body; defaults to `Payload Too Large`. |
| `skip` | Optional procedure that skips this limit when the head is received. |

```odin
ono.post(&app, "/upload", upload, middleware.Body_Limit{max_bytes = 1024 * 1024})
```

Body limits are not supported inside `some`: the framework cannot know which alternative will pass
before the body arrives. Put the limit outside `some`.

### Timeout

`middleware.Timeout` limits late answers and blocking and async handlers. A handler that
computes on the loop itself cannot be interrupted. The tightest limit on a request
wins. `seconds` 0 uses 30, `status` 0 uses 504, and an empty `message` uses
`Gateway Timeout`. A late handler called with `defer_reply(c, 0)` uses this limit;
a positive timeout there only shortens it.

| Setting | Default | Meaning |
| --- | --- | --- |
| `seconds` | `30` | Time limit in seconds for late, blocking and async handlers. |
| `status` | `504` | HTTP status of the timeout answer; 4xx or 5xx. |
| `message` | `"Gateway Timeout"` | Text of the timeout answer. |
| `skip` | `nil` | Do not limit the request when it returns true. |

```odin
ono.use(&app, middleware.Timeout{seconds = 5, status = 503, message = "too slow"})
```

The limit belongs to one request. A middleware in a group or on one route may set a
tighter one. Wrong settings (negative seconds, or a status outside 4xx and 5xx) become
an `app_error`. Put `middleware.Timeout` before any blocking or async middleware in the
chain; a timeout after it cannot limit that handler and is an `app_error`.

### Modular routes

`ono.route(&app, prefix, setup)` wraps `group()` so routes and scoped
middleware live in their own procedure. `ono.use(r, mw)` inside setup adds
middleware only to that group view; it never touches root routes or sibling
groups. Registration order is respected: routes registered before a scoped
`ono.use` call get no extra chain entries for that middleware.

```odin
user_routes :: proc(r: ^ono.App(App_State)) {
	ono.use(r, mw_auth) // scoped to /api/user only
	ono.get(r, "/:id", echo_id)
	ono.post(r, "/create", body_handler)
}

cfg_routes :: proc(r: ^ono.App(App_State), cfg: Cfg) -> int {
	ono.use(r, mw_log)
	ono.get(r, "/show", show_cfg)
	return cfg.code
}

ono.route(&app, "/api/user", user_routes)
code := ono.route(&app, "/cfg", cfg_routes, Cfg{code = 3}) // extra parameter
n := ono.route(&app, "/ret", setup_returning_int)           // return forwarding
```

`route` accepts a setup with or without one extra data parameter, and forwards
its return value when the setup returns one. Calling `route` with a nil app or
setup is a safe no-op.

Because Odin has no generic type aliases, `Handler_Proc` / `Group` cannot be
written as polymorphic type aliases. `group()` returns an `App(State)` view
carrying `_root`, `prefix` and `_group_id`; `ono.get(&g, ...)` works on the
same route registration procs. Route functions take the typed proc signature
directly, and `Body` carries an extra `location` field so `redirect` needs no
context pointer.

## Middleware pattern

`use`, `group`, `group_use`, `route` and every route call (`get`, `post`, `on`,
`all`, …) take `..Middleware(State)`. One value is either a procedure
`proc(c: ^Ctx(State)) -> Res` or the settings struct of a built-in middleware.
Both can stand in the same call:

```odin
import "onaz:ono"
import "onaz:ono/middleware"

ono.use(&app, mw_log, middleware.Timing{no_server_timing = true}, middleware.Cors{
	allow_origins = []string{"https://app.example", "https://*.example.com"},
	allow_credentials = true,
})
```

**Settings.** A settings struct has `skip: Skip` and its own fields. The zero
value is safe and does the usual thing. A wrong setting (such as an origin with
a path) is not an error at the call. It becomes an `app_error` text, and
`start` returns `.Invalid`. The settings are checked, copied and turned into
prepared data once, inside the call that registers them, so they may live on
the stack of a setup procedure. At request time the middleware only reads that
data, so a request pays no check for them.

**Skip.** `Skip :: proc(r: ^Request) -> bool`. When it returns true, the
middleware is passed over. `Ctx(State)` converts to `^Request`, so
`req_header`, `cookie`, `header`, `header_static`, `add_vary`, `arena`,
`set_value`, `value`, `route_pattern` and `client_address` take either one.

**Combinations.** They return a `Middleware(State)`, so they nest:

| Call | Meaning |
| --- | --- |
| `except(&app, skip, a, b)` | Run `a` and `b` unless `skip(r)` is true. |
| `every(&app, a, b)` | Run `a` and `b` in order, as one value. |
| `some(&app, a, b)` | Try `a`, then `b`. The first one that calls `next` lets the request pass. When none does, the answer of the last one is the answer. Headers of a failed part are dropped. |

```odin
is_health :: proc(r: ^ono.Request) -> bool { return r.path == "/health" }

ono.use(&app, ono.except(&app, is_health, auth, middleware.Cors{}))
ono.use(&app, ono.some(&app, basic_auth, bearer_auth))
```

The parts are prepared at once in memory of the app, so a combination can be
stored and used in more than one place until `app_destroy`. `&app` may also be a
group of the app.

**Your own middleware** is a plain procedure. Code after `next(c)` keeps working
as it always did:

```odin
mw_log :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	res := ono.next(c)   // The rest of the chain and the handler run here.
	log.infof("%s %s", c.method, c.path) // Runs after them.
	return res
}
```

That code sees the answer of the chain only. It does not see an answer that the
error handler makes from an `Http_Error`, and it runs before the bytes are sent.
When you need the final answer, or the size sent, register a hook:

```odin
_ = ono.on_answer(c, proc(r: ^ono.Request, res: ^ono.Res, data: rawptr) {
	// The final answer, also one made by the error handler. Change it here.
	// It does not run when the handler started a stream.
})
_ = ono.on_finish(c, proc(r: ^ono.Request, status: u16, body_bytes: int, data: rawptr) {
	// Runs after the answer went to the engine.
})
```

Hooks run in reverse order of registration. A request with no hooks pays one
check. The built-in middleware that reads or changes an answer (`timing`,
`zstd`) uses `on_answer` for this reason. The hook data and anything else a
middleware keeps per request must live in `arena(c)`, which is reset after the
answer. `Ctx` holds no pointer into itself.

**Holding an answer.** An `on_answer` hook that must finish work before the
answer goes out — storing a changed session is the example — pauses the answer
instead of blocking the loop. Inside a hook, on the loop thread, once per hook
run, `answer_hold(r) -> (Answer_Hold, bool)` says so. The hook then returns: no
more hooks run and nothing is sent. Nothing the answer points to is trusted to
last that long: when the hook returns, the answer and the headers set so far
are copied once into the request arena, except texts that already live in that
arena. If that copy fails, the answer goes out as 500 after the remaining
hooks have run.

Later, on the loop thread, `answer_release(hold)` or
`answer_replace(hold, res)` lets the answer go on: the remaining answer hooks
run in their order (they may hold again), then the answer is sent and the
`on_finish` hooks run. The hook that held does not run again. This works for
every answer: a plain handler, an `Http_Error` and the error handler, a late
and a blocking answer, a time-limit answer, a mounted app, a refused
middleware request, and pipelined requests, whose answers stay in order. Keep
the hold in your own state (not the arena, which the wait owns), and release
it from a loop timer or a loop post. A release or replace from inside the
holding hook, before that hook has returned, returns false and the hold goes
on.

`answer_hold` returns false — the hook must finish at once — when a stream has
already started, when the server stops, when the request has no server loop
(a manually built context, as in unit tests), or when the arena has no memory.
A held answer waits at most the late time limit of the app
(`App_Options.late_timeout_seconds`, tightened further by `middleware.Timeout`);
then it goes out as `503` instead. When the client leaves or the server stops
while an answer waits, the finish hooks run once with 499 or 503, everything
is freed, and a later release returns false. A request where no hook holds
pays nothing.

**Headers.** `header(c, name, value)` sets or replaces one and checks the bytes.
A built-in whose value never changes builds a `Static_Header` once with
`static_header(name, value, allocator)` in its prepare procedure, and sends it
with `header_static(c, h)`. The bytes were checked at startup, and the header is
copied as one piece. `header_static_list(c, list)` sends a batch whose names
differ from each other: each is compared only with headers set before the call,
and the rest are appended in one copy. More than 16 headers work: the list grows
in the request arena and never drops one. `add_vary(c, "Origin")` merges a `Vary` token.

**Adding a built-in** takes one file in `lib/ono/middleware/`, with three parts:

1. `<Name>`, the settings type (written `middleware.<Name>` by users), with
   `skip` and a safe zero value.
2. `<name>_prepare(cfg, env: ^Prepare_Env) -> Prepared`. It checks the settings,
   copies each slice and text that it keeps (`clone_texts` for a list),
   allocates its data with `prepared_new(env, Data)` and returns a problem text
   for a wrong setting.
3. `<name>_run(c, data: rawptr, next) -> Res`. It reads its data, does its
   work and calls `next(c)`.

Then add the type to the `Middleware` union and one `case` to the `switch`
in `chain_registry.odin`. Look at `middleware/timing.odin` for the smallest example, and
at `middleware/cors.odin` for one with static headers.

**Client address.** `client_address(r) -> (net.Address, bool)` returns the peer
address. When the peer is a trusted proxy, it reads `App_Options.proxy_header`
(`X-Forwarded-For` by default) from the right and stops at the first address
that is not trusted. `App_Options.trusted_proxies` takes addresses, networks
(`10.0.0.0/8`) and `unix` for a Unix socket peer. An IPv4-mapped IPv6 address
counts as IPv4. The default is no trusted proxy, so a forged header is ignored.
`start` returns `.Invalid` for an entry that is not an address.
In an `on_finish` procedure the client may be gone already, and its address with it:
ask for it in the middleware before `next(c)`.

### Mounted apps

`ono.mount(&app, "/blog", &blog)` joins an app with its own state type under a
prefix. The inner route `/posts/:id` is reached at `/blog/posts/:id`. The inner
app keeps its own state, middleware, error handler, `on_not_found` and 405
answer. It also works when it is started alone.

```odin
Outer_State :: struct {
	title: string,
}

Blog_State :: struct {
	name: string,
}

blog_post :: proc(c: ^ono.Ctx(Blog_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	return ono.text(200, fmt.aprintf("%s %s %s", c.app.name, id, c.path, allocator = c.arena))
}

main :: proc() {
	blog := ono.app_init(Blog_State, Blog_State{name = "blog"})
	defer ono.app_destroy(&blog)
	ono.get(&blog, "/posts/:id", blog_post)

	app := ono.app_init(Outer_State, Outer_State{title = "site"})
	defer ono.app_destroy(&app)
	if !ono.mount(&app, "/blog", &blog) {
		// ono.app_error(&app) says why.
		return
	}
	// Start app here. A request to /blog/posts/7 sees c.path = /posts/7.
}
```

- Middleware runs in this order: outer app, `mount` middleware, inner app,
  route. `full_path(c)` is the path as the client sent it, while `c.path` is the
  path without the prefix. `route_pattern(c)` has the full pattern, such as
  `/blog/posts/:id`. `url_for` of an inner route includes the prefix.
- Prefix parameters such as `/shops/:shop` are readable with `param(c, "shop")`
  inside the inner app. `/blog` and `/blog/` both reach the inner route `/`.
- Request values, response headers, streaming state and hooks are the same
  request on both sides.
- The inner routes join the outer router at compile time, so a request does one
  lookup. An app without a mount pays nothing per request.
- Mounting an app into itself, a cycle, a second mount at the same place, or a
  change after `start` is noted for `app_error` and never crashes.
- The caller owns the inner app. Keep it alive while the outer app exists, and
  destroy the outer app before the inner one (`app_destroy` frees only the
  outer app's data). Do not start or change the inner app while the outer app
  runs.

### Reverse proxy

`middleware.Proxy` passes a request on to another HTTP server. It can be a
route middleware, or the last step of a route call:

```odin
ono.all(&app, "/api/*", middleware.Proxy{
	targets = []string{"http://127.0.0.1:3000"},
	strip_prefix = "/api",
})
```

Targets are `http://host:port`, `http://[::1]:80` or `unix:/path`. Names are
resolved at startup, and an `https` target fails `start` with a clear
`app_error`, because the loop has no TLS client yet. A WebSocket request
(`Upgrade: websocket`) gets `501` for now.

| Setting | Default | Meaning |
| --- | --- | --- |
| `targets` | required | HTTP or Unix targets; several targets take turns by the fewest open requests. A target that cannot connect is left out for 5 seconds. |
| `strip_prefix` | `""` | Path prefix removed before the request is sent, when it matches at a segment boundary. |
| `add_prefix` | `""` | Path prefix put in front of the encoded path. |
| `host` | `""` | `""` uses the host of the target; `"keep"` uses the Host of the client; any other text is that Host. |
| `connect_timeout_ms` | 5000 | Time from start until the request is on a connection. Negative turns it off. |
| `answer_timeout_seconds` | 30 | Longest silence while the target owes bytes. Negative turns it off. |
| `max_idle`, `max_connections` | 16, 256 | Kept connections and open connections for each target and loop. |
| `on_request` | nil | `proc(r: ^Request, up: ^middleware.Proxy_Request)`; change the method, path (with query) and headers before they are sent. |
| `on_response` | nil | `proc(r: ^Request, down: ^middleware.Proxy_Response)`; change the status and headers before they reach the client. |
| `skip` | nil | Pass the request to the next handler when it returns true. |

`middleware.Proxy_Request` has `method`, `path` (the whole target, with its query) and
`headers: [dynamic]Header_Pair`. `middleware.Proxy_Response` has `status` and
`headers: [dynamic]Header_Pair`. Headers may be appended, removed or changed.
The slices and their texts live in the request arena until the request ends.

Every target connection belongs to the request loop of the matching worker:
there is no thread and no blocking call. Kept connections are reused; a stale
one is replaced once, without the client noticing, when no answer byte has
arrived and the method is safe to repeat (`GET`, `HEAD`, `OPTIONS`, `PUT`,
`DELETE`) or nothing was sent. A small complete answer (up to 8 KiB that
arrives with its head in one piece) is sent as one normal `Body` with `Content-Length`, not
streamed. When the head arrives before the rest of the answer, the client gets the head
at once and the answer is streamed. Larger answers are streamed in pieces. A client that writes slowly
pauses the target by pausing its socket, and a target that sends slowly simply
sends slower pieces; only the unaccepted part of the current piece is held.
That held buffer grows in powers of two from 4 KiB, capped at 512 KiB (the
largest piece that the loop receive buffer can deliver). The answer end waits
until every held byte goes out, for a good end and for a broken one alike.
Lengths, chunks, 1xx, 204, 304 and `HEAD` are handled by the upstream client.

`502` is answered when no target can be reached or the answer breaks before its head
went out (after the head, the stream is cut instead), `503`
with `Retry-After: 1` when the target connection limit and wait queue are full,
and `504` when it takes too long. They go through the error handler like any
other `Http_Error`. A client that leaves aborts the request at the target.
`shutdown` waits for running proxy answers and closes kept target connections
so the loop can end; `stop` cuts them. A `middleware.Timeout` limit that
passes before the answer started answers with its status and message. One that
passes after a stream started cuts the stream and the connection, and never
writes a second head.

The outgoing request head is built from the checked parts. `Connection` and the
names it lists, `Keep-Alive`, `Proxy-*`, `TE`, `Trailer`, `Transfer-Encoding`,
`Upgrade`, `Expect: 100-continue` and `Content-Length` are removed in both
directions, and exactly one of length or chunks is sent. Connection header
lists are read once, have at most 32 names, and skip work when they only name
`keep-alive` or `close`; more names get a `400`. The client's own `Connection`
names are removed before the proxy adds its own headers, so a client can never
remove them. `X-Forwarded-For`, `X-Forwarded-Proto` and `X-Forwarded-Host` are
set from the peer, the transport (`http`) and the Host; values sent by the
client are only kept when `App_Options.trusted_proxies` lists its peer. An
answer with two different lengths, or with both length and chunks, is a `502`.
The path is sent as the client sent it, still encoded; `..` after percent
decoding may not leave `add_prefix`, and such a path is a `400`.

## Uploads in pieces

`post_upload` and `put_upload` deliver the body in pieces instead of collecting it.
Middleware runs before `begin`, while the request head is available. A middleware
may defer its decision; the body waits until the chain continues. `begin` and
`piece` return `nil` to continue or a response to refuse. Return a final response
from `begin`, not `later()`; use pause for work that finishes later. The data
passed to `piece` is valid only during that call. On success `end` supplies the
response. After `begin`, a refusal, disconnect or limit calls `cut` to release
any work the upload started.

```odin
app := ono.app_init(ono.Empty, ono.Empty{}, ono.App_Options{
	max_body_bytes = 100 * 1024 * 1024,
})
_ = ono.post_upload(&app, "/upload", ono.Upload(ono.Empty){
	begin = proc(c: ^ono.Ctx(ono.Empty)) -> ono.Res {
		_ = c
		return nil
	},
	piece = proc(c: ^ono.Ctx(ono.Empty), data: []u8) -> ono.Res {
		_, _ = c, data // Consume or copy the piece before returning.
		return nil
	},
	end = proc(c: ^ono.Ctx(ono.Empty)) -> ono.Res {
		_ = c
		return ono.text(200, "received")
	},
	cut = proc(c: ^ono.Ctx(ono.Empty)) {
		_ = c // Release the unfinished work.
	},
}, ono.Upload_Options{max_bytes = 50 * 1024 * 1024})
```

`max_bytes` counts decoded body bytes, including chunked bodies. `max_seconds`
limits the whole upload; `min_bytes_per_second` sets a minimum average rate.
Zero disables each upload-specific limit. Time and rate are checked once per
second. The app's `max_body_bytes` also applies, so raise it for large uploads.
`Expect: 100-continue` is answered after middleware and `begin` accept the head.
After an early refusal, the server sends the response, discards at most 64 KiB
of further input and closes the connection.
Register upload routes on the serving app, its groups or its host views, or
inside a mounted app. A mounted upload sees the inner app's state and path;
the outer app's body limit still applies. When an answer is held by an
`on_answer` hook, leftover input is discarded only after the held answer is
sent, and a client that leaves while it is held ends the request at once.

A callback can call `upload_pause(c)`, which returns a `Late` token and a boolean.
When it succeeds, call `upload_resume(token)` from any thread to resume on the
request's loop. The callback must return promptly; do not block the loop. The
request and its arena remain alive while paused, but anything used by a worker
thread must be that thread's own copy. A token is no longer usable after the
request ends. Limits continue while paused. A disconnect during a pause is
detected when reads resume or a configured time limit ends the request. Set
`max_seconds` when paused work must have a fixed lifetime.

`end` may also pause. It calls `upload_pause(c)` and returns `later()`; after
`upload_resume`, `end` is called again. While `end` is paused the client may
leave, the server may stop, or a time limit may end the request: `cut` then
runs once and `end` is not called again. Returning `later()` from `end`
without pausing answers 500. The optional `drain` callback runs on a resume
before more body reads are allowed. Return `later()` from `drain` to stay
paused without admitting new input; the token from the earlier pause resumes
it again. Return `nil` to continue reading the body.

### Saving files with `post_files`

`post_files` is the ready-made half of uploads. It reads a
`multipart/form-data` body with the streaming parser and writes each file
straight to disk on the app's thread pool. The loop never waits for the disk:
when the disk is slow the client is paused and resumed when the write ends,
and `end` pauses until the last file is linked. Each upload reserves one job
on the pool at `begin`; when the pool is full the upload is refused with 503
before a byte of the body is read, and an accepted upload's later steps can
then never be refused. Each upload holds only a fixed number of small
buffers, so a large file uses the same memory as a small one. Input held
back while the disk catches up is bounded by one receive buffer of the loop
(512 KiB), so a slow disk never answers 413 by itself. A file appears under
its final name only when it is complete: it is written to a temporary name
in the same folder, flushed to disk, and then linked to the final name. An
existing final name answers 409 and is never overwritten. On a file system
without hard links the complete temporary file is instead renamed without
replacement, which is atomic, never overwrites, and never shows a half
written file under the final name. Where neither linking nor that rename is
available (some network drives, and operating systems other than Linux,
Windows and macOS), the upload fails with 500 and no file appears under the
final name. When the upload is refused, cut, or the handler answers with an
error, the files are removed again on the pool: the answer does not wait for
the removal, but `stop` and `app_destroy` return only after these jobs ran,
so no file is left behind. Text fields are read with `form_value` in the
handler, as with ordinary forms.

| Setting | Default | Meaning |
| --- | --- | --- |
| `folder` | required | Folder for the files. It must exist when the route is registered. |
| `max_file_bytes` | 100 MiB | Largest single file. Zero uses the default. Over the limit: 413. |
| `max_total_bytes` | 100 MiB | All files of one request together. Zero uses the default. Over the limit: 413. |
| `max_files` | 100 | Most files per request. Zero uses the default. Over the limit: 413. |
| `types` | empty allows all | Allowed content types, such as `"text/plain"` or `"image/*"`. A wrong type gets 415. |
| `name` | nil | Final file name from the request and the given name. Nil gives a random 32-hex-digit name (128 bits) with no extension from the client. |

The total size of all text fields together is limited to 1 MiB. Over the
limit the answer is 413. A broken multipart body gets 400. A disk problem
gets 500 without the folder path in the answer. A name from `name` must be
one plain file name: no path separator, no `..`, no `:`, no control
characters, not empty, and not a reserved Windows name such as `CON`.
An invalid name gets 500 and nothing is kept on disk. `Saved_File.given_name`
is the file name exactly as the client sent it. It is untrusted text and must
never be used as a path; use `Saved_File.path` for the saved file instead.
The name the client sends is never used as a path by the framework itself.

```odin
save_photo :: proc(c: ^ono.Ctx(App_State), files: []ono.Saved_File) -> ono.Res {
	title, has_title := ono.form_value(c, "title") // Text fields of the same form.
	_ = title
	_ = has_title
	if len(files) == 0 {
		return ono.err(400, "no file")
	}
	return ono.text(200, files[0].path)
}

ono.post_files(&app, "/photos", save_photo, ono.Save_Options{
	folder = "data/photos",
	max_file_bytes = 20 * 1024 * 1024,
	types = []string{"image/*"},
})
```

Register `post_files` on the serving app, its groups or its host views, or
inside a mounted app, as with `post_upload`.

## Late answers

Handlers run on event loops, so a handler that waits stops every other request of its
loop. `defer_reply(c, timeout_seconds)` lets a request be answered later: after a timer,
after a database answer, or from another thread. Return `later()` from the handler after
the reply is prepared. `timeout_seconds` 0 takes `App_Options.late_timeout_seconds`
(default 30); `App_Options.max_late` (default 10,000) caps the waiting answers of each
loop. Over the cap, or with a negative timeout, `defer_reply` returns `false`:

```odin
late, ok := ono.defer_reply(c, 5)
if !ok {
	_ = ono.header(c, "Retry-After", "1")
	return ono.err(503, "busy")
}
```

A waiting request moves its context, request head, body and arena into its own memory
from a pool of the loop. Path values, headers, body, claims, request values and the
current middleware state stay valid. Requests that answer at once do no extra work: the
context has no extra fields, and the dispatch path checks one flag only when a reply was
deferred.

**Call `defer_reply` first, then read from the request. What was read before it must be
read again. What a thread uses must be a copy of its own, because the request can end at
any time. `set_value` values are corrected only for texts directly inside the value, not
behind pointers.**

`late_run(late, run, data)` runs `run` once on the loop of the request with the moved
`Ctx`, and its result is the answer. It may be called from any thread, also on the loop
itself (it always posts, never runs inside the caller). `run` may call `next(c)` to
continue the chain from where `defer_reply` was called. `late_gone(late)` tells from any
thread whether nobody waits for the answer any more. `late_ctx(late)` returns the moved
`Ctx` on the loop, or `nil` after the request ended. A `Late` value is small and stays
safe while the app lives; after the server stopped, `late_run` returns `false`.

`late_run_after(late, milliseconds, run, data)` (loop thread only) schedules `late_run`
after a delay with a timer inside the slot. The timer is stopped when the request ends.
`late_gone(late)` is true if the client left or the answer ended before it fires.

### Timer

```odin
Slow_State :: struct {
	value: int,
}

slow_after_timer :: proc(c: ^ono.Ctx(Slow_State)) -> ono.Res {
	late, ok := ono.defer_reply(c, 5)
	if !ok {
		_ = ono.header(c, "Retry-After", "1")
		return ono.err(503, "busy")
	}
	if !ono.late_run_after(late, 200, proc(c: ^ono.Ctx(Slow_State), data: rawptr) -> ono.Res {
		_ = c
		_ = data
		return ono.text(200, "done later")
	}) {
		return ono.err(500, "timer failed")
	}
	return ono.later()
}
```

### Answer from a thread

```odin
Slow_Job :: struct {
	late: ono.Late(Slow_State),
}

slow_thread_run :: proc(data: rawptr) {
	job := cast(^Slow_Job)data
	// Ask the database or another service here.
	_ = ono.late_run(job.late, proc(c: ^ono.Ctx(Slow_State), d: rawptr) -> ono.Res {
		_ = d
		return ono.text(200, "answered from a thread")
	})
	free(job) // A real app joins or pools its worker threads.
}

slow_from_thread :: proc(c: ^ono.Ctx(Slow_State)) -> ono.Res {
	late, ok := ono.defer_reply(c, 5)
	if !ok {
		_ = ono.header(c, "Retry-After", "1")
		return ono.err(503, "busy")
	}
	job := new(Slow_Job)
	if job == nil {
		return ono.err(500, "out of memory")
	}
	job.late = late
	if thread.create_and_start_with_data(job, slow_thread_run) == nil {
		free(job)
		return ono.err(500, "thread failed")
	}
	return ono.later()
}
```

### Middleware that waits and goes on

A middleware calls `defer_reply` before `next(c)` and returns `later()`. When the wait
ends, its `run` calls `next(c)`, which continues the chain right after that middleware.
Code after `next(c)` in your own middleware runs when `later()` comes back, not at the
real answer, so `on_answer` and `on_finish` are the right place for the final answer. A
part of `some` that answers late is the last part that is tried. Built-in middleware,
combinations such as `some` and `except`, and mounted apps work around late answers;
`on_answer` and `on_finish` run once at the real answer, with hooks of both app sides
for mounted apps.

```odin
User :: struct {
	name: string,
}

Session_Job :: struct {
	late: ono.Late(App_State),
}

session_loaded :: proc(data: rawptr) {
	job := cast(^Session_Job)data
	// Read the session from Redis or another service here.
	_ = ono.late_run(job.late, proc(c: ^ono.Ctx(App_State), d: rawptr) -> ono.Res {
		_ = d
		_ = ono.set_value(c, User{name = "alice"})
		return ono.next(c)
	})
	free(job)
}

session_middleware :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	late, ok := ono.defer_reply(c, 2)
	if !ok {
		_ = ono.header(c, "Retry-After", "1")
		return ono.err(503, "busy")
	}
	job := new(Session_Job)
	if job == nil {
		return ono.err(500, "out of memory")
	}
	job.late = late
	if thread.create_and_start_with_data(job, session_loaded) == nil {
		free(job)
		return ono.err(500, "thread failed")
	}
	return ono.later()
}
```

An answer that comes late still goes through the same end: the error handler, `on_answer`
and `on_finish` run once, whether the answer was immediate, late, from `late_run`, or the
time limit (504 as an `Http_Error`). When the client leaves while the answer waits, only
`on_finish` runs, with status 499. `stream_begin`, `write` and `end` work inside `late_run`
as in a normal handler. `shutdown` waits for late answers within its limit; `stop` ends
them with `on_finish` and status 503, without sending a response. `middleware.Timeout` sets
the time limit, status and message for late, blocking and async handlers (see [Timeout](#timeout)).

Memory of 10,000 waiting requests with ordinary headers (method, host, user agent, accept,
language and connection headers): about 3.7 KB each (measured as process RSS delta, about
3.6 KB of tracked heap). Idle slots and the arena blocks they hold return on the loop
sweep, as with `Pending_Req`.

## Plain, late and blocking handlers

Handlers share one signature, but there are four ways to run them. Pick by what the
handler does:

| Form | Runs on | Use it for | Cost |
| --- | --- | --- | --- |
| Plain `proc(c)` | the loop thread | Quick work that never waits. | Fastest; nothing is copied. |
| Late (`defer_reply`) | the loop thread now, the answer later | Waiting for a timer, a callback or another thread that answers with `late_run`. | The request moves once when it waits. |
| Async (`get_async`, `async`) | a light task on a task worker | Waits with `task.sleep`, `task.yield` or `task.await`, over and over, at no thread each. | A handler copy and one light task; the answer is posted back to the loop. |
| Blocking (`get_blocking`, `blocking`) | a thread from the pool | Database calls, file reads, network calls and other work that blocks. | A handler copy and one pool thread; the answer is posted back to the loop. |

A slow plain handler stops every other request of its loop. A slow late handler does
not stop the loop; its `late_run` callback must stay short. Use an async handler when
the work waits in the task runtime, and a blocking handler when the work itself waits
with blocking calls. A handler that answers at once pays nothing for the other forms.

### Plain

Plain handlers are the default and the fastest. The Quick start above is a complete
app with one. This is the smallest complete example:

```odin
package main

import "core:fmt"
import "onaz:ono"

App_State :: struct {
	name: string,
}

hello :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	return ono.text(200, c.app.name)
}

main :: proc() {
	app := ono.app_init(App_State, App_State{name = "onaz"})
	defer ono.app_destroy(&app)
	ono.get(&app, "/hello", hello)
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

### Late

A late handler returns `later()` after `defer_reply`. The loop can serve other
requests while the answer waits. This complete example answers from a timer:

```odin
package main

import "core:fmt"
import "onaz:ono"

App_State :: struct {
	name: string,
}

slow :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	late, ok := ono.defer_reply(c, 5)
	if !ok {
		_ = ono.header(c, "Retry-After", "1")
		return ono.err(503, "busy")
	}
	if !ono.late_run_after(late, 200, proc(c: ^ono.Ctx(App_State), data: rawptr) -> ono.Res {
		_ = data
		return ono.text(200, c.app.name)
	}) {
		return ono.err(500, "timer failed")
	}
	return ono.later()
}

main :: proc() {
	app := ono.app_init(App_State, App_State{name = "onaz"})
	defer ono.app_destroy(&app)
	ono.get(&app, "/slow", slow)
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

The examples in [Late answers](#late-answers) answer from another thread and from a
middleware that waits and continues the chain.

### Blocking

`get_blocking`, `post_blocking`, `put_blocking`, `patch_blocking`, `delete_blocking`
and `on_blocking` take the same arguments as `get`, `post`, `put`, `patch`, `del`
and `on`. They run the handler on a pool thread. `blocking(handler)` wraps a handler
as a middleware value for `use`, `group`, `some` and `except`. Code after `next(c)`
in a blocking middleware also runs on the pool thread.

```odin
package main

import "core:fmt"
import "onaz:ono"

Report_State :: struct {
	dir: string,
}

report :: proc(c: ^ono.Ctx(Report_State)) -> ono.Res {
	if ono.cancelled(c) {
		return ono.err(499, "cancelled")
	}
	id := ono.param(c, "id") or_return
	// A database query, file read or another blocking call goes here.
	// Check ono.cancelled(c) in long loops.
	return ono.json(c, 200, struct {
		id:   string,
		file: string,
	}{id, c.app.dir})
}

main :: proc() {
	app := ono.app_init(Report_State, Report_State{dir = "/srv/reports"})
	defer ono.app_destroy(&app)
	ono.get_blocking(&app, "/report/:id", report)
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

`App_Options.blocking_threads` sets the most pool threads (0 uses 4 per processor,
at least 8) and `App_Options.blocking_waiting` the most requests waiting for a thread
(0 uses 4096). Negative values are an `app_error`. The pool starts with the first
blocking request of the app: an app that never runs a blocking handler has no pool
thread and no pool memory. When the waiting limit is full, the answer is `503` with
`Retry-After: 1`; the handler does not run, and the answer still goes through the
error handler and hooks. Idle pool threads end after 10 seconds and start again when
needed.

**Time limit and cancellation.** A blocking handler has the same 30 second default
limit as a late answer (`App_Options.late_timeout_seconds` changes it); a
`middleware.Timeout` on the request tightens it and sets the status and message. When the
limit passes the client gets the timeout answer at once, through the error handler
and hooks, while the handler keeps running. The handler can poll `cancelled(r)` and
should stop working; its later result is thrown away. `on_cancel(r, run, data)`
registers a callback that runs on the loop when the request is cancelled (time over,
client gone or `stop`); it returns false outside a blocking handler or after the
request was cancelled. `on_answer` and `on_finish` run once for every answer, also a
timeout, error or lost client. When the client leaves, only `on_finish` runs with
status `499`. Hooks that the handler itself adds with `on_answer` or `on_finish` are
dropped when the time limit came first, because the answer was already sent and the
handler keeps running. Release memory and handles that the handler owns with `defer`
inside the handler, so they are freed when it returns.

`shutdown` waits for blocking handlers within its limit. `stop` cancels them and
waits for the handlers that are running. While a handler runs, only its pool thread
touches its context; the loop owns the answer side and the error handler and hooks.

**Calls allowed on the pool thread.** Read the request and build the answer with
`param`, `param_i64`, `param_u64`, `query`, `query_req`, `query_i64`, `query_or`,
`query_all`, `query_pairs`/`query_next`, `req_header`, `cookie`, `body`,
`bind_json`, `bind_proto`, `form_value`, `form_all`, `form_file`, `valid_json`,
`valid_form`, `valid_query`, `valid_params`, `json`, `json_raw`, `text`, `html`,
`bytes`, `empty`, `redirect`, `err`, `header`, `header_static`, `add_vary`,
`set_cookie`, `value`, `set_value`, `route_pattern`, `full_path`, `url_for`,
`language`, `language_index`, `request_id`, `basic_user`, `client_address`,
`cancelled`, `on_cancel`, `on_answer` and `on_finish`, the session calls
`session.get`, `session.set`, `session.remove`, `session.destroy` and `session.renew`,
and read fields of `Ctx` such as `c.app`, `c.jwt_claims` and
`c.method`/`c.path`/`c.query`/`c.body`. Memory goes in `c.arena`, which belongs to
the handler. Text returned by `session.get` in a blocking handler stays valid until
the handler ends, also after a later `session.set`.

Do not touch loop-owned state or the engine from a blocking handler: no `loop_state`
or `Loop_Part`, no `send_file` or static file handlers, and no `defer_reply`,
`late_run` or `late_run_after`. `send_file` returns `500` with
`send_file is not available in a blocking handler` before it looks at the path.
`stream_begin` returns `false`, `write` and `write_str` return an error, `end`
returns `false`, and `streamed()` becomes a `500`; `sse_begin`, `sse_send` and
`sse_comment` return `false`. `defer_reply`, `late_run` and `late_run_after` return
`false`, and `loop_state` returns `nil`. Session calls do nothing once the time
limit or a stop has cancelled the request.

**Middleware order with blocking.** Built-in middleware whose `run` needs loop state
cannot come after a `blocking(...)` step in the same chain: `cache`, `metrics`,
`request_id`, `idempotency` and `timeout` are an `app_error` there, which names the
middleware and says to put it before the blocking one. `access_log`, `compress`,
`timing`, `rate`, `session`, `basic`, `bearer`, `jwt`, `language`, `cors`, `csrf`,
`ip_filter`, `etag`, `secure_headers` and `body_limit` are safe there and stay
allowed. Their hooks run on the loop after the handler ends, so hooks added after a
blocking step are dropped when the time limit came first. Put response middleware
before the blocking step when it must also cover timeout and lost-client answers. A
`get_blocking` route keeps all its middleware before the handler on the loop.

### Async

`get_async`, `post_async`, `put_async`, `patch_async`, `delete_async`, `del_async`
and `on_async` take the same arguments as `get`, `post`, `put`, `patch`, `del` and
`on`. They run the handler as a light task from `onaz:task/async` instead of on the
loop. `async(handler)` wraps a handler as a middleware value for `use`, `group`,
`some` and `except`, just like `blocking(handler)`. While the handler waits, its
worker runs other tasks, so thousands of waiting handlers cost no threads. When the
handler returns, the answer is posted back to the loop and sent there.

```odin
package main

import "core:fmt"
import "core:time"
import "onaz:ono"
import task "onaz:task/async"

App_State :: struct {}

build_report :: proc(x: int) -> int {
	// Heavy work goes here; it runs under task.thread below.
	return x * 2
}

show :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	task.sleep(20 * time.Millisecond)                       // uses no thread
	data := task.await(task.thread(build_report, 42))       // heavy part on another thread
	return ono.json(c, 200, data)
}

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)
	ono.get_async(&app, "/report", show)
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

| Form | Runs on | Use it when |
| --- | --- | --- |
| `get` | the loop thread | The handler is quick and never waits. It is the fastest form. |
| `get_async` | a light task | The handler waits with `task.sleep`, `task.yield` or `task.await`, again and again, and each wait must hold no thread. |
| `get_blocking` | a pool thread | The handler makes blocking calls itself, such as a database, a file or a socket call that waits without `task`. |

A handler that computes for long belongs in `task.thread`: awaiting it from an async
handler keeps the light worker free, while the heavy work runs on a pool thread. Do
not compute for long on a light worker, and do not block a light worker with a long
call that never waits in the task runtime.

The task runtime starts at the first `listen` (or `start`, or test client) of an app
that has an async route or an `async(...)` middleware. An app without one starts no
task thread and takes no task memory. If the program already started the task
runtime itself, the app uses that one, and `ono` never stops it. Such a runtime needs
more than one worker or `own_threads`; with one worker `listen` returns `.Invalid`. While a handler
waits it may resume on another worker thread, so nothing may keep a thread-local
value over its run; in exchange the request stays readable after each wait, the
request arena stays valid until the answer is sent, and `context.temp_allocator`
inside the handler is the task's own. Memory for a request is taken from the loop
pools when the handler starts and given back when it ends, as for a blocking handler.

`App_Options.max_async` sets the most async handlers in flight per loop; 0 uses
100,000. Over the limit the loop answers `503` with `Retry-After: 1`, and the handler
does not run. A negative value is an `app_error`. The time limit, `cancelled(c)`,
`on_cancel`, the error handler, hooks, a lost client, `shutdown` and `stop` behave
exactly as for blocking handlers. The middleware order rule is the same too:
`cache`, `metrics`, `request_id`, `idempotency` and `timeout` cannot stand after an
`async(...)` step in one chain. A `get_async` route keeps all its middleware before
the handler on the loop. `later()` and `streamed()` answers from an async handler
become `500`, as with blocking handlers.

## WebSocket routes

### Chat in 15 lines

`ws_room` is the easy layer. It subscribes each connection to its room topic (the URL path by
default), replays the recent history to a new member first, and broadcasts each text message to
every member on every loop. `no_echo` leaves the sender out, `history` keeps the last messages
(bounded by count, by `WS_ROOM_HISTORY_MAX_BYTES`, 64 KiB per room, and by `max_history_bytes`
for all rooms of the app).

```odin
Chat_State :: struct {
	joined: int,
}

main :: proc() {
	app := ono.app_init(Chat_State, Chat_State{})
	defer ono.app_destroy(&app)
	ono.ws_room(&app, "/chat/:room", ono.Ws_Room(Chat_State){history = 50, no_echo = true},
		ono.Ws_Options{compress = true})
	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 4); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

A browser page needs only the built-in `WebSocket`:

```html
<input id="m" autofocus><pre id="log"></pre>
<script>
const ws = new WebSocket("ws://" + location.host + "/chat/lobby")
ws.onmessage = e => log.textContent += e.data + "\n"
m.onkeydown = e => {
  if (e.key === "Enter") { ws.send(m.value); m.value = "" }
}
</script>
```

### Handlers and connection state

`ono.ws(&app, pattern, handlers, opts, ..middleware)` serves WebSocket connections on the same
port and loops as the HTTP routes. The route's middleware chain runs first, as for any request;
only when it lets the request through is the connection upgraded. Refusals are `Http_Error`
values, so the app's error handler and hooks see them: a missing upgrade or a wrong version
answers `426` (with `Upgrade: websocket`, and `Sec-WebSocket-Version: 13` for the version), a
broken upgrade `400`, a refused origin `403`, and `max_connections` `503`.

`Ws(State)` has the app state `app`, your `data: rawptr`, `path`, `full_path`, `pattern`,
`request_id`, `language`, `language_index`, and the middleware data that login or auth
middleware left: `ws_param`, `ws_param_i64`, `ws_param_u64`, `ws_value`, `ws_claims`,
`ws_jwt_header`, `ws_jwt_payload`, `ws_jwt_verified`, `ws_session_get` and `ws_basic_user`.
`ws_arena(ws)` returns an arena allocator that lives until the connection closes.
`open` runs once after the handshake; `message` gets each complete message (`data` is valid
only during the call); `close` runs once for each `open`; `drain` runs when backpressure drains.
`ws_send` and `ws_send_binary` return `Sent`, `Full` (dropped by backpressure), `Closed` or
`Invalid` (the data is not valid for the send, such as bad UTF-8 text or JSON that cannot be
marshaled); `ws_close` starts the close handshake; `ws_join` and `ws_leave` manage engine topics.

```odin
Echo_Conn :: struct {
	room: string,
}

echo_open :: proc(ws: ^ono.Ws(App_State)) {
	ws.data = new(Echo_Conn, ono.ws_arena(ws))
}

echo_message :: proc(ws: ^ono.Ws(App_State), kind: ono.Ws_Kind, data: []u8) {
	conn := (^Echo_Conn)(ws.data)
	switch kind {
	case .Text:
		if room, ok := ono.ws_param(ws, "room"); ok && conn != nil {
			conn.room = room // Decoded once, in the connection memory.
		}
		_ = ono.ws_send(ws, string(data))
	case .Binary:
		_ = ono.ws_send_binary(ws, data)
	}
}

echo_close :: proc(ws: ^ono.Ws(App_State), code: u16, reason: string) {
	_ = ws
	_ = code
	_ = reason
}

ono.ws(&app, "/room/:room", ono.Ws_Handlers(App_State){
	open = echo_open, message = echo_message, close = echo_close,
}, ono.Ws_Options{
	origins = []string{"https://app.example"}, // Same Host or listed origins; "*" allows all.
	protocols = []string{"chat.v2", "chat.v1"}, // The route's first protocol the client offers is answered.
	max_message = 64 * 1024, // 0 uses 16 MiB.
	max_waiting = 64 * 1024, // Send buffer bytes; -1 is no limit.
	idle_seconds = 60, // 0 is off.
	compress = true, // permessage-deflate, shared compressor when possible.
	max_connections = 1000, // Per route and loop; over it answers 503.
})
```

The default origin check refuses a browser request whose `Origin` does not match `Host`: it
answers `403`, so another site cannot open a socket with the user's cookies. A request without
`Origin` passes. Wrong options are noted for `app_error` and `start` returns `.Invalid`.

| `Ws_Options` setting | Default | Limit and meaning |
| --- | --- | --- |
| `origins` | same origin only | A request with no `Origin` passes. Each entry is `"*"` (any origin), `"null"`, or `http://host[:port]` / `https://host[:port]`; a bad entry is an `app_error`. |
| `protocols` | `nil`, none asked | Each name must be a token. The route's first protocol that the client offers is answered. |
| `max_message` | 0 uses 16 MiB | Largest message in bytes; negative is an `app_error`. A larger message closes with `1009`. |
| `max_waiting` | 0 uses 64 KiB | Send buffer limit in bytes per connection; `-1` is no limit, below `-1` is an `app_error`. Over it a send returns `Full`. |
| `idle_seconds` | 0 is off | Close an idle connection after this many seconds; 0 to 1020, outside is an `app_error`. |
| `compress` | `false` | `true` negotiates permessage-deflate, with one shared compressor for published messages when possible. |
| `max_connections` | 0 is no cap | Open connections of this route on one loop; negative is an `app_error`, over the cap answers `503`. |
| `keep_seconds` | 0 uses 60 | `ws_room` only (see its table below): how long an empty room stays. |
| `max_rooms` | 0 uses 10,000 | `ws_room` only: rooms of one app; at the limit empty rooms are freed at once to make way, and a new room closes with `1013` only when no empty room could be freed. |
| `max_history_bytes` | 0 uses 8 MiB | `ws_room` only: total history bytes of all rooms of one app. |

#### Rooms and JSON

`ws_room(&app, pattern, Ws_Room(State){...}, opts, ..middleware)` sets:

| `Ws_Room` setting | Default | Limit and meaning |
| --- | --- | --- |
| `topic` | `nil` uses the connection path | Picks the room name; an empty return also uses the path. |
| `join` | `nil` accepts every member | Returning `false` closes the connection with `1008`. |
| `message` | `nil` passes text unchanged | Text only; `(out, false)` drops the message (no number, no history). An empty text is a valid message and is delivered and kept like any other. |
| `leave` | `nil` | Runs when a member goes. |
| `history` | 0 keeps none | Number of last messages kept per room and replayed to a new member. |
| `no_echo` | `false` | `true` leaves the sender out of its own message. |
| `keep_seconds` | 0 uses `Ws_Options.keep_seconds`, else 60 | How long an empty room stays before a sweep frees it. A positive `Ws_Room` value wins over `Ws_Options`. |
| `max_rooms` | 0 uses `Ws_Options.max_rooms`, else 10,000 | Rooms of one app. A positive `Ws_Room` value wins over `Ws_Options`. |
| `max_history_bytes` | 0 uses `Ws_Options.max_history_bytes`, else 8 MiB | Total history bytes of all rooms of one app; the oldest messages go first. A positive `Ws_Room` value wins over `Ws_Options`. A message that cannot fit the app budget is delivered but not kept. A new room made when the budget is full opens normally but keeps no history until budget frees. Each room also holds at most `WS_ROOM_HISTORY_MAX_BYTES` (64 KiB). |

When `max_rooms` is reached, the app frees empty rooms at once (no members, no holders and no
in-flight publications, in any order), scanning at most once a second so a flood of new room names
cannot force a scan on every attempt. Rooms in use stay; a new room closes with `1013` only when
no empty room could be freed. `ws_room_count(&app, topic)` reports members on all loops.
`ws_send_json(ws, value)` marshals with `onaz:encoding/njson` and sends; `ws_read_json(ws, data,
&out)` unmarshals using per-connection memory that is reset for each parse;
`ws_publish_json(&app, topic, value)` publishes to a topic, and also appends to its history when
the topic is a room of the app.
Messages are ordered, and history replay plus subscribe is atomic for a new member.

```odin
Room_State :: struct {
	app: ^ono.App(Room_State),
}

Chat_Message :: struct {
	user: string,
	text: string,
}

Chat_Joined :: struct {
	room:    string,
	members: int,
}

room_join :: proc(ws: ^ono.Ws(Room_State)) -> bool {
	return ono.ws_basic_user(ws) != ""
}

welcome_open :: proc(ws: ^ono.Ws(Room_State)) {
	_ = ono.ws_send_json(ws, Chat_Joined{
		room = ws.path,
		members = ono.ws_room_count(ws.app.app, ws.path),
	})
}

room_message :: proc(ws: ^ono.Ws(Room_State), text: string) -> (out: string, send: bool) {
	msg: Chat_Message
	if !ono.ws_read_json(ws, transmute([]u8)text, &msg) || msg.text == "" {
		return "", false
	}
	return msg.text, true
}

room_leave :: proc(ws: ^ono.Ws(Room_State)) {
	_ = ws
}

ono.ws_room(&app, "/chat/:room", ono.Ws_Room(Room_State){
	join = room_join, message = room_message, leave = room_leave,
	history = 50, no_echo = true,
}, ono.Ws_Options{compress = true})
```

`ono.ws_publish_json(&app, "/chat/lobby", Chat_Joined{room = "/chat/lobby", members = 3})`
publishes to a room from anywhere. `Ws_Room.topic` can map connections of one route to a topic,
and `ws_room` accepts the same options and middleware as `ws`.

### Login before the socket

Put the login middleware before the WebSocket route (in a group, host, mounted app or the global
chain). It runs before the upgrade and can answer `401` or let the request through. Values,
session data, JWT claims and Basic identity it left are copied into connection memory, so they
stay valid after the request ends. A connection that sends no close frame gets `1006`. The
settings stay `middleware.X` values, such as `middleware.Session{...}` or `middleware.Jwt{...}`,
passed to `ws` or `ws_room` as route middleware. A handler has no HTTP `Ctx` to pass on; it
calls `ono.ws_session_get(ws, key)`, which makes the `session.get` call on the copied request.

```odin
Auth_User :: struct {
	name: string,
}

login_mw :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	if ono.cookie(c, "sid") != "good" {
		return ono.text(401, "login first")
	}
	_ = ono.set_value(c, Auth_User{name = "ada"})
	return ono.next(c)
}

auth_open :: proc(ws: ^ono.Ws(App_State)) {
	if user, ok := ono.ws_value(ws, Auth_User); ok {
		_ = user.name // Survives the upgrade; stored in connection memory.
	}
	if sid, ok := ono.ws_session_get(ws, "sid"); ok {
		_ = sid // Session loads on the connection arena on first use.
	}
	if claims, ok := ono.ws_claims(ws); ok {
		_ = claims.sub
	}
	if header, ok := ono.ws_jwt_header(ws); ok {
		_ = header.typ
	}
	_ = ono.ws_jwt_payload(ws)
	_ = ono.ws_jwt_verified(ws)
	if user := ono.ws_basic_user(ws); user != "" {
		_ = user
	}
}

ono.ws(&app, "/private", ono.Ws_Handlers(App_State){open = auth_open}, ono.Ws_Options{}, login_mw)
```

### Sending from another thread

`ws_handle(ws)` returns a small value for other threads. `ws_post(handle, text)`,
`ws_post_binary(handle, data)` and `ws_post_close(handle, code, reason)` queue work on the
connection's loop. A handle of a closed connection or of a reused slot is safe and returns
`false`. Each loop's job queue is capped at `WS_QUEUE_MAX_BYTES` (4 MiB), but a job is always
accepted when the queue is empty, so one message over the cap still reaches the other loops.
Over the cap `ws_post` and `ws_publish` return `false`. A loop that refuses a publication does
not retry it: subscribers on that loop (room members, for a room message) miss that message, and
`ws_publish_refusals(&app)` is the only record of the loss; it only grows.

```odin
send_open :: proc(ws: ^ono.Ws(App_State)) {
	handle := ono.ws_handle(ws) // Store it for another thread.
	thread_send(handle)
}

thread_send :: proc(handle: ono.Ws_Handle(App_State)) {
	if !ono.ws_post(handle, "a message") {
		// The connection is gone, or the loop's job queue is over WS_QUEUE_MAX_BYTES (4 MiB).
	}
	if !ono.ws_post_close(handle, 1000, "bye") {
		// Already closed or stopped.
	}
	_ = ono.ws_post_binary(handle, []u8{1, 2, 3})
}
```

`ws_publish(&app, topic, data)` and `ws_publish_binary` broadcast to every subscriber of a
topic on all loops from any thread. A message is framed once and shared by every loop and
subscriber; with `compress = true` the shared compressor also builds one compressed frame for
deflated subscribers. Publishing on a loop's own thread serves that loop directly without
posting a job.

### Low layer

`ws_conn(ws)` returns the `onaz:net/ws/server` connection for APIs ono does not wrap.
`ws_frame_make(app, kind, data)` encodes one immutable `Ws_Frame` (including the compressed
form when the app shares deflate); send it with `ws_send_frame(ws, frame)`, publish it with
`ws_publish_frame(app, topic, frame)`, and drop your reference with `ws_frame_free(frame)`.
`ws_publish_from(ws, topic, data)` (and `ws_publish_binary_from`) sends to every subscriber
except the sender. `ws_batch_begin(ws)` and `ws_batch_end(ws)` batch several sends on the loop
thread into one write per extent: call `begin` and `end` inside one handler (`begin` returns
`false` on a connection that cannot send, begins may nest, a nested `end` flushes but keeps
batching for the outer extent, and the last `end` restores the outer owner).

```odin
low_layer_example :: proc(ws: ^ono.Ws(App_State), app: ^ono.App(App_State)) {
	conn := ono.ws_conn(ws) // ^onaz:net/ws/server.Conn for APIs ono does not wrap.
	_ = conn

	frame, ok := ono.ws_frame_make(app, .Text, transmute([]u8)string("hello"))
	if !ok {
		return
	}
	defer ono.ws_frame_free(frame) // The frame is immutable and may be shared.

	_ = ono.ws_send_frame(ws, frame)
	_ = ono.ws_publish_frame(app, "/room/lobby", frame)
	_ = ono.ws_publish_from(ws, "/room/lobby", "everyone but the sender")

	if ono.ws_batch_begin(ws) {
		_ = ono.ws_send_frame(ws, frame)
		_ = ono.ws_send(ws, "second frame in the same write")
		ono.ws_batch_end(ws) // Flushes the batch on the loop thread.
	}
}
```

### Limits, close and memory

A message over `max_message` closes with `1009`, invalid UTF-8 with `1007`, and a wrong mask
with `1002`; `idle_seconds` closes an idle connection. `shutdown` sends every client a close
frame with `1001` and waits for answers within its limit; `stop` closes what is left; a peer
that sends no close frame gets `1006`. An app without a ws route creates no WebSocket server or
per-loop state. In a measured run with 10,000 quiet open connections the ono layer kept 240
bytes per `Ws` (with the WebSocket server's 104 bytes, about 350 bytes per quiet connection in
tracked heap), down from 656 bytes for `Ws`.

## Live streams

A live stream is an answer that stays open after the handler has returned: Server-Sent
Events or plain chunks, for one client or for many, written from any thread. A quiet
stream costs about 1.35 KB of memory, all in all (measured on Linux with 10,000 streams).

Start the stream with `sse_begin` or `stream_begin`, call `live_open`, and return
`streamed()`. `live_open` returns `ok = false` for `HEAD`, for a server that is stopping
and in the test client; return `streamed()` then too.

### A counter for one client

A thread of your own sends one number a second. It stops when the client has left:

```odin
count :: proc(live: ono.Live(App_State)) {
	for n := 1; ; n += 1 {
		buf: [24]u8
		if ono.live_event(live, sse.Event{data = fmt.bprintf(buf[:], "%d", n)}) == .Closed {
			return
		}
		time.sleep(time.Second)
	}
}

counter :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	if !ono.sse_begin(c) {
		return ono.err(500, "stream")
	}
	if live, ok := ono.live_open(c); ok {
		thread.create_and_start_with_poly_data(live, count, self_cleanup = true)
	}
	return ono.streamed()
}
```

- `live_write(live, bytes)` sends bytes as they are. `live_event(live, event)` sends one
  event. Both give `.Sent`, `.Full` (the client is too slow) or `.Closed`.
- From another thread, `.Sent` means that the loop of the stream has taken the bytes.
- `live_end(live)` ends the stream after what is waiting. A client that does not take the
  rest is dropped after 30 seconds.
- A `Live` value is small. It stays safe after the client has left and after the server
  has stopped.
- An event with a line break in `event` or `id`, or a CR in `data`, is not sent
  (`live_event` gives `.Full`). A line break in `data` makes one `data:` line per line.
- The `on_finish` hooks run when the handler returns, not when the stream ends.

### A chat or a price feed for many

A channel encodes an event once. All streams share the bytes, on all loops. The sender
does not wait for any client.

```odin
prices, ok := ono.channel_make(&app, ono.Channel_Options{history = 100})

feed :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	if !ono.sse_begin(c) {
		return ono.err(500, "stream")
	}
	if live, open := ono.live_open(c); open {
		ono.channel_join(c.app.prices, live, ono.req_header(c, "Last-Event-ID"))
	}
	return ono.streamed()
}

// From any thread:
ono.channel_send(prices, sse.Event{data = "BTC 64123", id = "1041", has_id = true})
```

- A stream leaves its channels when it ends. A stream may be in several channels.
- Each event costs one system call for each client, at most. Events that wait together
  for a loop leave in one call for each client. A stream in two channels may need more.
- Events of one sender arrive in order.
- `channel_destroy` drops the history and the members, and leaves their streams open. Drop
  the pointer then. A late call from another thread does nothing: the small record is not
  used again until 1,024 more channels have been destroyed. `app_destroy` frees what is
  left.

### `Last-Event-ID`

A browser that lost the connection opens it again and sends the `id` of the last event it
got. Give every event an `id` and set `history`. Pass the header to `channel_join`: the
missed events come first, in order, none twice. An id that the history no longer holds
gives the whole history. An empty id gives none of it.

### Slow clients and limits

| Limit | Default | What happens at the limit |
| --- | --- | --- |
| `Live_Options.max_waiting_bytes` | 64 KB | `when_full`: `.Refuse` (default) drops the new bytes, `.Close` drops the client |
| `Channel_Options.history` | 0 events | the oldest event leaves the history |
| `Channel_Options.max_bytes` | 256 KB | the same, by bytes |
| `LIVE_LOOP_QUEUE_BYTES`: what other threads hand to one loop | 4 MB | the send gets `.Full`; `channel_send` skips that loop |
| `LIVE_LOOP_QUEUE_ITEMS`: entries that wait for one loop | 1,048,576 | `channel_join` returns `false` |
| `LIVE_MAX_CHANNELS`: channels of an app at one time | 1,048,576 | `channel_make` fails |

- One event must fit in `max_waiting_bytes`.
- With `.Refuse`, a slow member of a channel misses events. With `.Close` it connects
  again and gets them from the history.
- A client that joins with a `Last-Event-ID` may also keep the replayed events waiting,
  up to `max_bytes`. These bytes are shared with the history, not copied.
- `max_seconds` ends a stream after that time.
- A client that closes its side of the connection ends the stream.

### Heartbeats, shutdown and proxies

An event stream that had nothing to send for 15 seconds gets a comment line, which the
browser ignores. `heartbeat_seconds` changes the time, and `-1` turns it off. Plain
streams get none. `on_close` runs once for every stream that opened, on its loop.

`shutdown` ends every stream at once, with the last chunk, and closes the connection, so
streams do not hold it up. HTTP/1.0 clients get no chunks; for them the end of the
connection ends the stream.

A proxy in front must not collect the answer. `X-Accel-Buffering: no` is sent for event
streams, which nginx follows. It is added by `live_open`, so call `live_open` before you
send the first event. With another proxy, turn response buffering off for the path, and
set its read timeout longer than the heartbeat time. Use HTTP/1.1 to the backend
(`proxy_http_version 1.1` in nginx).

## Responses, extractors and streaming

- Builders: `json`, `json_raw`, `text`, `html`, `bytes`, `empty`,
  `redirect`, `err`, `streamed`, `proto`, `proto_raw`. `json` and
  `bind_json` marshal/unmarshal through `onaz:encoding/njson` into the
  request arena; `json_raw` remains zero-copy.
- Fallible extractors return `(value, Res)`: `param`, `param_i64`,
  `param_u64`, `query_req`, `query_i64`, `bind_json`, `bind_proto`,
  plus `guard(ok, status, msg)`. Use them with `or_return`.
- Protobuf: `proto(c, status, value)` marshals a `pb`-tagged Odin value
  with `onaz:encoding/protobuf` and sets
  `Content-Type: application/x-protobuf`. `proto_raw(status, raw)` returns
  pre-encoded wire bytes zero-copy. `bind_proto(c, T)` decodes the request
  body into `T`; a zero-byte body is accepted as a proto3 all-default message.
- Optional getters: `query`, `query_or`, `req_header`, `cookie`,
  `body`, `path`, `method`. Unescaped query values are zero-allocation views.
- Headers and cookies: `header` (sets/replaces), `set_cookie`.
- Streaming: `stream_begin(c, status, content_type)`, `write`, `write_str`,
  `end`, then return `streamed()`.
- Files: `send_file(c, path, opts)` streams a regular file zero-copy through
  `server.response_send_file`, forwarding request headers for Range/206,
  If-Range, If-None-Match/304 and ETag, and returning `streamed()` or a clean
  403/404. `static_dir(&app, prefix, root_dir, opts)` registers a wildcard
  route that resolves URLs with `server.resolve_safe_path` and serves them
  through `send_file`; traversal attempts return 403 and missing files 404.
- Fallbacks: `on_error(&app, proc(c, err) -> Res)` and
  `on_not_found(&app, proc(c) -> Res)`.

### Batteries

Opt-in helpers in `batteries.odin` compose with the other packages. JWT
authentication is a built-in middleware; see [JWT authentication](#jwt-authentication).

```odin
// Rate limiting: builds a generic Rate_Limit_Config(State) around a
// ratelimit.Keyed_Limiter and returns 429 with Retry-After and
// X-RateLimit-Remaining headers when denied.
rate_mw :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	cfg := ono.Rate_Limit_Config(App_State){
		limiter = c.app.limiter,
		key_fn = client_key,
		now_ns_fn = monotonic_now,
	}
	return ono.ratelimit_middleware(c, cfg)
}
```

- `ratelimit_middleware(c, cfg)` sets `X-RateLimit-Remaining` on every
  response and `Retry-After` on 429 (seconds, rounded up). `Keyed_Limiter` is
  not internally locked; shard it per worker or guard it when sharing across
  loops.
- `multipart_form(c, limits)` parses `multipart/form-data` zero-copy into the
  request arena using the request `Content-Type` boundary; destroy the
  returned `multipart.Form` with `multipart.form_destroy`.
- `sse_begin(c)`, `sse_send(c, ev)` and `sse_comment(c, text)` start a
  `text/event-stream; charset=utf-8` response with `Cache-Control: no-cache`
  and encode frames with `onaz:net/sse`; finish with `end(c)` and return
  `streamed()`. To keep the answer open after the handler returns, see
  [Live streams](#live-streams).

```odin
stream_resp :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	if !ono.stream_begin(c, 200, "text/plain") {
		return ono.err(500, "cannot begin stream")
	}
	_, _ = ono.write_str(c, "hello ")
	_, _ = ono.write_str(c, "stream")
	_ = ono.end(c)
	return ono.streamed()
}

Proto_Req :: struct {
	name: string `pb:"1"`,
}

proto_echo :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	req := ono.bind_proto(c, Proto_Req) or_return
	return ono.proto(c, 200, req)
}

proto_preencoded :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	_ = c
	wire := []u8{0x08, 0x01}
	return ono.proto_raw(200, wire)
}
```

## Query, forms and validation

Reading input is one line in a handler. The `valid_*` helpers parse the input
straight into bound `valo` fields, with memory from the request arena only.
They return `nil` when the input is good, so `or_return` stops the handler on a
bad one. Otherwise the result is a ready answer with `Content-Type:
application/problem+json`:

- `400` when the JSON text is not valid JSON.
- `415` when the content type is not the expected type.
- `422` when the input breaks a rule.
- `413` when a form body goes over a limit.

```odin
package main

import "core:fmt"
import "onaz:ono"
import v "onaz:valo"

App_State :: struct {
	dir: string,
}

User_In :: struct {
	name:    string,
	email:   string,
	address: struct {
		city: string,
		zip:  string,
	},
}

// One line checks and fills User_In. On a bad body it answers 400, 415 or 422.
create_user :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	u: User_In
	addr := [2]v.Field{
		v.field("city", &u.address.city, .Required, v.min(2)),
		v.field("zip", &u.address.zip, .Required, v.min(5)),
	}
	fields := [3]v.Field{
		v.field("name", &u.name, .Required, v.min(2), v.max(64)),
		v.field("email", &u.email, .Required, .Email),
		v.object("address", addr[:]),
	}
	ono.valid_json(c, fields[:]) or_return
	return ono.json(c, 201, u.name)
}

// Optional query getters: query(c, name), query_req(c, name), query_i64(c, name),
// query_all(c, name) -> []string, and query_pairs(c) to walk over all of them.
list_users :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	tags := ono.query_all(c, "tag")
	page := ono.query_i64(c, "page") or_return
	// pairs := ono.query_pairs(c)
	// for name, value in ono.query_next(&pairs) { ... }
	return ono.json(c, 200, struct{ tags: []string, page: i64 }{tags, page})
}

Upload_In :: struct {
	title: string,
}

// Forms parse at most once per request, also when read field by field.
upload :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	form_in: Upload_In
	fields := [1]v.Field{v.field("title", &form_in.title, .Required, v.min(3))}
	ono.valid_form(c, fields[:]) or_return

	file, ok := ono.form_file(c, "picture")
	ono.guard(ok, 422, "picture is required") or_return
	// file.name is the client file name, file.content_type and file.data are the part's.
	return ono.json(c, 200, struct{ title: string, name: string }{
		form_in.title, file.name,
	})
}

// Show query, form and path values converted to every valo type.
search :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	limit: i32
	fields := [1]v.Field{v.field("limit", &limit, .Required, v.range(1, 100))}
	ono.valid_query(c, fields[:]) or_return
	return ono.json(c, 200, limit)
}

// Path parameters are validated the same way, for example on /users/:id.
show_user :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	id: u64
	fields := [1]v.Field{v.field("id", &id, .Required, v.min_u64(1))}
	ono.valid_params(c, fields[:]) or_return
	return ono.json(c, 200, id)
}

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)
	ono.post(&app, "/users", create_user)
	ono.get(&app, "/users", list_users)
	ono.post(&app, "/upload", upload)
	ono.get(&app, "/search", search)
	ono.get(&app, "/users/:id{[0-9]+}", show_user)
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("server stopped:", err, ono.app_error(&app))
	}
}
```

### Errors

An error answer has this exact shape:

```json
{"title":"Unprocessable Entity","status":422,"errors":[{"path":"address.zip","code":"too_short","message":"is too short","min":5}]}
```

`min` and `max` hold the numbers of a limit (`Too_Short`, `Too_Long`, `Min`,
`Max`, `Range`, `Exact_Len` and the array length codes). Client text in an error
(such as an unknown field name) is JSON-escaped. `Valid_Options` holds
`options: valo.Options`, `on_invalid` and `max_errors` (32 by default). The
callback is `proc(c: ^ono.Request, issues: []valo.Issue) -> ono.Res`; a `^Ctx`
converts to `^Request`, so it works with every app state. A non-nil answer from
it replaces the default one. The options may live on the stack of the handler;
the answer never points into them.

### Codes

`code` is one of these fixed words, made from `valo.Code`:
`none`, `required`, `null_not_allowed`, `wrong_type`, `out_of_range`,
`too_short`, `too_long`, `exact_len`, `min`, `max`, `range`, `gt`, `lt`,
`multiple_of`, `not_finite`, `not_in_choices`, `prefix`, `suffix`, `contains`,
`invalid_email`, `invalid_url`, `invalid_uuid`, `invalid_ipv4`, `invalid_ipv6`,
`invalid_date`, `invalid_datetime`, `invalid_slug`, `invalid_semver`,
`invalid_hex`, `invalid_digits`, `invalid_alpha`, `invalid_alnum`,
`must_be_true`, `must_be_false`, `too_few_items`, `too_many_items`,
`duplicate_item`, `fixed_len_mismatch`, `unknown_field`, `syntax`,
`scratch_too_small`, `out_of_memory`, `custom`.

Transport errors also use this list: `wrong_type` for 415, `syntax` for
malformed bodies and path escapes, `too_many_items` and `too_long` for over-limit
pairs, parts and names, and `out_of_memory` for 500.

### Forms and query readers

- `query(c, name)` and `query_req(c, name)` return the first value, as before.
  `query_all(c, name)` returns every decoded value in order, and
  `pairs := ono.query_pairs(c)` starts a walk over decoded names and values:
  `for name, value in ono.query_next(&pairs) { ... }`. A bad percent escape
  keeps the raw text, the same as `query`.
- `form_value(c, name)`, `form_all(c, name)` and `form_file(c, name)` read
  urlencoded and multipart forms. A form is parsed at most once per request,
  also when read field by field. A wrong content type gives `415` to
  `valid_form`; a malformed body gives `400`; a limit gives `413`.
- `Form_File` holds `name` (the client file name), `content_type` and `data`.
- Values from `query_all`, `query_pairs` and the form readers point into the
  query or request body, or into the request arena after decoding or
  transforming. Strings in `valid_*` targets point into the body or the request
  arena as well. All of them live until the request ends.

### Limits

| Constant | Value | Applies to |
| --- | ---: | --- |
| `MAX_QUERY_PAIRS` | 256 | Query pairs read by `query_all`, `query_pairs`, `valid_query`. |
| `MAX_FORM_PAIRS` | 1024 | Text fields in an urlencoded or multipart form. |
| `MAX_FORM_PARTS` | 1024 | Parts in a multipart form. |
| `MAX_FIELD_NAME` | 256 | Length of a query, form or path parameter name. |

A body over a limit is refused with `413` or `400`; a hostile body cannot make
the readers run longer than the limit allows.

## Pages from templates

`ono.render(c, view, data, status := 200)` renders a compiled
`onaz:text/html_template` view into the request arena and returns a
`text/html; charset=utf-8` response. Prepare the template set and view once at
startup, then share the read-only view between handlers and threads. A failed
render returns a `500` error.

```odin
package main

import "core:fmt"
import "onaz:ono"
import tmpl "onaz:text/html_template"

Row :: struct {
	name: string,
	qty:  int,
}

Page :: struct {
	title: string,
	rows:  []Row,
}

App_State :: struct {
	view: ^tmpl.View(Page),
}

products :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	page := Page{
		title = "Products",
		rows = []Row{{name = "apple", qty = 3}},
	}
	return ono.render(c, c.app.view, &page)
}

main :: proc() {
	set: tmpl.Set
	tmpl.set_init(&set)
	defer tmpl.set_destroy(&set)

	_, _ = tmpl.set_add(&set, "layout", `<!doctype html>
<html>
<head><title>{{#block title}}Site{{/block}}</title></head>
<body>{{#block body}}{{/block}}</body>
</html>`)
	_, _ = tmpl.set_add(&set, "products", `{{#extends layout}}
{{#block title}}{{ title }}{{/block}}
{{#block body}}
<ul>
{{#each rows as row}}
  <li>{{ row.name }} x {{ row.qty }}</li>
{{else}}
  <li>No products.</li>
{{/each}}
</ul>
{{/block}}`)

	view, _, ok := tmpl.view_make(&set, "products", Page)
	if !ok {
		return
	}
	defer tmpl.view_destroy(&view)

	app := ono.app_init(App_State, App_State{view = &view})
	defer ono.app_destroy(&app)
	ono.get(&app, "/products", products)

	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

## Lifecycle and limits

- `start(&app, host, port, loops)` returns `Running_Server(State)` after all
  loops are ready; `port == 0` binds an ephemeral port exposed as `rs.port`.
  On Linux multiple loops share the endpoint with `SO_REUSEPORT`; on other
  targets loops clamp to 1 and reuse_port is disabled.
- `stop(&rs)` signals every loop, joins worker threads, and releases loop
  arenas, pooled pending requests, servers and slices. It cuts every
  connection at once. It cancels late and blocking handlers, waits for running
  blocking handlers to return, and ends requests that wait with `on_finish` and
  status 503, without sending a response. `shutdown` (below) lets running
  requests finish first. One app may run several servers at once, such as TCP
  and Unix. Each loop owns its middleware state, and the metrics page adds up
  all of them.
- `listen` is the blocking convenience wrapper. It returns when any loop ends,
  stops the others, and gives `.None` after a normal stop or the error of the
  loop that failed. `server_error(&rs)` reports the first loop error of a
  running server (lowest loop number), `.None` while all is well.
- A full server keeps running. At `App_Options.capacity`, or when the process
  runs out of file handles, the listener pauses and clients wait in the kernel
  queue until a slot or a handle is free again.
- `host` is an IPv4 or IPv6 address, or `"localhost"` (IPv4). `"::1"` and
  `"[::1]"` mean the same. `""` and `"0.0.0.0"` serve IPv4 only. `"::"` serves
  IPv6 and IPv4.
- `start_unix(&app, path, loops, mode)` and `listen_unix` serve on a Unix
  socket, for example behind a reverse proxy. `Running_Server.path` is set and
  `port` is 0. `mode` is an `os.Permissions`; the default is `0o660`
  (`os.perm(0o600)` builds another one). Put the proxy's user in the group of
  the socket, or widen `mode`.
- A leftover socket file is replaced. A socket that somebody serves gives
  `.System`, and any other file gives `.Invalid`; both are left alone. `stop`
  removes only the file this server made.
- On Linux `loops` share one socket. Elsewhere one loop runs. Windows returns
  `.Unsupported`.
- Router supports up to `MAX_PARAMS` (8) values per route, trailing slashes
  that are strict unless `App_Options.trailing_slash = .Ignore`, HEAD-to-GET
  fallback, and 405 with `Allow`. More in [Routing](#routing).

## Testing without a network

`test_client` joins a test to the app without a port and without a thread. It runs the
same worker as `start`: request parsing, routing, middleware, the handler and the answer
writer are the real ones, only the socket is a local pair. `test_send` sends one request
and runs the loop until the answer is complete or `Test_Options.timeout_ms` (default
5000) ends. The loop belongs to the calling thread, so create and use a client on one
thread and call `test_end` on that thread. Many threads may each own a client.

`Test_Answer` has `status`, `headers`, `body` and `error`. `test_header` finds a header
without regard to case, and `test_json` unmarshals the body. The slices stay valid until
the next `test_send` or `test_more`. `test_more` reads the next piece of an answer that
stays open: it returns when new bytes arrive or the answer completes, or sets
`error = .Timeout` when nothing came before the limit. A request that never ends gives
`.Timeout`, not a hang. Set `Test_Options.keep_cookies = true` to send saved
`Set-Cookie` values in later requests.

The client has no network address, so `client_address` finds none and a rate limit or an IP
filter answers 403. To test them, start the app with
`App_Options.trusted_proxies = {"unix", "127.0.0.1"}` and send the address in the
`X-Forwarded-For` header.

`routes` lists method, pattern, name, number of middleware and host of every route,
including mounted apps with their prefix. `routes_print` writes a tidy table sorted by
pattern to an `io.Writer`.

```odin
package main

import "core:strings"
import "core:testing"
import "onaz:net/loop"
import "onaz:ono"

App_State :: struct {
	name: string,
}

show_item :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	return ono.text(200, strings.concatenate({c.app.name, " ", id}, c.arena))
}

save_item :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	body := ono.bind_json(c, struct {
		name: string,
	}) or_return
	return ono.json(c, 201, struct {
		saved: string,
	}{body.name})
}

login :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	_ = ono.set_cookie(c, ono.Cookie{name = "sid", value = "abc", path = "/"})
	return ono.text(200, "in")
}

@(test)
test_items :: proc(t: ^testing.T) {
	app := ono.app_init(App_State, App_State{name = "onaz"})
	defer ono.app_destroy(&app)
	ono.get(&app, "/items/:id", show_item, name = "item")
	ono.post(&app, "/items", save_item, name = "save")
	ono.get(&app, "/login", login)

	client, err := ono.test_client(&app, ono.Test_Options{
		timeout_ms = 1000,
		keep_cookies = true,
	})
	if !testing.expect_value(t, err, loop.Error.None) {
		return
	}
	defer ono.test_end(client)

	a := ono.test_send(client, "GET", "/items/42")
	testing.expect_value(t, a.error, ono.Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "onaz 42")

	body := transmute([]u8)string(`{"name":"book"}`)
	a = ono.test_send(client, "POST", "/items", body, []ono.Header_Pair{
		{name = "Content-Type", value = "application/json"},
	})
	saved: struct {
		saved: string,
	}
	defer delete(saved.saved)
	testing.expect(t, ono.test_json(&a, &saved))
	testing.expect_value(t, saved.saved, "book")

	list := ono.routes(&app)
	defer delete(list)
	testing.expect_value(t, len(list), 3)
	testing.expect_value(t, list[0].name, "item")
	table: strings.Builder
	defer strings.builder_destroy(&table)
	testing.expect(t, ono.routes_print(&app, strings.to_writer(&table)) == nil)
	testing.expect(t, strings.contains(strings.to_string(table), "/items/:id"))
}
```

## Routing

```odin
ono.get(&app, "/posts/:type?", list_posts)               // `:type` may be missing.
ono.get(&app, "/users/:id{[0-9]+}", show_user)            // A rule: the whole segment must match.
ono.get(&app, "/users/:name", show_name)                  // Plain `:param` comes after the rules.
ono.get(&app, "/wild/*/card", card)                       // `*` in the middle: one segment, no value.
ono.get(&app, "/files/*path", file)                       // `*` last: the rest, also nothing.
ono.all(&app, "/ping", any_method)                        // Every method. An exact method wins.
ono.on(&app, {"PUT", "PURGE"}, {"/a", "/b"}, cache_op)    // Any HTTP method names, many patterns.
ono.get(&app, "/users/:id", show_user, name = "user")     // A name for url_for.
```

- Order at one place: static, rules (first added first), `:param`, middle `*`, trailing `*`.
  A rule that does not match is no error: the search goes on to the next choice.
- A rule is a regular expression for one segment: literals, `.`, classes, `\d`, `\w`,
  groups with `|`, `+ * ? {m} {m,n}`. Matching is linear and allocates nothing.
- `HEAD` takes a `HEAD` route, else the `GET` route, else an `all` route. A 405
  lists the custom methods too.
- `host(&app, "api.example.com")` gives a view; `*.example.com` takes one or more labels
  and `:tenant.example.com` stores one label, read with `param(c, "tenant")`. The Host
  header is compared without port and case. An exact host wins over a pattern. A request
  with no view, or a path that the view has no route for, is served by the app's own routes.
  An app that never calls `host` does no host work.
- `url_for(c, "user", "42")` builds the path of a named route. Values are percent-encoded and
  fill the parameters in order. It returns `false` for an unknown name or a wrong number of values.
- `set_value(c, value)` and `value(c, T)` pass one value for each type from a middleware to
  the handler. The value lives in the request arena. The first value of a type stays.
- Middleware of a group also runs for a 404 or 405 under its prefix (the longest prefix wins,
  whole segments only), so CORS preflight and logging cover paths with no route. A request that
  finds its route pays nothing for this.
- A registration that cannot work (bad pattern or rule, nil handler, a name used twice,
  more than 24 custom methods, more than `MAX_PARAMS` values with a host) is kept for
  `app_error(&app)`, and `start` returns `.Invalid`.

### URL rules

URL rules run before the route lookup, so they are not middleware. They use the same
router patterns and captures as routes; a redirect keeps the query and its target is
always a local path without backslashes or line breaks. Redirect status is 301, 302,
303, 307 or 308. A target placeholder must name a parameter of the pattern, and a
rewrite target has no query. Redirects still run global middleware.

```odin
ono.redirect_rule(&app, "/old/:id", "/new/:id", 301)
ono.rewrite_rule(&app, "/v1/*", "/api/v1/*")

app := ono.app_init(App_State, App_State{}, ono.App_Options{
	redirect_slash = .Remove, // 301 for GET/HEAD, 308 for other methods
	method_override = "X-HTTP-Method-Override", // POST to PUT, PATCH or DELETE only
})
```

### Graceful stop

`shutdown(&rs, seconds := 10) -> bool` ends the server without breaking
requests that are still running:

- Every loop takes no new client. Clients that already wait in the kernel queue
  of a TCP listener are accepted first and answered.
- A connection with no request in progress is closed at once. A running request
  finishes, its answer says `Connection: close` if the head was not sent yet,
  and the connection ends after it. Pipelined requests behind it do not start.
- A running late or blocking handler is waited for within the limit. After
  `seconds`, the connections that are left are closed and `on_aborted` fires
  once for each unfinished request. A client that never reads, or never
  finishes its upload, cannot hold the server longer. A blocking handler that
  is still running when the limit passes is cancelled and waited for by the
  stop that follows, so it may hold the caller longer than `seconds`.
- Then it joins the threads and releases everything, as `stop` does. It returns
  `true` when every loop ended before the limit. A second call, or a call after
  the loops ended by themselves, does nothing more and returns `true`.
- With a Unix socket the file is removed first.
- Upgraded connections stay open until the limit.
- A connection ends with a FIN, as after any `Connection: close`, and stays until
  the client closes too. A client that connected but sent nothing is closed at the
  next 4 s tick.

A program that ends on Ctrl+C or SIGTERM needs only what `core:c/libc` offers.
The handler wakes `main` through a semaphore, so nothing polls. The same file
builds on Linux, macOS and Windows; Windows has no SIGTERM, so only Ctrl+C
reaches it there.

```odin
package main

import "core:c/libc"
import "core:fmt"
import "core:sync"
import "onaz:ono"

App_State :: struct {}

hello :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	return ono.text(200, "hello")
}

// The signal handler has no context, so it only wakes main.
stop_signal: sync.Sema

on_signal :: proc "c" (sig: libc.int) {
	sync.sema_post(&stop_signal)
}

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/hello", hello)

	rs, err := ono.start(&app, "127.0.0.1", 8080, loops = 2)
	if err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
		return
	}
	libc.signal(libc.SIGINT, on_signal)  // Ctrl+C: Linux, macOS, Windows.
	libc.signal(libc.SIGTERM, on_signal) // `kill`, systemd, Docker: Linux and macOS.
	sync.sema_wait(&stop_signal)

	// Finish running requests, but give up after 10 seconds.
	_ = ono.shutdown(&rs, 10)
}
```

## OpenAPI document

`describe` adds text to a route, and `openapi` serves an OpenAPI 3.1 document at a path. The
schemas come from the same `valo` rules the server checks with. The document is built once when the
app starts, kept in memory and sent with an `ETag` (`304` when the client has it), so it costs other
requests nothing. Details: [`docs/feature/ono-openapi.md`](../../docs/feature/ono-openapi.md).

```odin
import "core:fmt"
import "onaz:ono"
import v "onaz:valo"

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)

	ono.get(&app, "/users", list_users)
	ono.post(&app, "/users", create_user)
	ono.get(&app, "/users/:id{[0-9]+}", get_user)

	// One rule list serves two jobs: the handler checks with it (it may bind targets and live on
	// the stack), and `describe` copies what it needs. Rules for the document have no targets:
	// use `v.str("name", ...)`, not `v.field_str("name", &name, ...)`.
	user_in := []v.Field{
		v.str("name", .Required, v.min(3), v.max(64)),
		v.str("email", .Required, .Email),
	}
	user_out := []v.Field{v.u64_rule("id", .Required), v.str("name", .Required)}

	ono.describe(&app, "GET", "/users", ono.Route_Doc{
		summary = "List users", id = "listUsers", tags = {"users"},
		query = {v.int_rule("page", v.min(1))},
		answers = {{status = 200, body = user_out, list = true}},
		security = {"bearer"},
	})
	ono.describe(&app, "POST", "/users", ono.Route_Doc{
		summary = "Create a user", id = "createUser", tags = {"users"},
		body = user_in,
		answers = {{status = 201, body = user_out}},
		security = {"bearer"},
	})
	ono.describe(&app, "GET", "/users/:id{[0-9]+}", ono.Route_Doc{
		summary = "Read a user", id = "getUser", tags = {"users"},
		params = {v.u64_rule("id", v.min_u64(1))},
		answers = {{status = 200, body = user_out}, {status = 404}},
	})

	security := []ono.Security_Doc{{name = "bearer", kind = .Bearer, bearer_format = "JWT"}}
	ono.openapi(&app, "/openapi.json", {title = "Users", version = "1.0.0", security = security})

	// A route that does not exist, a route described twice, a repeated id or an unknown
	// security name makes listen return .Invalid; ono.app_error(&app) says why.
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

`openapi_json(&app, info)` returns the same text for a file or a test. A complete document of an
example app is made by `test_openapi_example` in `openapi_test.odin`.

## How route lookup works

`router_compile` turns the routes into flat tables in one memory block.
`router_match` only reads them, so many threads share one router, and it
never allocates. A router that is not compiled finds nothing.

- A route without `:param` or `*` goes in a hash table keyed by the whole path.
  One hash of the path, one byte-by-byte check of the hit, then the method.
- Every other route goes in a compressed prefix tree over bytes. The walk takes
  the static child first, then the rule edges, the `:param` edge, a middle `*`
  and the trailing `*`. A `:param` edge takes the segment and its slash. A rule
  is a table of states (a DFA) made when the route is added.
- Optional parameters and an ignored trailing slash are extra patterns made at
  compile time, so a request pays nothing for them.
- The walk has no recursion. When it fails, a table made at compile time names
  the nearest node with a choice left, so a missing method on the best path
  falls to the next path.
- Worst case: a node is entered at most once and costs one scan of the segment
  it takes, so the work depends on the table, not on how an attacker shapes the
  path. The stack use is constant.
- 130 routes of the GitHub REST API shape compile to 10,912 bytes.

Details and limits are in [`docs/feature/ono-router.md`](../../docs/feature/ono-router.md).

The prefix-tree design owes ideas to the Rust router
[`matchit`](https://github.com/ibraheemdev/matchit) (Ibraheem Ahmed, MIT) and,
through it, to the Go router `httprouter` (Julien Schmidt, BSD-3-Clause). No code
was copied. Their license texts are in [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md).

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | Public contract types: `Ctx`, `App`, `Running_Server`, `Group` and the app options. |
| `app.odin`, `app_routes.odin`, `app_compile.odin` | App creation and destruction, route and group registration, and compiling chains and routers at start. |
| `mount.odin`, `mount_compile.odin`, `mount_run.odin` | Mounted apps: setup checks, flattened routes and fallbacks, and the typed request bridge. |
| `host.odin`, `fallback.odin`, `url_for.odin`, `values.odin` | Host views, group middleware for 404 and 405 answers, named routes, and request values. |
| `extract.odin`, `forms.odin`, `valid.odin`, `valid_error.odin` | Fallible extractors and decoding, form readers, and validation helpers with `problem+json` answers. |
| `response.odin`, `render.odin` | Response builders, headers and streaming, and template rendering. |
| `server.odin`, `pending.odin`, `listen.odin`, `shutdown.odin` | The per-loop worker and server bridge, the pending-request pool, host parsing with Unix listening, and graceful shutdown. |
| `match.odin`, `url_rules.odin` | Matching a request head to its redirect, route and chain, and the URL rules that run before route lookup. |
| `testing.odin`, `testing_wire.odin`, `routes.odin` | The test client and its wire helpers, and route listing through `Route_Info`. |
| `live.odin`, `live_loop.odin`, `live_slot.odin`, `live_push.odin`, `live_msg.odin`, `live_beat.odin` | Live streams: the public calls, the work of each loop, open and end, slow clients, shared encoded pieces, and heartbeats. |
| `channel.odin`, `channel_member.odin`, `channel_registry.odin` | Channels: history, send and join, membership on each loop, and the records and their limit. |
| `late.odin`, `late_pool.odin`, `late_move.odin`, `late_arena.odin`, `late_hook.odin` | Late replies: deferring an answer, the pooled slots, moving a request between loops, the late arena, and the optional cancel and writable hooks of a deferred answer. |
| `proxy_run.odin`, `proxy_stream.odin` | Reverse proxy on the loop: forwarding one request through the upstream client, and answer streaming, backpressure and timeout cutting. |
| `blocking.odin`, `blocking_loop.odin`, `blocking_cancel.odin` | Blocking handlers: `blocking`, `get_blocking` and the others, pool start, cancellation and `on_cancel`; per-loop blocking slots, order checks, cleanup and wakeups. |
| `async.odin` | Async handlers: `async`, `get_async` and the others as light tasks, the in-flight limit, and the lazy task runtime start; the handler run itself shares the blocking slots. |
| `ws_types.odin`, `ws_route.odin`, `ws_conn.odin` | WebSocket routes: connection types, settings and send results; registration, upgrade, origin and protocol checks; and making a connection and copying request data into it. |
| `ws_loop.odin`, `ws_jobs.odin`, `ws_arena.odin` | Per-loop WebSocket state and connection slots, the job queue of other threads, and the request arena pool and sweep. |
| `ws_pub.odin`, `ws_raw.odin` | Publishing one encoded frame to the subscribers of a topic on every loop, and the low layer: frames, publish refusals and send batching. |
| `ws_room.odin`, `ws_room_store.odin` | `ws_room` chat rooms over a route (join, history replay and broadcast), and their history store, byte budgets and empty-room sweep. |
| `ws_json.odin`, `ws_app.odin` | JSON send and read helpers of a connection, and the app-level WebSocket state and shared compressor. |
| `files.odin` | `send_file` zero-copy streaming and safe `static_dir` mounts. |
| `batteries.odin` | Opt-in helpers: the keyed `Rate_Limit_Config` limiter wrapper, multipart forms, and SSE helpers. |
| `request/` | The `Request` type and its helpers: headers, cookies, query, values, hooks, proxy addresses, the blocking guard and prepared timeout data, and saving and relocating a request. |
| `request.odin`, `hooks.odin`, `proxy.odin`, `auth_token.odin`, `access_log_types.odin` | Bridges that re-export request, hook, proxy, token and access-log types under the `ono` names. |
| `chain_registry.odin`, `chain_prepare.odin`, `chain_compose.odin`, `chain_loop.odin`, `chain_builtin.odin`, `chain_direct.odin`, `chain_body_limit.odin` | The `Middleware` union and its one `switch`, prepare-once-at-startup, combinations, per-loop middleware state, the built-in run bridges, direct calls such as `ono.cors_with`, and the body limit. |
| `middleware/middleware.odin`, `middleware/shared.odin`, `middleware/helpers.odin`, `middleware/prepare/prepare.odin` | The ready-made `middleware.cors`, `middleware.timing` and `middleware.zstd` values, shared prepared-data helpers, the `basic_user`, `request_id` and `language` lookups, and the prepare environment. |
| `middleware/basic.odin`, `middleware/bearer.odin`, `middleware/auth_token.odin`, `middleware/jwt.odin`, `middleware/jwt_keys.odin` | Basic, bearer and JWT login middleware, shared token reading, and replaceable JWT key sets. |
| `middleware/cors.odin`, `middleware/timing.odin`, `middleware/zstd.odin`, `middleware/csrf.odin`, `middleware/etag.odin`, `middleware/ip_filter.odin`, `middleware/language.odin`, `middleware/rate.odin`, `middleware/request_id.odin`, `middleware/body_limit.odin`, `middleware/timeout.odin` | The remaining built-in middleware in the `middleware` package: settings, prepare and run for each one. |
| `middleware/access_log/` | Access log lines: formatting, cutting and writing the per-loop buffer. |
| `middleware/cache/` | Response cache: settings, the per-loop flat store, and the bridge that runs it. |
| `middleware/compress/` | Compression: settings, `Accept-Encoding` negotiation, media types, and the compressors of each loop. |
| `middleware/idempotency/` | Idempotency: settings, acquiring a key, and the shared sharded flat store. |
| `middleware/metrics/` | Metrics: the per-loop counter table and the Prometheus text writer. |
| `middleware/secure_headers/` | Security headers: settings, the CSP builder, header writing, and the per-request nonce. |
| `middleware/session/` | Sessions: encrypted cookies, the bounded shared memory store, the Redis store, and the per-request data calls. |
| `middleware/proxy/` | Reverse proxy: settings check, targets, header rules, and building the request and answer heads from a `Request` alone. |
| `middleware/openapi/`, `openapi.odin` | OpenAPI document construction in the subpackage, and registration and serving in `openapi.odin`. |
| `router/router.odin`, `router/method.odin` | Router API: add, compile and match, with method bits, the `Allow` text, and the HEAD fallback. |
| `router/pattern.odin`, `router/build.odin`, `router/param.odin` | Pattern check and tokens, parameter storage, and the prefix tree built at compile time. |
| `router/rule.odin`, `router/rule_dfa.odin` | Rules: the regular-expression parser and the state table that matches a segment. |
| `router/flatten.odin`, `router/static.odin`, `router/compile.odin`, `router/tables.odin` | The flat tables of the tree, the whole-path hash table, one block with carved tables, and the table types. |
| `router/check.odin`, `router/search.odin`, `router/search_full.odin`, `router/scan.odin` | The compile-time proof that every table index is in range, the straight walk, the full search, and byte scanning. |
| `router_bridge.odin`, `router_internal.odin` | Bridges that re-export router types and helpers from `lib/ono/router` under the `ono` names. |
| `THIRD_PARTY_LICENSES.md` | License texts of the routers whose ideas the router uses. |
| `lib/ono/` test files | End-to-end and unit tests for apps, routing, middleware, sessions, authentication, cache, compression, idempotency, live streams, channels, late replies, blocking handlers, timeouts, shutdown, and the test client. |
| `lib/ono/` test files | End-to-end and unit tests for apps, routing, middleware, sessions, authentication, cache, compression, idempotency, live streams, channels, late replies, shutdown, WebSocket routes and rooms, and the test client. |
| `lib/ono/` test files | End-to-end and unit tests for apps, routing, live streams, channels, late replies, blocking handlers, shutdown, and the test client. `chain_prepare_test.odin` holds the tests that need prepared middleware internals of this package. |
| `lib/ono/middleware/tests/` test files | Whole-app tests of the built-in middleware (package `ono_middleware_tests`): access log, authentication, body limits, cache, compression, CORS, CSRF, ETag, idempotency, IP filtering, JWT, language, metrics, rate limits, request IDs, security headers, sessions, timeouts, timing and Zstd. |
| `lib/ono/middleware/` test files | Tests for the subpackages and helpers: tokens, CSRF, IP filtering, rate limits, request IDs, timing and Zstd, access-log lines, cache stores, compression loops, metrics tables, and session cookies. |
| `lib/ono/router/` test files | Router precedence, bounds, methods, rules, scanning, table checks, and random comparisons with plain reference matchers. |

## Authentication

### Basic authentication

`middleware.Basic` checks HTTP Basic credentials before the handler. `middleware.basic_user(c)` returns the
accepted name. Use HTTPS to protect credentials in transit.

| Setting | Meaning |
| --- | --- |
| `users` | Accepted `middleware.Basic_User` values with `name` and `password`; one of `users` or `check` is required. |
| `check` | Optional `proc(r, name, password) -> bool` that accepts credentials. |
| `realm` | Challenge realm; quotes, backslashes, control bytes and values over 256 bytes are rejected. |
| `skip` | Optional procedure that bypasses authentication. |

```odin
package main

import "core:fmt"
import "core:os"
import "onaz:ono"
import "onaz:ono/middleware"

App_State :: struct {}

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)
	users := []middleware.Basic_User{{name = "alice", password = os.get_env("ALICE_PASSWORD", context.allocator)}}
	ono.use(&app, middleware.Basic{users = users, realm = "Members"})
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

### Bearer authentication

`middleware.Bearer` accepts a configured token or one approved by `check`. Missing tokens receive 401,
malformed tokens receive 400, and incorrect tokens receive 401 with `invalid_token`.
`middleware.Token_From` has `header`, `scheme`, `cookie` and `query`; its zero value reads
`Authorization: Bearer`. Setting `header` without a scheme makes it an API key header.

| Setting | Meaning |
| --- | --- |
| `tokens` | Accepted token values; an empty value is rejected at startup; one of `tokens` or `check` is required. |
| `check` | Optional `proc(r, token) -> bool` that accepts a token. |
| `from` | `middleware.Token_From` source; zero selects Authorization Bearer. |
| `realm` | Optional challenge realm. |
| `skip` | Optional procedure that bypasses authentication. |

```odin
package main

import "core:fmt"
import "core:os"
import "onaz:ono"
import "onaz:ono/middleware"

App_State :: struct {}

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)
	token := os.get_env("API_TOKEN", context.allocator)
	ono.use(&app, middleware.Bearer{tokens = []string{token}, from = {header = "X-Api-Key"}})
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

### JWT authentication

`middleware.Jwt` verifies tokens and puts the verified header, claims and payload on the context.
The algorithm always comes from the configured key, never from the token; an unknown `kid` is
refused. A key set can be replaced while requests are running. Create one `middleware.Jwt_Keys`, call
`middleware.jwt_keys_set(&keys, json)` (the optional third argument selects the allocator), and keep it
alive until the app stops. Keep the key objects that `middleware.Jwt.key` and `middleware.Jwt_Keys` point to
alive for as long as the app runs; the middleware copies only its text slices and HMAC secret.
Call `middleware.jwt_keys_destroy` afterwards. Each key needs a unique, non-empty `kid`. A custom allocator
passed to `middleware.jwt_keys_set` must stay valid and be safe across threads until that set is replaced
or destroyed. The old direct call `ono.jwt_auth_middleware(c, cfg)` still works.

| Setting | Meaning |
| --- | --- |
| `keys` | Replaceable `middleware.Jwt_Keys`; each key determines the allowed algorithm. |
| `key`, `algorithm` | Single verification key and its allowed algorithm when `keys` is nil. |
| `verify_options` | Claim checks; zero uses the JWT defaults. |
| `from` | `middleware.Token_From` source; zero selects Authorization Bearer. |
| `header_name`, `scheme` | Legacy header settings; do not combine them with `from`. |
| `optional` | Allow a missing token; an invalid token is still rejected. |
| `check` | Optional `proc(r, claims) -> bool` that accepts verified claims. |
| `skip` | Optional procedure that bypasses authentication. |

```odin
package main

import "core:fmt"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:crypto/jwt"

App_State :: struct {}

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)
	keys: middleware.Jwt_Keys
	defer middleware.jwt_keys_destroy(&keys)
	jwks_document := transmute([]u8)string(`{"keys":[]}`)
	if middleware.jwt_keys_set(&keys, jwks_document) != jwt.Error.None {
		return
	}
	ono.use(&app, middleware.Jwt{keys = &keys})
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

### Sessions

`middleware.Session` stores encrypted session data in a cookie by default (`.Cookie`, at most 4 KB,
no server memory). `.Memory` keeps a 256-bit random id in the cookie and the data in a bounded
store shared by all loops; expired entries are swept in bounded steps and least recently used
entries are evicted first. `.Redis` keeps the same id cookie, but the data lives in Redis (or
Valkey) under the key prefix of the shared `redis_store.Store` plus `session:` and the SHA-256
hash of the id, never the id itself. Several servers can share one session this way. A request
with a valid cookie loads it before the chain goes on, with one Redis round trip; a changed
session is written back before the answer goes out, holding the answer (see "Holding an
answer"), and an unchanged one writes nothing except an expiry-only refresh. A new session
uses a plain `SET`, a changed existing one `SET ... XX` (so a session removed by another
request never comes back), renewing the id sets the new key and deletes the old in one
`EVAL` script, and destroying deletes the key. What a missing reply means follows
`redis_store.Store.on_failure`: `Refuse` (the default) answers 503, `Go_On` continues with an
empty session on load and sends no session cookie after a failed store. The stored value
starts with a version byte; a value that cannot be read counts as no session.

| Setting | Meaning |
| --- | --- |
| `store` | `.Cookie`, `.Memory` or `.Redis`; zero selects `.Cookie`. |
| `redis` | Shared Redis store for the `.Redis` store; required there, rejected with the other stores. |
| `secret`, `secrets` | One key or a rotation list of up to 16 keys, each 32 bytes. |
| `cookie_name`, `path`, `domain` | Cookie scope; defaults are `session` and `/`. |
| `same_site`, `insecure` | SameSite defaults to `Lax`; Secure is on unless `insecure` is true. HttpOnly is always on. |
| `lifetime_seconds`, `idle_seconds` | Absolute and idle expiry; zero lifetime defaults to one day, zero idle disables idle expiry. |
| `max_sessions`, `max_bytes` | Memory-store limits split across shards; defaults are 1,024 entries and 1 MiB. For `.Redis`, `max_bytes` caps one session value (at most 4 KB). |
| `skip` | Optional procedure that bypasses the middleware. |

```odin
package main

import "core:fmt"
import "core:os"
import "onaz:ono"
import "onaz:ono/middleware"
import "onaz:ono/middleware/session"

App_State :: struct {}

login :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	if !session.set(c, "user", "alice") {
		return ono.err(500, "session unavailable")
	}
	return ono.text(200, "ok")
}

main :: proc() {
	app := ono.app_init(App_State, App_State{})
	defer ono.app_destroy(&app)
	secret := transmute([]u8)os.get_env("SESSION_SECRET", context.allocator)
	if len(secret) != 32 {
		return
	}
	ono.use(&app, middleware.Session{secret = secret, store = .Memory})
	ono.get(&app, "/login", login)
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err, ono.app_error(&app))
	}
}
```

With Redis shared by several servers, one `Store` serves every loop of each server:

```odin
import redis "onaz:db/redis"
import rstore "onaz:ono/middleware/redis_store"

store := rstore.Store{options = redis.Connect_Options{host = "127.0.0.1", port = 6379}}
ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret})
```

Keep the `Store` at a stable address while the app runs, as `redis_store` requires.

`session.get(c, key)` returns a value and whether it exists. `session.set(c, key, value)`
returns whether it fit, `session.remove(c, key)` deletes a key, `session.destroy(c)` expires
the session, and `session.renew(c)` changes its identifier while keeping the data. The session
is loaded on first use and saved only when it changed or needs a longer life; only then is a
`Set-Cookie` sent. Change the session before starting a stream so the cookie is saved before
the first byte. Cookie sessions are stateless: an old copied cookie remains valid until it
expires. Concurrent read-modify-write requests for the same session can overwrite one another,
so serialize such updates when needed.

## Verification

| Command | Result |
| --- | --- |
| `odin check lib/ono -no-entry-point $FLAGS` | Pass |
| `odin check lib/ono -no-entry-point -target:windows_amd64 $FLAGS` | Pass |
| `odin check lib/ono -no-entry-point -target:darwin_arm64 $FLAGS` | Pass |
| `timeout 60 odin test lib/ono $FLAGS -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | Pass |
