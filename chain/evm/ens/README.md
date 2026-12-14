# onaz:chain/evm/ens

ENS name encoding and resolution for Odin, built on
`onaz:chain/evm/{types,abi,rpc,client}`. It provides EIP-137 namehash,
labelhash and ENSIP-10 DNS wire encoding, ASCII ENSIP-15 label
normalization, low-level calldata builders/decoders for resolver and
Universal Resolver calls, and high-level `resolve_address`,
`lookup_address` and `get_text` through the ENS Universal Resolver.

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
	to = ens.UNIVERSAL_RESOLVER_ADDRESS,
	data = outer,
}, rpc.Block_Tag_Name.Latest)
```

A complete offline runnable program is in `example/main.odin`
(`odin run chain/evm/ens/example -collection:onaz=.`). It resolves
`vitalik.eth` with a recorded mainnet `eth_call` result through
`rpc.Mock_Transport`, then repeats the same lookup via the low-level
procs.

## API

### High-level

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

### Low-level

- Normalization/encoding (`ens.odin`): `normalize_name(name, allocator)`,
  `namehash(name)`, `labelhash(label)`, `dns_encode(name, allocator)`.
  `namehash` and `labelhash` are zero-allocation.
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
  `ENS_REVERSE_DOMAIN`, `ENS_COIN_TYPE_ETH`, `MAX_LABEL_LEN`.
- Result structs: `Resolve_Result`, `Reverse_Result`,
  `Reverse_Coin_Result`.

Ownership: builders and decoders allocate with the supplied allocator;
release returned calldata, `Resolve_Result.result`, decoded strings and
decoded bytes with `delete(value, allocator)`. Decoders free their
temporary ABI value arrays on every path.

## Normalization scope

`normalize_name`, `namehash`, `labelhash` and `dns_encode` implement the
ASCII subset of ENSIP-15: uppercase ASCII is lowercased, labels accept
`[a-z0-9$-]`, `_` may only appear as a leading prefix, the 3rd and 4th
characters cannot both be `-`, empty labels are rejected, and labels
are limited to 255 bytes. Bytes `>= 0x80` return
`.Non_Ascii_Unsupported`. Full ENSIP-15 requires the Unicode
normalization and confusable tables, which are not bundled here.

## Files

| File | Purpose |
| --- | --- |
| `ens.odin` | Errors, ENS constants, normalization, `namehash`, `labelhash`, `dns_encode`. |
| `calldata.odin` | ABI calldata builders, result decoders, ENSIP-11 coin types. |
| `resolve.odin` | High-level Universal Resolver resolution through `client`/`rpc`. |
| `ens_test.odin` | Namehash/DNS/calldata vectors and mocked-RPC resolution tests. |
| `example/main.odin` | Offline high-level and low-level resolution demo. |

## Tests

`odin test chain/evm/ens -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`

Covers EIP-137 namehash vectors (`""`, `eth`, `foo.eth`), ENS docs
vectors (`vitalik.eth`, `ens.eth`, `labelhash("eth")`), alloy-ens DNS
encoding vectors, invalid-label errors, all calldata selectors and
decoder round-trips, recorded mainnet `eth_call` resolution for
`vitalik.eth`, recorded reverse resolution, and a forward-verification
mismatch returning `.Forward_Mismatch`, at zero memory leaks.

## Credits

ENSIPs, EIP-137, the Universal Resolver interface and test vectors come
from the ENS project (<https://docs.ens.domains/>, EIP/ERC specs, CC0).
The namehash/DNS-encoding edge cases and Universal Resolver address
constant were cross-checked against `alloy-ens` (MIT OR Apache-2.0).
The recorded mainnet results were produced by an `eth_call` against the
Universal Resolver at block tag `latest`.
