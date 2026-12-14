// BIP-39 English mnemonics: entropy/checksum encoding, word validation, and
// conversion between entropy and the 12/15/18/21/24-word mnemonic forms.
//
// BIP-39 requires NFKD normalisation of the mnemonic and passphrase. ASCII
// input is already NFKD and takes an allocation-free fast path; other valid
// UTF-8 input is normalised through onaz:text/unicode_norm.nfkd. Invalid
// UTF-8 fails with Error.Invalid_UTF8.
package bip39

import "base:runtime"
import "core:crypto"
import "core:crypto/hash"
import "core:mem"
import "core:strings"
import "onaz:text/unicode_norm"

// Seed is the 64-byte BIP-39 seed. It is returned by value and is not wiped
// automatically; the caller must wipe it with mem.zero_explicit after use.
Seed :: [64]u8

// Word_Count selects one of the five BIP-39 mnemonic lengths.
Word_Count :: enum u8 {
	W12,
	W15,
	W18,
	W21,
	W24,
}

// Error is the result code of every fallible operation. None is the zero
// value and means success.
Error :: enum {
	None,
	Invalid_Word_Count,
	Invalid_Entropy_Length,
	Unknown_Word,
	Invalid_Checksum,
	Random_Failed,
	Out_Of_Memory,
	Invalid_UTF8,
	Invalid_Whitespace,
	Invalid_Index,
	Input_Too_Long,
}

SEED_BYTES :: 64
WORDLIST_WORDS :: 2048
MAX_WORDS :: 24
WORD_BITS :: 11
MIN_ENTROPY_BYTES :: 16
MAX_ENTROPY_BYTES :: 32
PBKDF2_ROUNDS :: u32(2048)

@(private)
WORDLIST := #load("english.txt", string)

// word_at returns the word at index without bounds checks; callers keep
// 0 <= index < WORDLIST_WORDS.
@(private, require_results)
word_at :: proc(index: int) -> string {
	lo := int(WORD_OFFSETS[index])
	hi := int(WORD_OFFSETS[index + 1]) - 1
	return WORDLIST[lo:hi]
}

@(private, require_results)
is_ascii :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] >= 0x80 {
			return false
		}
	}
	return true
}

// nfkd_fast_path normalises UTF-8 text to NFKD, returning the input unchanged
// (owned=false) for ASCII and an allocator-owned copy otherwise.
@(private, require_results)
nfkd_fast_path :: proc(
	s: string,
	allocator := context.allocator,
) -> (normalized: string, owned: bool, err: Error) {
	if is_ascii(s) {
		return s, false, .None
	}
	out, nerr := unicode_norm.nfkd(s, allocator)
	switch nerr {
	case .None:
		return out, true, .None
	case .Out_Of_Memory:
		return "", false, .Out_Of_Memory
	case .Invalid_UTF8, .Invalid_State:
		return "", false, .Invalid_UTF8
	}
	return "", false, .Invalid_UTF8
}

// wipe_free_owned_string wipes and frees a string allocated by nfkd_fast_path.
@(private)
wipe_free_owned_string :: proc(s: string, owned: bool, allocator: runtime.Allocator) {
	if !owned || len(s) == 0 {
		return
	}
	buf := transmute([]u8)s
	mem.zero_explicit(raw_data(buf), len(buf))
	delete(buf, allocator)
}

@(private, require_results)
is_ascii_whitespace :: proc(b: u8) -> bool {
	switch b {
	case ' ', '\t', '\n', '\v', '\f', '\r':
		return true
	case:
		return false
	}
}

@(private, require_results)
entropy_len_for_count :: proc(count: Word_Count) -> (int, Error) {
	switch count {
	case .W12:
		return 16, .None
	case .W15:
		return 20, .None
	case .W18:
		return 24, .None
	case .W21:
		return 28, .None
	case .W24:
		return 32, .None
	}
	return 0, .Invalid_Word_Count
}

@(private, require_results)
entropy_len_for_words :: proc(words: int) -> (int, Error) {
	switch words {
	case 12:
		return 16, .None
	case 15:
		return 20, .None
	case 18:
		return 24, .None
	case 21:
		return 28, .None
	case 24:
		return 32, .None
	case:
		return 0, .Invalid_Word_Count
	}
}

@(private, require_results)
bits_for_entropy_len :: proc(entropy_len: int) -> (int, Error) {
	switch entropy_len {
	case 16, 20, 24, 28, 32:
		return entropy_len * 8, .None
	case:
		return 0, .Invalid_Entropy_Length
	}
}

