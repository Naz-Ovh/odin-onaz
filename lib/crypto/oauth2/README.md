# OAuth 2.0 + PKCE

`onaz:crypto/oauth2` implements OAuth 2.0 authorization code (RFC 6749), PKCE
S256 (RFC 7636), device authorization (RFC 8628) and token revocation
(RFC 7009). The protocol core is pure sans-I/O Odin; a thin driver in
`client.odin` executes requests through `onaz:net/http`.

## Sans-I/O core

- `pkce_generate()` returns a stack `Pkce` with a 43-character verifier and
  S256 challenge. `pkce_challenge_s256(verifier, dst)` fills a caller-owned
  `[43]u8` and matches RFC 7636 Appendix B.
- `generate_state(dst)` fills a caller buffer with unbiased URL-safe random
  characters.
- `build_auth_url(cfg, state, pkce, extra_params, allocator)` builds the
  authorization URL using strict RFC 3986 percent encoding.
- `parse_callback(query_or_url, expected_state, allocator)` accepts a redirect
  URL or query, percent-decodes parameters and compares `state` in constant
  time. `OAuth_Error` returns a populated `Callback_Result`; release it with
  `callback_destroy`.
- `build_exchange_body`, `build_refresh_body`, `build_client_credentials_body`,
  `build_device_authorize_body`, `build_device_token_body` and
  `build_revoke_body` build form-encoded request bodies. Returned strings are
  allocated with `allocator`.
- `parse_token_response(body, now_unix, allocator)` parses JSON responses with
  the zero-DOM `njson.Cursor` and falls back to
  `application/x-www-form-urlencoded` bodies (for legacy providers such as
  GitHub). OAuth errors return `Error.OAuth_Error` with populated
  `OAuth_Error_Info`. Owned results are released with `token_destroy` and
  `error_info_destroy`.
- `parse_device_response` parses RFC 8628 JSON device authorization responses;
  release with `device_code_destroy`.

## HTTP driver

`exchange_code`, `refresh_token`, `client_credentials`, `device_authorize`,
`poll_device_token` and `revoke_token` send form-encoded POST requests with
`Content-Type: application/x-www-form-urlencoded`. `Auth_Style` selects
`client_secret_basic` (Authorization header, body omits client credentials),
`client_secret_post` (credentials in the body) or `None` (public client_id in
the body). Non-2xx responses carrying an OAuth error are parsed and returned as
`Error.OAuth_Error`; other non-2xx responses return `Error.Bad_Status`.

State, verifier bytes, secrets and tokens are never logged or embedded in
error values. Every HTTP response is released with `http.result_destroy` on
all paths, and library procedures never use `context.temp_allocator`.

```odin
cfg := oauth2.Config{
	client_id     = "client-id",
	client_secret = "client-secret",
	auth_url      = "https://idp.example/authorize",
	token_url     = "https://idp.example/token",
	redirect_url  = "https://app.example/callback",
	scopes        = []string{"openid", "profile"},
	auth_style    = .Client_Secret_Basic,
}
pkce, perr := oauth2.pkce_generate()
state_buf: [32]u8
state, serr := oauth2.generate_state(state_buf[:])
url, uerr := oauth2.build_auth_url(cfg, state, &pkce)
// Redirect the user to url, then handle the callback:
cb, cerr := oauth2.parse_callback(callback_url, state)
defer oauth2.callback_destroy(&cb)
tok, info, terr := oauth2.exchange_code(cfg, cb.code, &pkce)
defer oauth2.token_destroy(&tok)
defer oauth2.error_info_destroy(&info)
```

## Files and tests

| File | Purpose |
| --- | --- |
| `types.odin` | Error, Config, Auth_Style, Pkce, Token, error/device/callback results and destroy helpers |
| `pkce.odin` | Verifier/challenge generation, S256 hashing and URL-safe random state |
| `core.odin` | Percent encoding, authorization URL, callback parsing, request body builders |
| `token.odin` | JSON `njson.Cursor` and form-urlencoded token/error/device response parsing |
| `client.odin` | `onaz:net/http` token, device and revocation driver |
| `oauth2_test.odin` | Offline vectors/parsers plus loopback HTTP tests and leak tracking |

Tests cover RFC 7636 Appendix B, constant-time state checks, JSON and legacy
form responses, all grant/revoke request bodies, OAuth error responses,
loopback HTTP transcription with Basic and Post auth, and tracked allocator
zero-leak checks.
