# onaz:chain/sui

Sui-specific packages for Onaz. Shared encoding and cryptography live in
`onaz:encoding/*` and `onaz:crypto/*`.

## Packages

| Package | Brief |
| --- | --- |
| [core](core/) | Sui Ed25519 keys, `suiprivkey` Bech32, `0x`-hex addresses, intent-message signing and verification, BCS `TransactionData` V1 types/codecs with all seven commands, `pay_sui` builder, and Base58 transaction digests (`onaz:chain/sui/core`). |
| [rpc](rpc/) | Legacy Sui JSON-RPC 2.0 client over `onaz:net/jsonrpc`: typed balances, coins, objects, gas/chain info, dry run, execute, transaction blocks, paged events, gas coin selection, `pay_sui_and_execute`, and transaction waiting (`onaz:chain/sui/rpc`). |
