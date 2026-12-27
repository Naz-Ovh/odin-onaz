package ws_codec

// decode_whole and the codec fed in pieces must give the same event, bytes and error.

import "core:math/rand"
import "core:testing"

// Outcome is what one frame led to.
@(private = "file")
Outcome :: struct {
	err:  Error,
	kind: int, // 0 none, 1 text, 2 binary, 3 ping, 4 pong, 5 close
	code: u16,
	data: [320]u8,
	len:  int,
}

@(private = "file")
outcome :: proc(ev: Event, err: Error) -> (o: Outcome) {
	o.err = err
	data: []u8
	switch e in ev {
	case Message:
		o.kind = e.kind == .Text ? 1 : 2
		data = e.data
	case Ping:
		o.kind, data = 3, e.data
	case Pong:
		o.kind, data = 4, e.data
	case Close:
		o.kind, o.code, data = 5, e.code, e.reason
	}
	o.len = copy(o.data[:], data)
	return o
}

// plain feeds frame to a fresh codec in two pieces, cut at split (at least one byte), and
// returns the first event or error.
@(private = "file")
plain :: proc(frame: []u8, split, max_message: int) -> Outcome {
	c: Codec
	defer codec_destroy(&c)
	if codec_init(&c, .Server, {max_message = max_message}) != .None {
		return {err = .Invalid_Argument}
	}
	work := make([]u8, len(frame))
	defer delete(work)
	copy(work, frame)
	cut := clamp(split, 1, len(work))
	for part in ([2][]u8{work[:cut], work[cut:]}) {
		rest := part
		for len(rest) > 0 {
			consumed, ev, err := feed(&c, rest)
			if ev != nil || (err != .None && err != .Need_More) {
				return outcome(ev, err == .Need_More ? .None : err)
			}
			if consumed == 0 {
				break
			}
			rest = rest[consumed:]
		}
	}
	return {err = .Need_More}
}

@(private = "file")
random_frame :: proc(out: []u8, payload_len: int) -> []u8 {
	ops := [?]u8{0x1, 0x2, 0x8, 0x9, 0xa, 0x0, 0x3, 0xb}
	b0 := u8(0x80) | ops[rand.int_max(5)]
	if rand.int_max(8) == 0 {
		b0 = u8(rand.uint32())
	}
	masked := rand.int_max(10) != 0
	n := 2
	out[0] = b0
	switch {
	case payload_len <= 125:
		out[1] = u8(payload_len)
	case:
		out[1] = 126
		out[2], out[3] = u8(payload_len >> 8), u8(payload_len)
		n = 4
	}
	key: [4]u8
	if masked {
		out[1] |= 0x80
		for &k, i in key {
			k = u8(rand.uint32())
			out[n + i] = k
		}
		n += 4
	}
	words := "ab\u00e9\u4e16\U0001F600 "
	damage := rand.int_max(4) == 0
	for i in 0 ..< payload_len {
		b := words[i % len(words)]
		if damage && rand.int_max(40) == 0 {
			b = u8(rand.uint32())
		}
		// Keep close codes mostly valid.
		if b0 & 0x0f == 0x8 && i < 2 && rand.int_max(4) != 0 {
			b = i == 0 ? 0x03 : 0xe8
		}
		out[n + i] = masked ? b ~ key[i % 4] : b
	}
	return out[:n + payload_len]
}

@(test)
test_decode_whole_matches_the_codec :: proc(t: ^testing.T) {
	backing: [64 + 320]u8
	source: [320]u8
	for length in 0 ..= 300 {
		for offset in 0 ..< 64 {
			max_message := rand.int_max(4) == 0 ? 100 : 1000
			made := random_frame(source[:], length)
			frame := backing[offset:offset + len(made)]
			copy(frame, made)
			consumed, ev, err := decode_whole(frame, max_message)
			if consumed == 0 {
				// Left to the codec, which decides alone.
				continue
			}
			testing.expect_value(t, consumed, len(made))
			fast := outcome(ev, err)
			// Cut inside the frame, so the codec takes its general path.
			slow := plain(made, 1 + rand.int_max(len(made) - 1), max_message)
			if !testing.expectf(t, fast == slow, "length %d offset %d: %x", length, offset, made) {
				return
			}
		}
	}
}

@(test)
test_decode_whole_takes_every_good_frame :: proc(t: ^testing.T) {
	source: [320]u8
	for length in 0 ..= 300 {
		for op in ([?]Opcode{.Text, .Binary}) {
			payload: [300]u8
			for i in 0 ..< length {
				payload[i] = 'x'
			}
			n, err := encode_frame_ex(source[:], op, payload[:length], true, false, {1, 2, 3, 4}, true)
			testing.expect_value(t, err, Error.None)
			for cut in 0 ..< n {
				part: [320]u8
				copy(part[:], source[:cut])
				consumed, _, _ := decode_whole(part[:cut], 1000)
				testing.expect_value(t, consumed, 0)
			}
			consumed, ev, werr := decode_whole(source[:n], 1000)
			testing.expect_value(t, consumed, n)
			testing.expect_value(t, werr, Error.None)
			_, is_message := ev.(Message)
			testing.expect(t, is_message, "no message")
		}
	}
}

@(test)
test_every_split_of_a_frame_gives_the_same_message :: proc(t: ^testing.T) {
	source: [320]u8
	for _ in 0 ..< 200 {
		made := random_frame(source[:], rand.int_max(301))
		whole := plain(made, len(made), 1000)
		for split in 1 ..< len(made) {
			part := plain(made, split, 1000)
			if !testing.expectf(t, part == whole, "split %d: %x", split, made) {
				return
			}
		}
	}
}
