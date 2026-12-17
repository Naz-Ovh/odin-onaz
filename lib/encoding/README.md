# onaz:encoding

General-purpose, dependency-free, platform-independent encoding and decoding packages for Onaz (with future codecs such as `base58` living alongside the configuration formats below).

## Packages

| Package | Brief |
| --- | --- |
| [njson](njson/) | Pure-Odin RFC 8259 JSON engine combining a 16-byte pre-order flat DOM (`yyjson`-style), portable `core:simd` string/whitespace scanning (`sonic-rs`-style), zero-alloc On-Demand `Cursor`, Eisel-Lemire/Schubfach numbers, SIMD emitter, and direct `marshal`/`unmarshal` (`onaz:encoding/njson`). |
| [toml](toml/) | Pure-Odin TOML 1.1 parser, Go-style `marshal`/`unmarshal`, DOM, canonical TOML/JSON emitters, stack `Builder`, and format-preserving `edit_scalar` (`onaz:encoding/toml`). |
| [yaml](yaml/) | Pure-Odin YAML 1.2 Core Schema parser (flat DOM tree, zero-copy scalars, on-demand value access), Go-style `marshal`/`unmarshal`, canonical and style-preserving `emit`, canonical event-stream formatter, JSON converter, and format-preserving `edit_scalar` (`onaz:encoding/yaml`). |
| [codec](codec/) | Shared reflection, struct-tag, numeric-narrowing, hook-lookup, and error-path helpers used by the `toml` and `yaml` marshal/unmarshal code (`onaz:encoding/codec`). |
| [rlp](rlp/) | Canonical Ethereum RLP encoder and strict zero-copy decoder (`onaz:encoding/rlp`). |
| [base58](base58/) | Base58 and Base58Check (Bitcoin alphabet) with allocating and buffer-based APIs (`onaz:encoding/base58`). |
| [bcs](bcs/) | Binary Canonical Serialization (Sui/Aptos): strict zero-copy encoder/decoder plus reflection marshal/unmarshal (`onaz:encoding/bcs`). |
| [protobuf](protobuf/) | Proto3 wire-format codec without a compiler: strict zero-copy encoder/decoder plus `pb`-tag reflection marshal/unmarshal (`onaz:encoding/protobuf`). |

Run the included CPU benchmark comparing `toml`, `yaml`, and `core:encoding/json` with:

```sh
odin run tools/bench_encoding -collection:onaz=. -o:speed
```
