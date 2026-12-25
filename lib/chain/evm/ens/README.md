# onaz:chain/evm/ens

ENS name encoding and resolution for Odin, built on
`onaz:chain/evm/{types,abi,rpc,client}`. It provides full ENSIP-15
name normalization (emoji, confusables, whole-script checks and
NFC), EIP-137 namehash, labelhash and ENSIP-10 DNS wire encoding,
low-level calldata builders/decoders for resolver and Universal
Resolver calls, and high-level `resolve_address`, `lookup_address`
and `get_text` through the ENS Universal Resolver.

Import it as `import "onaz:chain/evm/ens"` with `-collection:onaz=.`.

## Example

```odin
import ens "onaz:chain/evm/ens"

// High-level: one call through the Universal Resolver.
addr, err := ens.resolve_address(&c, "vitalik.eth")

// Low-level: namehash -> dns_encode -> calldata -> rpc -> decoders.
node, _ := ens.namehash("vitalik.eth")
dns, _ := ens.dns_encode("vitalik.eth")
defer delete(dns)
inner, _ := ens.addr_calldata(node)
defer delete(inner)
outer, _ := ens.resolve_calldata(dns, inner)
defer delete(outer)
ret, _ := rpc.call(&c.rpc, rpc.Call_Request{
	to = ens.UNIVERSAL_RESOLVER_ADDRESS, data = outer,
}, rpc.Block_Tag_Name.Latest)
```

A complete offline runnable program is in `example/main.odin`
(`odin run chain/evm/ens/example -collection:onaz=.`). It shows
ENSIP-15 `normalize`/`beautify` and the low-level tokenizer helpers,
then resolves `vitalik.eth` with a recorded mainnet `eth_call`
result through `rpc.Mock_Transport`, repeating the same lookup via
the low-level procs.

## API

### High-level

- `normalize(name, allocator) -> (string, Error)` returns the
  ENSIP-15-normalized name as an owned string.
- `beautify(name, allocator) -> (string, Error)` is normalize with
  the reference display tweaks (canonical emoji, non-Greek xi
  capitalized).
- `resolve_address(c, name, universal_resolver := UNIVERSAL_RESOLVER_ADDRESS,
  block := .Latest, allocator) -> (types.Address, Error)` resolves a
  name through Universal Resolver `resolve(bytes,bytes)` +
  `addr(bytes32)`.
- `lookup_address(c, addr, universal_resolver := ..., block := .Latest,
  allocator) -> (string, Error)` performs reverse resolution via
  ENSIP-19 `reverse(bytes,uint256)` (ETH coin type 60), then
  forward-verifies the returned primary name with `resolve_address` and
  returns `.Forward_Mismatch` on disagreement. The returned name is
  owned by the caller.
- `get_text(c, name, key, universal_resolver := ..., block := .Latest,
  allocator) -> (string, Error)` reads an EIP-634 text record. The
  returned string is owned by the caller.

