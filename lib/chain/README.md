# onaz:chain

Blockchain-specific packages for Onaz, organized per chain family (`chain/evm/*`, with future `chain/sui/*`, `chain/solana/*`, and `chain/hedera/*`). Shared encoding and cryptography live in `onaz:encoding/*` (such as `encoding/rlp`) and `onaz:crypto/*` (such as `crypto/secp256k1`).

## Multi-chain imports

Keep the `chain/<family>/rpc` paths and use distinct package declarations
(`evm_rpc`, `sui_rpc`, `sol_rpc`). Odin defaults the local import name to
the final path component, so use explicit names when combining clients:

```odin
import evm_rpc "onaz:chain/evm/rpc"
import sui_rpc "onaz:chain/sui/rpc"
import sol_rpc "onaz:chain/solana/rpc"
```

## Packages

| Package | Brief |
| --- | --- |
| [evm/types](evm/types/) | Core EVM primitive types (`U256`, `I256`, EIP-55 `Address`, `Hash`, `Bloom`, EIP-2/EIP-155 `Signature`, `keccak256`, and unit parsing/formatting) (`onaz:chain/evm/types`). |
| [evm/tx](evm/tx/) | Ethereum transaction envelopes (Legacy/EIP-155, EIP-2930, EIP-1559, EIP-7702), signing hashes, secp256k1 signing, sender recovery, and EIP-7702 authorizations (`onaz:chain/evm/tx`). |
| [evm/abi](evm/abi/) | Pure-Odin Solidity ABI type parser, head/tail encode/decode, `encode_packed`, selectors/topics, event log & revert decoders, and JSON ABI parser (`onaz:chain/evm/abi`). |
| [evm/eip712](evm/eip712/) | Pure-Odin EIP-191 (`personal_sign`, validator data) and EIP-712 typed structured data hashing + `eth_signTypedData_v4` JSON parser (`onaz:chain/evm/eip712`). |
| [evm/rpc](evm/rpc/) | Ethereum JSON-RPC 2.0 client: HTTP / mock / custom transports, batch requests, strict QUANTITY/DATA parsing, typed `eth_*` calls (`onaz:chain/evm/rpc`). |
| [evm/signer](evm/signer/) | Wallet-to-client signing boundary: local, HD (mnemonic) and external signers behind one tagged union for messages, EIP-712, transactions and EIP-7702 authorizations (`onaz:chain/evm/signer`). |
| [evm/client](evm/client/) | High-level client: tx filling/sending, receipt polling, contract calls with revert decoding, ERC-20/721/1155 and Multicall3 helpers, EIP-1193 wallet router with approval hook (`onaz:chain/evm/client`). |
| [evm/ens](evm/ens/) | ENS namehash, labelhash, DNS encoding, ASCII ENSIP-15 normalization, resolver/Universal Resolver calldata and decoders, and Universal Resolver address/text/reverse lookup (`onaz:chain/evm/ens`). |
| [evm/siwe](evm/siwe/) | EIP-4361 Sign-In with Ethereum: `Message`, strict ABNF parse/byte-exact format, EIP-191 verify, signer signing and nonce generation (`onaz:chain/evm/siwe`). |
| [sui/core](sui/core/) | Sui Ed25519 keys (`suiprivkey`), addresses, intent signing, BCS `TransactionData` V1, `pay_sui` builder and digests (`onaz:chain/sui/core`). |
| [sui/rpc](sui/rpc/) | Sui JSON-RPC client on net/jsonrpc: balances, coins, objects, gas price, dry run, execute, transaction blocks, events, gas coin selection, `pay_sui_and_execute` (`onaz:chain/sui/rpc`). |
| [hedera/core](hedera/core/) | Hedera account IDs (HIP-15 checksums), Ed25519/ECDSA keys (DER, mnemonic), CryptoTransfer transactions: build, sign, hash, parse, verify (`onaz:chain/hedera/core`). |
| [hedera/mirror](hedera/mirror/) | Read-only Hedera Mirror Node REST client: accounts, balances, tokens, transactions, fees, nodes, contract call simulation, paging (`onaz:chain/hedera/mirror`). |
| [solana/core](solana/core/) | Solana keys, PDAs/ATAs, compact-u16, legacy and v0 messages with lookup tables, transactions, System/ComputeBudget/Memo/SPL Token instructions (`onaz:chain/solana/core`). |
| [solana/rpc](solana/rpc/) | Solana JSON-RPC client on net/jsonrpc: balances, accounts, blockhash, fees, simulate, send, confirm, token accounts, WebSocket subscriptions (`onaz:chain/solana/rpc`). |
| [wallet](wallet/) | Multi-chain wallet core: locked/unlocked state, BIP-39/BIP-32/SLIP-0010 accounts on EVM/Solana/Sui/Hedera, message/transaction signing dispatch, Hedera account-id mappings, and versioned vault-backed OWAL storage (`onaz:chain/wallet`). |