// word_index binary-searches the embedded English wordlist and returns the
// word's index in [0, 2048). An absent word yields Unknown_Word.
@(require_results)
word_index :: proc(word: string) -> (int, Error) {
	lo := 0
	hi := WORDLIST_WORDS - 1
	for lo <= hi {
		mid := lo + (hi - lo) / 2
		cmp := strings.compare(word_at(mid), word)
		if cmp == 0 {
			return mid, .None
		}
		if cmp < 0 {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return 0, .Unknown_Word
}

// index_word returns the English word at index in [0, 2048). Out-of-range
// indices yield Invalid_Index. The returned string borrows the embedded list.
@(require_results)
index_word :: proc(index: int) -> (string, Error) {
	if index < 0 || index >= WORDLIST_WORDS {
		return "", .Invalid_Index
	}
	return word_at(index), .None
}

// parse_indices accepts exactly single-space-separated lowercase English
// words with no leading, trailing, repeated, or non-space whitespace, and
// requires a valid word count. It assumes valid UTF-8 input already
// NFKD-normalised and does not check the checksum.
@(private, require_results)
parse_indices :: proc(mnemonic: string) -> (indices: [MAX_WORDS]u16, count: int, err: Error) {
	if len(mnemonic) == 0 {
		err = .Invalid_Word_Count
		return
	}

	pos := 0
	for pos < len(mnemonic) {
		if mnemonic[pos] == ' ' {
			err = .Invalid_Whitespace
			return
		}
		start := pos
		for pos < len(mnemonic) && mnemonic[pos] != ' ' {
			b := mnemonic[pos]
			if is_ascii_whitespace(b) {
				err = .Invalid_Whitespace
				return
			}
			pos += 1
		}
		if count >= MAX_WORDS {
			err = .Invalid_Word_Count
			return
		}
		word := mnemonic[start:pos]
		idx, ierr := word_index(word)
		if ierr != .None {
			err = ierr
			return
		}
		indices[count] = u16(idx)
		count += 1

		if pos < len(mnemonic) {
			pos += 1
			if pos == len(mnemonic) {
				err = .Invalid_Whitespace
				return
			}
		}
	}

	if _, werr := entropy_len_for_words(count); werr != .None {
		err = werr
		return
	}
	return indices, count, .None
}

// decode_indices extracts the entropy bytes from word indices and verifies
// the embedded checksum. The returned 32-byte buffer is only valid up to the
// entropy length for len(indices).
@(private, require_results)
decode_indices :: proc(indices: []u16) -> (entropy: [MAX_ENTROPY_BYTES]u8, err: Error) {
	entropy_len, lerr := entropy_len_for_words(len(indices))
	if lerr != .None {
		err = lerr
		return
	}
	entropy_bits := entropy_len * 8
	checksum_bits := entropy_bits / 32
	total_bits := entropy_bits + checksum_bits
	if len(indices) * WORD_BITS != total_bits {
		err = .Invalid_Word_Count
		return
	}

	for bit_pos in 0 ..< entropy_bits {
		word_i := bit_pos / WORD_BITS
		bit_in := bit_pos % WORD_BITS
		bit := (indices[word_i] >> u16(WORD_BITS - 1 - bit_in)) & 1
		entropy[bit_pos / 8] |= u8(bit) << uint(7 - (bit_pos % 8))
	}

	digest: [32]u8
	defer mem.zero_explicit(&digest, size_of(digest))
	hash.hash_bytes_to_buffer(.SHA256, entropy[:entropy_len], digest[:])

	got: u8 = 0
	for i in 0 ..< checksum_bits {
		bit_pos := entropy_bits + i
		word_i := bit_pos / WORD_BITS
		bit_in := bit_pos % WORD_BITS
		bit := (indices[word_i] >> u16(WORD_BITS - 1 - bit_in)) & 1
		got = (got << 1) | u8(bit)
	}
	want := digest[0] >> uint(8 - checksum_bits)
	if got != want {
		mem.zero_explicit(&entropy, size_of(entropy))
		err = .Invalid_Checksum
		return
	}
	return entropy, .None
}

// validate checks the mnemonic's UTF-8 validity (normalising to NFKD),
// exact single-space separators, word count, English words, and checksum.
// ASCII input takes the allocation-free fast path.
@(require_results)
validate :: proc(mnemonic: string) -> Error {
	normalized, owned, nerr := nfkd_fast_path(mnemonic, context.allocator)
	if nerr != .None {
		return nerr
	}
	defer wipe_free_owned_string(normalized, owned, context.allocator)
	return validate_normalized(normalized)
}

@(private, require_results)
validate_normalized :: proc(mnemonic: string) -> Error {
	indices, count, perr := parse_indices(mnemonic)
	defer mem.zero_explicit(&indices, size_of(indices))
	if perr != .None {
		return perr
	}
	entropy, derr := decode_indices(indices[:count])
	defer mem.zero_explicit(&entropy, size_of(entropy))
	return derr
}

// entropy_to_mnemonic converts 16/20/24/28/32 bytes of entropy to a
// single-space-separated English mnemonic. The returned string is owned by
// the caller and released with delete(mnemonic, allocator); it is secret
// material and should be wiped before release.
@(require_results)
entropy_to_mnemonic :: proc(entropy: []u8, allocator := context.allocator) -> (string, Error) {
	entropy_bits, berr := bits_for_entropy_len(len(entropy))
	if berr != .None {
		return "", berr
	}
	checksum_bits := entropy_bits / 32
	total_bits := entropy_bits + checksum_bits
	word_count := total_bits / WORD_BITS
	if word_count * WORD_BITS != total_bits || word_count > MAX_WORDS {
		return "", .Invalid_Entropy_Length
	}

	digest: [32]u8
	defer mem.zero_explicit(&digest, size_of(digest))
	hash.hash_bytes_to_buffer(.SHA256, entropy, digest[:])

	indices: [MAX_WORDS]u16
	defer mem.zero_explicit(&indices, size_of(indices))
	for i in 0 ..< word_count {
		value: u16
		for b in 0 ..< WORD_BITS {
			bit_pos := i * WORD_BITS + b
			bit: u16
			if bit_pos < entropy_bits {
				byte_i := bit_pos / 8
				shift := 7 - (bit_pos % 8)
				bit = u16((entropy[byte_i] >> uint(shift)) & 1)
			} else {
				cs_bit := bit_pos - entropy_bits
				shift := 7 - cs_bit
				bit = u16((digest[0] >> uint(shift)) & 1)
			}
			value = (value << 1) | bit
		}
		indices[i] = value
	}

	total_len := word_count - 1
	for i in 0 ..< word_count {
		total_len += len(word_at(int(indices[i])))
	}
	out, aerr := make([]u8, total_len, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	pos := 0
	for i in 0 ..< word_count {
		if i > 0 {
			out[pos] = ' '
			pos += 1
		}
		word := word_at(int(indices[i]))
		copy(out[pos:], transmute([]u8)word)
		pos += len(word)
	}
	return string(out), .None
}

// mnemonic_to_entropy normalises the mnemonic to NFKD, validates it, and
// decodes it back to 16, 20, 24, 28, or 32 bytes of entropy. The returned
// slice is owned by the caller and released with delete(entropy, allocator).
@(require_results)
mnemonic_to_entropy :: proc(mnemonic: string, allocator := context.allocator) -> ([]u8, Error) {
	normalized, owned, nerr := nfkd_fast_path(mnemonic, allocator)
	if nerr != .None {
		return nil, nerr
	}
	defer wipe_free_owned_string(normalized, owned, allocator)
	indices, count, perr := parse_indices(normalized)
	defer mem.zero_explicit(&indices, size_of(indices))
	if perr != .None {
		return nil, perr
	}
	entropy, derr := decode_indices(indices[:count])
	defer mem.zero_explicit(&entropy, size_of(entropy))
	if derr != .None {
		return nil, derr
	}
	entropy_len, lerr := entropy_len_for_words(count)
	if lerr != .None {
		return nil, lerr
	}
	out, aerr := make([]u8, entropy_len, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(out, entropy[:entropy_len])
	return out, .None
}

// generate draws fresh cryptographic entropy from core:crypto and returns an
// English mnemonic of the requested length. The returned string is owned by
// the caller and released with delete(mnemonic, allocator).
@(require_results)
generate :: proc(count: Word_Count, allocator := context.allocator) -> (string, Error) {
	entropy_len, cerr := entropy_len_for_count(count)
	if cerr != .None {
		return "", cerr
	}
	entropy: [MAX_ENTROPY_BYTES]u8
	defer mem.zero_explicit(&entropy, size_of(entropy))
	when crypto.HAS_RAND_BYTES {
		crypto.rand_bytes(entropy[:entropy_len])
	} else {
		return "", .Random_Failed
	}
	return entropy_to_mnemonic(entropy[:entropy_len], allocator)
}