Every high-level call accepts an overridable Universal Resolver address;
the default `UNIVERSAL_RESOLVER_ADDRESS` is
`0xeEeEEEeE14D718C2B47D9923Deab1335E144EeEe`, the official ENS DAO
proxy on Ethereum mainnet and testnets (source:
<https://docs.ens.domains/resolvers/universal> and alloy-ens). Errors are
mapped to the package's `Error` enum; RPC errors are released before
returning.

### Asynchronous lookups

Every high-level lookup has an asynchronous form driven by
`rpc.Async_Session`, using the same calldata encoder and strict result
decoders as the synchronous path. Queries require an explicit non-nil
block tag and nonzero resolver address; invalid queries return
`.Invalid_Query` before touching the session. Responses stay bounded by
the session's `max_response_bytes`.

- `async_resolve_address_request(q, allocator) -> (Async_Request, Error)`
  and `async_get_text_request(q, allocator)` prepare one owned `eth_call`
  descriptor. `async_request_descriptor(&req)` returns the borrowed
  `client.Async_Read_Request`; pass `req.method`, `req.user` and
  `req.build` to `fetch_adapter_begin_builder` or another browser
  adapter, then call `async_request_destroy(&req)`.
- The native session path is
  `async_resolve_address_begin(s, q, allocator) -> (id, body, Error)`,
  `async_resolve_address_complete(s, id, response, allocator) -> (types.Address, Error)`
  and `async_resolve_address_cancel(s, id) -> bool`.
  `async_resolve_address_result(result, allocator)` decodes a browser
  adapter's raw JSON result.
- `async_get_text_begin`, `async_get_text_complete`,
  `async_get_text_cancel` and `async_get_text_result` mirror the address
  path. The returned text is owned by the caller.
- `async_lookup_address_begin(s, &state, &q, allocator)` starts the
  reverse step in an `Async_Lookup_Address_State`.
  `async_lookup_address_complete(s, &state, id, response)` returns an
  `Async_Lookup_Address_Outcome`: a next owned `id` and `body` to send
  while the forward step is pending, or `done = true` with the owned
  confirmed `name`. Both steps keep the same resolver address and block
  tag, and the forward result must equal the queried address or
  `.Forward_Mismatch` is returned.
  `async_lookup_address_cancel(s, &state)` drops the pending step and
  releases state storage; `async_lookup_address_abort(&state)` releases
  state without touching a transport.
- For a browser-managed flow,
  `async_lookup_address_start(&state, &q, allocator)` returns the first
  `Async_Request`. After the adapter returns its id, call
  `async_lookup_address_on_sent(&state, id)`. Feed each raw adapter
  result to
  `async_lookup_address_step(&state, id, result) -> (Async_Lookup_Address_Update, Error)`;
  a non-done update owns the next `request`, while a done update owns
  `name`. `async_lookup_address_pending_id(&state)` exposes the current
  id for adapter cancellation.

Stale or mismatched ids are ignored without mutating lookup state and
return `.Stale_Response`; native single-step completion for a stale or
cancelled session id returns `.Rpc_Transport_Error`, matching
`rpc.async_complete`. Start/begin pins the allocator used for the flow's
owned primary name, next requests and final result, so release them with
that allocator. CCIP-Read (offchain lookup) is unchanged from the
synchronous path.

### Low-level

- Normalization (`ensip15.odin`, `ensip15_token.odin`,
  `ensip15_checks.odin`):
  - `normalize_detailed` / `beautify_detailed` return an
    `Error_Detail` with the `Error` code, failing label index,
    code point offset of the label in the input name, and the
    offending code point position/value.
  - `normalize_label` / `normalize_label_detailed` normalize one
    label; `normalize_name` is the legacy alias for `normalize`.
  - `tokenize_label(cps, allocator) -> ([]Token, Error)` splits a
    label's code points into `Valid`/`Mapped`/`Ignored`/`Emoji`/
    `Disallowed` tokens (longest emoji match first; token code
    points borrow the input or the generated tables).
  - `consume_emoji(cps) -> (consumed, canonical, ok)` is the
    longest-match emoji matcher.
  - Classifiers over the generated tables: `is_valid_cp`,
    `is_ignored_cp`, `is_combining_mark`, `is_nsm_cp`, `mapped_cps`.
  - Script groups: `script_group_count`, `script_group(idx)`,
    `group_has_cp`, `group_index_of`; whole-script confusables:
    `whole_of_confused`, `whole_members`; `emoji_canonical`.
- Encoding (`ens.odin`): `namehash(name)`, `labelhash(label)`,
  `dns_encode(name, allocator)`. All three use full ENSIP-15
  normalization and reject a normalized label longer than
  `MAX_LABEL_LEN` (255) bytes with `.Label_Too_Long` (`normalize`
  itself imposes no length limit).
- Calldata builders and decoders (`calldata.odin`):
  - `resolver_calldata(node)`, `addr_calldata(node)`,
    `addr_multichain_calldata(node, coin_type)`,
    `text_calldata(node, key)`, `contenthash_calldata(node)`,
    `name_calldata(node)`;
  - `resolve_calldata(name_dns, data)`, `reverse_calldata(name_dns)`
    (legacy `reverse(bytes)`), `reverse_coin_calldata(lookup_address,
    coin_type)` (`reverse(bytes,uint256)`);
  - decoders `decode_resolver_result`, `decode_addr_result`,
    `decode_addr_multichain_result`, `decode_text_result`,
    `decode_contenthash_result`, `decode_name_result`,
    `decode_resolve_result`, `decode_reverse_result`,
    `decode_reverse_coin_result`;
  - `coin_type_evm_chain(chain_id) -> (u64, bool)` implements ENSIP-11
    (`0x80000000 | chainId`, mainnet `1` maps to SLIP-0044 `60`).
- Constants: `UNIVERSAL_RESOLVER_ADDRESS`, `ENS_REGISTRY_ADDRESS`,
  `ENS_REVERSE_DOMAIN`, `ENS_COIN_TYPE_ETH`, `MAX_LABEL_LEN`, and the
  generated `ENSIP15_SPEC_COMMIT`, `ENSIP15_SPEC_CREATED`,
  `ENSIP15_SPEC_UNICODE`, `ENSIP15_SPEC_CLDR`, `ENSIP15_NSM_MAX`,
  `ENSIP15_GROUP_COUNT`.
- Result structs: `Resolve_Result`, `Reverse_Result`,
  `Reverse_Coin_Result`, `Error_Detail`, `Token`, `Script_Group`.

Ownership: builders and decoders allocate with the supplied allocator;
release returned calldata, `Resolve_Result.result`, decoded strings and
decoded bytes with `delete(value, allocator)`. Decoders free their
temporary ABI value arrays on every path. `tokenize_label` tokens
borrow the caller's code point slice and the generated tables, so only
the token slice itself is freed.

## Normalization scope

`normalize`, `beautify`, `namehash`, `labelhash` and `dns_encode`
implement full ENSIP-15: labels are tokenized with emoji sequences
matched longest-first (FE0F optional), valid code points kept,
mapped code points replaced, ignored code points dropped and
anything else rejected; text runs are NFC-normalized; then per
label: leading-underscore, `--` at positions 3–4 (ASCII), leading
combining mark, emoji+combining-mark, fenced-character placement
(apostrophe U+2019, fraction slash U+2044, middle dot U+00B7),
single-script-group membership, whole-script confusables, and the
non-spacing-mark rules (no repeats in a run, at most
`ENSIP15_NSM_MAX` = 4 per run) for groups without a combining-mark
whitelist. Failures are reported as `Error` values; the
`_detailed` procs also give the failing label and code point
position.

NFC/NFD are reused from `onaz:text/unicode_norm`: the spec
`nf.json` is Unicode 17.0.0, the same version as that package, so
its tables produce identical results. The generator asserts the
version match and fails rather than diverging if a future pinned
spec changes Unicode version.

The generated tables (`ensip15_tables_generated.odin`, produced by
`tools/ensip15_gen` from the pinned adraffy/ens-normalize.js spec)
are 489,050 bytes: code point sets are deduplicated sorted range
pairs, group sets share one pool, and emoji matching uses a flat
trie over FE0F-optional variants.

## Files

| File | Purpose |
| --- | --- |
| `ens.odin` | Errors, ENS constants, `namehash`, `labelhash`, `dns_encode`. |
| `ensip15.odin` | `normalize`/`beautify` (+ detailed forms), per-label pipeline. |
| `ensip15_token.odin` | Table lookups, emoji matcher, `tokenize_label`, `Script_Group`. |
| `ensip15_checks.odin` | Fenced, script-group, NSM and whole-script checks. |
| `ensip15_tables_generated.odin` | Generated ENSIP-15 tables (DO NOT EDIT; see `tools/ensip15_gen`). |
| `calldata.odin` | ABI calldata builders, result decoders, ENSIP-11 coin types. |
| `resolve.odin` | High-level Universal Resolver resolution through `client`/`rpc` and shared encoders/decoders. |
| `async_request.odin` | Owned async `eth_call` descriptor, strict JSON result framing and RPC error mapping. |
| `async_resolve.odin` | Async address and text lookups (request/begin/complete/cancel/result). |
| `async_lookup.odin` | Async two-step reverse-plus-forward lookup state machine. |
| `ens_test.odin` | Namehash/DNS/calldata vectors and mocked-RPC resolution tests. |
| `async_resolve_test.odin` | Async known-answer, malformed, oversized, revert, cancel and stale tests. |
| `async_lookup_test.odin` | Async reverse confirmation, mismatch, validation and allocation-failure sweeps. |
| `async_test_helpers_test.odin` | Shared allocation, response and fixture helpers for async tests. |
| `ensip15_test.odin` | ENSIP-15 subset, error-detail, beautify, low-level and full-suite tests. |
| `example/main.odin` | Offline normalization and resolution demo. |

## Tests

`odin test chain/evm/ens -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`

Async coverage includes known answers and sync equality for address, text
and reverse lookups, exact request wire and shared resolver/block tag
across both reverse steps, forward mismatch, malformed and empty
responses, oversized session and ABI results, revert mapping, cancel at
each step, stale responses, and allocation-failure sweeps at zero leaks.
The browser runtime suite in `examples/evm_browser/ens_test` runs the
async lookups through the Fetch adapter against a loopback fixture.

Covers EIP-137 namehash vectors (`""`, `eth`, `foo.eth`), ENS docs
vectors (`vitalik.eth`, `ens.eth`, `labelhash("eth")`), alloy-ens DNS
encoding vectors, invalid-label errors, all calldata selectors and
decoder round-trips, recorded mainnet `eth_call` resolution for
`vitalik.eth`, recorded reverse resolution, and a forward-verification
mismatch returning `.Forward_Mismatch`, at zero memory leaks.

ENSIP-15 coverage: 149 embedded cases selected from the official
`tests.json` (emoji, mapped/confusable, mixed-script and
error categories), error-detail/beautify/low-level/namehash tests,
plus the full official suite when configured:

```sh
odin test chain/evm/ens -collection:onaz=. \
  -define:ENSIP15_TESTS=<path-to-tests.json>
```

With `ENSIP15_TESTS` unset the full-suite test logs a warning and
skips; set but unreadable, it fails. The full run passes all
38,613 cases of `tests.json` from adraffy/ens-normalize.js at
commit `0ac72cfcf5a08f3b2b32bd380eccff455cb65a69`.

## Credits

ENSIPs, EIP-137, the Universal Resolver interface and test vectors come
from the ENS project (<https://docs.ens.domains/>, EIP/ERC specs, CC0).
Full ENSIP-15 normalization follows ENSIP-15 as implemented by
adraffy/ens-normalize.js (MIT licence, Copyright (c) 2021 Andrew
Raffensperger): its `spec.json` tables, `nf.json` version data and
`validate/tests.json` vectors (commit
`0ac72cfcf5a08f3b2b32bd380eccff455cb65a69`) are the source of the
generated tables in `ensip15_tables_generated.odin` and of the
embedded/full test cases; the algorithm is expressed in this
package's own Odin idiom over `onaz:text/unicode_norm`. The
namehash/DNS-encoding edge cases and Universal Resolver address
constant were cross-checked against `alloy-ens` (MIT OR Apache-2.0).
The recorded mainnet results were produced by an `eth_call` against the
Universal Resolver at block tag `latest`.
