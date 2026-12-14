# onaz:crypto/bip39

Pure-Odin BIP-39 English mnemonics and seeds. No C bindings and no network:
it imports only `core:crypto`, `core:crypto/hash`, `core:crypto/pbkdf2`,
`core:mem`, and `core:strings`, so it is portable and WASM-safe. Import it as
`import "onaz:crypto/bip39"` with `-collection:onaz=.`.

## Overview

- Generates 12/15/18/21/24-word English mnemonics from `core:crypto` random
  entropy (`generate`) or from caller-supplied entropy of 16/20/24/28/32 bytes
  (`entropy_to_mnemonic`).
- Validates the ASCII encoding, exact single-space separators, word count,
  English wordlist membership, and SHA-256 checksum (`validate`).
- Converts a mnemonic back to entropy (`mnemonic_to_entropy`).
- Derives the 64-byte seed with PBKDF2-HMAC-SHA512, 2048 rounds, and salt
  `"mnemonic" + passphrase` (`to_seed`, `seed_from_normalized`).
- Embeds the official 2048-word English list at compile time with
  `#load("english.txt", string)`. Word lookup is a binary search over fixed
  line offsets (`wordlist_offsets.odin`), never a linear scan.
- Mnemonics and passphrases are accepted as strict single-space-separated
  lowercase words: leading, trailing, repeated, or non-space whitespace is
  rejected with `Invalid_Whitespace`.

## Normalisation choice (non-ASCII)

BIP-39 specifies NFKD normalisation of the mnemonic and passphrase before
PBKDF2. ASCII is unchanged by NFKD, so pure-ASCII input takes the direct fast
path. This package intentionally does **not** ship Unicode NFKD tables and
rejects any non-ASCII mnemonic or passphrase byte with `Error.Non_ASCII`.
Callers that need non-ASCII passphrases must normalise/reject them above this
package (and should not silently substitute an unnormalised byte string).

## Secrets and ownership

- `Seed` is `[64]u8`. The **caller must wipe** the returned seed with
  `mem.zero_explicit(&seed, size_of(seed))` on every path after use.
- The package wipes all intermediate secrets it creates (entropy stack
  buffers, indices, SHA-256 checksum digests, salt copies, PBKDF2 HMAC state)
  on success and error paths. Returned mnemonic strings and entropy slices are
  caller-owned; wipe them before `delete(mnemonic, allocator)` /
  `delete(entropy, allocator)`.
- Secret values are never printed or embedded in error messages.

## API

### High level

- `Word_Count :: enum u8 { W12, W15, W18, W21, W24 }` — requested mnemonic
  length.
- `Seed :: [64]u8` — BIP-39 seed (caller wipes).
- `Error` — `None` (zero value, success), `Invalid_Word_Count`,
  `Invalid_Entropy_Length`, `Unknown_Word`, `Invalid_Checksum`,
  `Random_Failed`, `Out_Of_Memory`, `Non_ASCII`, `Invalid_Whitespace`,
  `Invalid_Index`, `Input_Too_Long`.
- `generate(count: Word_Count, allocator := context.allocator) -> (string, Error)`
  — fresh random entropy from `core:crypto` to an English mnemonic. Returns
  `Random_Failed` on runtimes without `crypto.HAS_RAND_BYTES`; allocation
  failure is `Out_Of_Memory`.
- `validate(mnemonic: string) -> Error` — checks ASCII, separators, word
  count, words, and checksum without allocating.
- `to_seed(mnemonic, passphrase: string) -> (Seed, Error)` — validates the
  mnemonic, rejects non-ASCII, and derives the 64-byte seed. Caller wipes the
  returned seed.

### Low level

- `entropy_to_mnemonic(entropy: []u8, allocator := context.allocator) -> (string, Error)`
  — 16/20/24/28/32-byte entropy to a single-space-separated mnemonic.
- `mnemonic_to_entropy(mnemonic: string, allocator := context.allocator) -> ([]u8, Error)`
  — validates and decodes a mnemonic to allocated entropy (16/20/24/28/32
  bytes).
