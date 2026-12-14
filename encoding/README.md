# onaz:encoding

General-purpose, dependency-free, platform-independent encoding and decoding packages for Onaz (with future codecs such as `base58` living alongside the configuration formats below).

## Packages

| Package | Brief |
| --- | --- |
| [toml](toml/) | Pure-Odin TOML 1.1 parser, Go-style `marshal`/`unmarshal`, DOM, canonical TOML/JSON emitters, stack `Builder`, and format-preserving `edit_scalar` (`onaz:encoding/toml`). |
| [yaml](yaml/) | Pure-Odin YAML 1.2 Core Schema parser (flat DOM tree, zero-copy scalars, on-demand value access), canonical event-stream formatter, JSON converter, and format-preserving `edit_scalar` (`onaz:encoding/yaml`). |

Run the included CPU benchmark comparing `toml`, `yaml`, and `core:encoding/json` with:

```sh
odin run tools/bench_encoding -collection:onaz=. -o:speed
```
