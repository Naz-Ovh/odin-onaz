// Unicode normalisation example: normalise with the high-level nfkd call,
// then reproduce the same bytes through decompose_rune, combining_class,
// compose_pair and the streaming Normalizer.
package main

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "onaz:text/unicode_norm"

main :: proc() {
	input := "Caf\u00E9 \uFB01 \uD55C"
	allocator := context.allocator

	// High-level: one call normalises the whole string to NFKD.
	high, err := unicode_norm.nfkd(input, allocator)
	if err != .None {
		fmt.eprintln("nfkd failed:", err)
		return
	}
	defer delete(high, allocator)

	// Low-level: decompose each rune into a caller buffer and append it.
	low_builder: strings.Builder
	strings.builder_init(&low_builder, allocator)
	defer strings.builder_destroy(&low_builder)
	buf: [unicode_norm.MAX_DECOMPOSITION_RUNES]rune
	rest := input
	for len(rest) > 0 {
		r, width := utf8.decode_rune_in_string(rest)
		if width <= 0 || (r == utf8.RUNE_ERROR && width == 1) {
			fmt.eprintln("invalid UTF-8")
			return
		}
		rest = rest[width:]
		count := unicode_norm.decompose_rune(r, true, buf[:])
		for i in 0 ..< count {
			strings.write_rune(&low_builder, buf[i])
		}
	}
	low := strings.to_string(low_builder)

	// Composition pair and combining class building blocks.
	composed, ok := unicode_norm.compose_pair('e', '\u0301')
	fmt.println("decomposed input:", high)
	fmt.println("combining class of U+0301:", unicode_norm.combining_class('\u0301'))
	fmt.println("compose_pair(e, U+0301) ok:", ok, "rune:", composed)

	// Streaming Normalizer over a strings.Builder.
	stream_builder: strings.Builder
	strings.builder_init(&stream_builder, allocator)
	defer strings.builder_destroy(&stream_builder)
	n: unicode_norm.Normalizer
	if nerr := unicode_norm.normalizer_init(&n, &stream_builder, .NFKD, allocator); nerr != .None {
		fmt.eprintln("normalizer_init failed:", nerr)
		return
	}
	defer unicode_norm.normalizer_destroy(&n)
	if werr := unicode_norm.normalizer_write_string(&n, input); werr != .None {
		fmt.eprintln("normalizer_write_string failed:", werr)
		return
	}
	if ferr := unicode_norm.normalizer_finish(&n); ferr != .None {
		fmt.eprintln("normalizer_finish failed:", ferr)
		return
	}
	streamed := strings.to_string(stream_builder)
	fmt.println("low-level matches high-level:", low == high)
	fmt.println("streamed matches high-level:", streamed == high)
	fmt.println("is_nfkd(high):", unicode_norm.is_nfkd(high))
}