- `word_index(word: string) -> (int, Error)` — English word to index
  `[0, 2048)`, `Unknown_Word` if absent.
- `index_word(index: int) -> (string, Error)` — index `[0, 2048)` to a
  borrowed wordlist string, `Invalid_Index` if out of range.
- `seed_from_normalized(mnemonic, passphrase: string, allocator := context.allocator) -> (Seed, Error)`
  — PBKDF2-HMAC-SHA512 derivation for already NFKD-normalised input, without
  re-checking the mnemonic checksum. ASCII only (`Non_ASCII` otherwise).
  Caller wipes the returned seed.
- Constants: `SEED_BYTES` (64), `WORDLIST_WORDS` (2048), `MAX_WORDS` (24),
  `WORD_BITS` (11), `MIN_ENTROPY_BYTES` (16), `MAX_ENTROPY_BYTES` (32),
  `PBKDF2_ROUNDS` (2048).

## Usage

```odin
import "core:mem"
import "onaz:crypto/bip39"

mnemonic, err := bip39.generate(.W12, context.allocator)
if err != .None {
	return
}
// mnemonic is caller-owned; wipe before deleting when it is secret.
seed, seed_err := bip39.to_seed(mnemonic, "TREZOR")
if seed_err == .None {
	defer mem.zero_explicit(&seed, size_of(seed))
	// use seed[0:32] / seed[32:64] with SLIP-10/BIP-32 ...
}

entropy, eerr := bip39.mnemonic_to_entropy(
	"abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
)
if eerr == .None {
	defer delete(entropy)
	phrase, _ := bip39.entropy_to_mnemonic(entropy)
	defer delete(phrase)
}
```

## Files

| File | Purpose |
| --- | --- |
| `bip39.odin` | Public types/errors, embedded wordlist binary search, validation, entropy/mnemonic conversion, random generation. |
| `seed.odin` | PBKDF2-HMAC-SHA512 seed derivation (`to_seed`, `seed_from_normalized`) and secret wiping. |
| `english.txt` | Official BIP-39 2048-word English wordlist, embedded via `#load`. |
| `wordlist_offsets.odin` | Generated line-start offset table for binary search over `english.txt` (2049 `u16` offsets). |
| `bip39_test.odin` | Unit, negative, wordlist-integrity, roundtrip, and official vector tests. |
| `example/main.odin` | Runnable high-level + low-level example. |

## Tests

`odin test crypto/bip39 -collection:onaz=. -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`

Covers:

- All 24 official English vectors from Trezor `python-mnemonic`'s
  `vectors.json` (passphrase `"TREZOR"`, 12/18/24 words), plus two additional
  15/21-word vectors generated independently with Python
  `hashlib.pbkdf2_hmac`.
- Anvil/Foundry mnemonic `test test test test test test test test test test test junk`
  with empty passphrase, seed computed independently with Python
  `hashlib.pbkdf2_hmac("sha512", ..., b"mnemonic", 2048, 64)` and pinned.
- Entropy/mnemonic roundtrips for all five sizes, deterministic boundary
  entropy, and `generate` for every `Word_Count`.
- Negative cases: bad checksum, unknown word, wrong count, extra whitespace
  (leading/trailing/double/tab), empty phrase, non-ASCII mnemonic/passphrase,
  invalid entropy lengths, out-of-range `index_word`, and absent
  `word_index`.
- Wordlist integrity (SHA-256 of `english.txt`), 2048 entries, and
  `index_word`/`word_index` roundtrip for every word.

## Credits

- BIP-39 specification and official English wordlist:
  [bitcoin/bips](https://github.com/bitcoin/bips) `bip-0039` (MIT).
- Official English test vectors: [trezor/python-mnemonic](https://github.com/trezor/python-mnemonic)
  `vectors.json` (MIT).
- Algorithm and edge-case reference: alloy-rs `coins-bip39` (MIT / Apache-2.0);
  implemented independently in Odin.
