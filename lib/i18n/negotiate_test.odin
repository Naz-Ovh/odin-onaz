// Tests for prepared language sets, tag lookup and Accept-Language negotiation.
package onaz_i18n

import "core:testing"

@(test)
test_language_set_init_errors_and_copies :: proc(t: ^testing.T) {
	err: Language_Set_Error = language_set_init(nil, {"en"})
	testing.expect_value(t, err, Language_Set_Error.Invalid_Set)

	set: Language_Set
	testing.expect_value(t, language_set_init(&set, nil), Language_Set_Error.Empty)
	testing.expect_value(t, language_set_init(&set, {""}), Language_Set_Error.Empty)
	testing.expect_value(t, language_set_init(&set, {"en", ""}), Language_Set_Error.Empty)
	testing.expect_value(t, language_set_init(&set, {"en", "en"}), Language_Set_Error.Duplicate)
	testing.expect_value(t, language_set_init(&set, {"pt-BR", "PT_br"}), Language_Set_Error.Duplicate)
	testing.expect_value(t, language_set_init(&set, {"en!"}), Language_Set_Error.Invalid_Tag)
	testing.expect_value(t, language_set_init(&set, {"en US"}), Language_Set_Error.Invalid_Tag)
	testing.expect_value(t, language_set_init(&set, {"en.US"}), Language_Set_Error.Invalid_Tag)
	testing.expect_value(t, language_set_init(&set, {"abcdefghijklmnopqrstuvwxyzabcdefghij"}), Language_Set_Error.Invalid_Tag)
	testing.expect_value(t, language_set_init(&set, {"abcdefghijklmnopqrstuvwxyzabcdefghi"}), Language_Set_Error.None)
	language_set_destroy(&set)
	language_set_destroy(&set)
	_, ok := language_find(&set, "en")
	testing.expect(t, !ok, "destroyed set finds nothing")

	text: [8]u8 = {'E', 'N', '_', 'u', 's', ' ', ' ', ' '}
	testing.expect_value(t, language_set_init(&set, {string(text[:5])}), Language_Set_Error.None)
	text[0] = 'x'
	text[1] = 'x'
	text[2] = 'x'
	idx, found := language_find(&set, "en-US")
	testing.expect(t, found && idx == 0, "init copied the tag")
	language_set_destroy(&set)
}

@(test)
test_language_find_matching_rules :: proc(t: ^testing.T) {
	set: Language_Set
	testing.expect_value(t, language_set_init(&set, {"pt-BR", "pt", "en"}), Language_Set_Error.None)
	defer language_set_destroy(&set)

	idx, ok := language_find(&set, "pt")
	testing.expect(t, ok && idx == 1, "exact tag wins over main language")
	idx, ok = language_find(&set, "PT_br")
	testing.expect(t, ok && idx == 0, "case and '_' are equal")
	idx, ok = language_find(&set, "pt-PT")
	testing.expect(t, ok && idx == 0, "main language finds the first supported tag")
	idx, ok = language_find(&set, "fr")
	testing.expect(t, !ok && idx == 0, "unknown tag misses")
	_, ok = language_find(&set, "")
	testing.expect(t, !ok, "empty tag misses")
	_, ok = language_find(&set, "en!")
	testing.expect(t, !ok, "broken tag misses")
	_, ok = language_find(&set, "*")
	testing.expect(t, !ok, "star is not a find tag")

	only_main: Language_Set
	testing.expect_value(t, language_set_init(&only_main, {"en", "pt"}), Language_Set_Error.None)
	defer language_set_destroy(&only_main)
	idx, ok = language_find(&only_main, "pt-BR")
	testing.expect(t, ok && idx == 1, "region tag finds the main language")
	idx, ok = language_find(&only_main, "EN-us")
	testing.expect(t, ok && idx == 0, "region tag finds en")

	empty: Language_Set
	_, ok = language_find(&empty, "en")
	testing.expect(t, !ok, "zero set misses")
	_, ok = language_negotiate(&empty, "en")
	testing.expect(t, !ok, "zero set negotiates nothing")
}

@(test)
test_language_negotiate_quality_and_wildcard :: proc(t: ^testing.T) {
	set: Language_Set
	testing.expect_value(t, language_set_init(&set, {"en", "de", "fr"}), Language_Set_Error.None)
	defer language_set_destroy(&set)

	idx, ok := language_negotiate(&set, "de-CH,de;q=0.9,en;q=0.8,*;q=0.5")
	testing.expect(t, ok && idx == 1, "de-CH finds de")
	idx, ok = language_negotiate(&set, "fr;q=0.5, de;q=0.5")
	testing.expect(t, ok && idx == 2, "tie goes to the first entry")
	idx, ok = language_negotiate(&set, "de;q=0.5, fr;q=0.5")
	testing.expect(t, ok && idx == 1, "tie goes to de")
	idx, ok = language_negotiate(&set, "de;q=0.9,fr;q=0.99")
	testing.expect(t, ok && idx == 2, "higher quality wins")
	idx, ok = language_negotiate(&set, "de;q=1.000")
	testing.expect(t, ok && idx == 1, "q=1.000 is one")
	idx, ok = language_negotiate(&set, "de; q = 0.5")
	testing.expect(t, ok && idx == 1, "spaces around q")
	idx, ok = language_negotiate(&set, "DE_CH;Q=0.7")
	testing.expect(t, ok && idx == 1, "case and '_' in accept")
	idx, ok = language_negotiate(&set, "en-US")
	testing.expect(t, ok && idx == 0, "main language match")
	idx, ok = language_negotiate(&set, "*")
	testing.expect(t, ok && idx == 0, "wildcard takes the fallback")
	_, ok = language_negotiate(&set, "es")
	testing.expect(t, !ok, "unknown language misses")
	_, ok = language_negotiate(&set, "")
	testing.expect(t, !ok, "empty header misses")
	_, ok = language_negotiate(&set, "de;q=1.5")
	testing.expect(t, !ok, "bad quality skips the entry")
	_, ok = language_negotiate(&set, "de;q=abc")
	testing.expect(t, !ok, "non-number quality skips the entry")
	_, ok = language_negotiate(&set, "de;q=0.1234")
	testing.expect(t, !ok, "four decimals skip the entry")

	ban: Language_Set
	testing.expect_value(t, language_set_init(&ban, {"en", "de"}), Language_Set_Error.None)
	defer language_set_destroy(&ban)
	idx, ok = language_negotiate(&ban, "en;q=0, *;q=0.5")
	testing.expect(t, ok && idx == 1, "q=0 rules en out against the wildcard")
	_, ok = language_negotiate(&ban, "en;q=0, de;q=0")
	testing.expect(t, !ok, "both languages ruled out")
	_, ok = language_negotiate(&ban, "*;q=0")
	testing.expect(t, !ok, "wildcard with q=0 fits nothing")
	idx, ok = language_negotiate(&ban, "*;q=0, de;q=0.5")
	testing.expect(t, ok && idx == 1, "a positive entry beats wildcard q=0")

	regions: Language_Set
	testing.expect_value(t, language_set_init(&regions, {"en-US", "en"}), Language_Set_Error.None)
	defer language_set_destroy(&regions)
	_, ok = language_negotiate(&regions, "en;q=0, *;q=0.5")
	testing.expect(t, !ok, "q=0 for en rules out en-US too")
	idx, ok = language_negotiate(&regions, "en-US;q=0, *;q=0.5")
	testing.expect(t, ok && idx == 1, "q=0 for en-US leaves en")
}

@(test)
test_language_negotiate_q0_rules :: proc(t: ^testing.T) {
	german: Language_Set
	testing.expect_value(t, language_set_init(&german, {"en", "de-AT", "de-CH"}), Language_Set_Error.None)
	defer language_set_destroy(&german)
	idx, ok := language_negotiate(&german, "de;q=0, *")
	testing.expect(t, ok && idx == 0, "main-language q=0 bans both German variants")
	reversed: Language_Set
	testing.expect_value(t, language_set_init(&reversed, {"de-AT", "de-CH", "en"}), Language_Set_Error.None)
	defer language_set_destroy(&reversed)
	idx, ok = language_negotiate(&reversed, "de;q=0, *")
	testing.expect(t, ok && idx == 2, "de-CH is banned when de is q=0")

	shorter: Language_Set
	testing.expect_value(t, language_set_init(&shorter, {"de", "de-CH"}), Language_Set_Error.None)
	defer language_set_destroy(&shorter)
	idx, ok = language_negotiate(&shorter, "de;q=0, de-CH")
	testing.expect(t, ok && idx == 1, "exact positive de-CH beats shorter de;q=0")

	variant: Language_Set
	testing.expect_value(t, language_set_init(&variant, {"en", "pt"}), Language_Set_Error.None)
	defer language_set_destroy(&variant)
	idx, ok = language_negotiate(&variant, "pt-BR;q=0, pt")
	testing.expect(t, ok && idx == 1, "pt-BR;q=0 does not ban pt")
}

@(test)
test_language_negotiate_entry_limit_and_hostile_input :: proc(t: ^testing.T) {
	set: Language_Set
	testing.expect_value(t, language_set_init(&set, {"en"}), Language_Set_Error.None)
	defer language_set_destroy(&set)

	prefix: [256]u8
	used := 0
	for _ in 0 ..< 31 {
		copy(prefix[used:], transmute([]u8)string("xx,"))
		used += 3
	}
	copy(prefix[used:], transmute([]u8)string("en"))
	used += 2
	_, ok := language_negotiate(&set, string(prefix[:used]))
	testing.expect(t, ok, "32nd entry en is read")
	copy(prefix[used:], transmute([]u8)string(",de"))
	used += 3
	_, ok = language_negotiate(&set, string(prefix[:used]))
	testing.expect(t, ok, "the 32nd entry is still en")

	// The 33rd entry is ignored.
	used = 0
	for _ in 0 ..< 32 {
		copy(prefix[used:], transmute([]u8)string("xx,"))
		used += 3
	}
	copy(prefix[used:], transmute([]u8)string("en"))
	used += 2
	_, ok = language_negotiate(&set, string(prefix[:used]))
	testing.expect(t, !ok, "33rd entry is ignored")

	junk: [512]u8
	for i in 0 ..< len(junk) {
		junk[i] = u8((i * 37 + 11) & 0xff)
	}
	for i in 0 ..< 40 {
		slice := junk[: i * 12 + 1]
		_, _ = language_negotiate(&set, string(slice))
		_, _ = language_find(&set, string(slice))
	}
}

// Reference implementation: plain loops and separate helpers.
@(private)
Ref_Entry :: struct {
	tag: string,
	q:   int,
}

@(private)
ref_is_tag_byte :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') || c == '-' || c == '_'
}

@(private)
ref_tag_valid :: proc(tag: string) -> bool {
	if len(tag) < 1 || len(tag) > 35 {
		return false
	}
	for c in transmute([]u8)tag {
		if !ref_is_tag_byte(c) {
			return false
		}
	}
	return true
}

@(private)
ref_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

@(private)
ref_norm_eq :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := ref_lower(a[i])
		cb := ref_lower(b[i])
		if ca == '_' {
			ca = '-'
		}
		if cb == '_' {
			cb = '-'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@(private)
ref_primary_len :: proc(tag: string) -> int {
	for i in 0 ..< len(tag) {
		if tag[i] == '-' || tag[i] == '_' {
			return i
		}
	}
	return len(tag)
}

@(private)
ref_trim :: proc(s: string) -> string {
	a := 0
	b := len(s)
	for a < b && (s[a] == ' ' || s[a] == '\t') {
		a += 1
	}
	for b > a && (s[b - 1] == ' ' || s[b - 1] == '\t') {
		b -= 1
	}
	return s[a:b]
}

@(private)
ref_q :: proc(s: string) -> (int, bool) {
	if len(s) == 0 || (s[0] != '0' && s[0] != '1') {
		return 0, false
	}
	if len(s) == 1 {
		return int(s[0] - '0') * 1000, true
	}
	if s[1] != '.' || len(s) < 3 || len(s) > 5 {
		return 0, false
	}
	value := int(s[0] - '0') * 1000
	scale := 100
	for c in transmute([]u8)s[2:] {
		if c < '0' || c > '9' {
			return 0, false
		}
		if s[0] == '1' && c != '0' {
			return 0, false
		}
		value += int(c - '0') * scale
		scale /= 10
	}
	return value, true
}

@(private)
ref_parse_entry :: proc(token: string) -> (entry: Ref_Entry, ok: bool) {
	text := ref_trim(token)
	if len(text) == 0 {
		return {}, false
	}
	tag_text := text
	rest := ""
	for i in 0 ..< len(text) {
		if text[i] == ';' {
			tag_text = text[:i]
			rest = text[i + 1:]
			break
		}
	}
	tag := ref_trim(tag_text)
	if tag != "*" && !ref_tag_valid(tag) {
		return {}, false
	}
	q := 1000
	got := false
	start := 0
	for start <= len(rest) {
		end := start
		for end < len(rest) && rest[end] != ';' {
			end += 1
		}
		param := ref_trim(rest[start:end])
		if len(param) > 0 {
			eq := -1
			for i in 0 ..< len(param) {
				if param[i] == '=' {
					eq = i
					break
				}
			}
			if eq >= 0 {
				name := ref_trim(param[:eq])
				if len(name) == 1 && (name[0] == 'q' || name[0] == 'Q') && !got {
					value, vok := ref_q(ref_trim(param[eq + 1:]))
					if !vok {
						return {}, false
					}
					q = value
					got = true
				}
			}
		}
		if end >= len(rest) {
			break
		}
		start = end + 1
	}
	return Ref_Entry{tag = tag, q = q}, true
}

@(private)
ref_named_positive :: proc(entries: []Ref_Entry, tag: string) -> bool {
	for e in entries {
		if e.q > 0 && e.tag != "*" && ref_norm_eq(e.tag, tag) {
			return true
		}
	}
	return false
}

@(private)
ref_banned :: proc(supported: []string, entries: []Ref_Entry, idx: int) -> bool {
	candidate := supported[idx]
	for e in entries {
		if e.q != 0 || e.tag == "*" {
			continue
		}
		if ref_norm_eq(e.tag, candidate) {
			return true
		}
		plen := ref_primary_len(e.tag)
		if plen > 0 && plen == len(e.tag) &&
		   ref_primary_len(candidate) == plen &&
		   ref_norm_eq(e.tag[:plen], candidate[:plen]) &&
		   !ref_named_positive(entries, candidate) {
			return true
		}
	}
	return false
}

@(private)
ref_match :: proc(supported: []string, entries: []Ref_Entry, tag: string) -> int {
	if tag == "*" {
		for _, i in supported {
			if !ref_banned(supported, entries, i) {
				return i
			}
		}
		return -1
	}
	for s, i in supported {
		if ref_norm_eq(tag, s) && !ref_banned(supported, entries, i) {
			return i
		}
	}
	plen := ref_primary_len(tag)
	if plen > 0 {
		for s, i in supported {
			if ref_primary_len(s) == plen && ref_norm_eq(tag[:plen], s[:plen]) &&
			   !ref_banned(supported, entries, i) {
				return i
			}
		}
	}
	return -1
}

@(private)
ref_negotiate :: proc(supported: []string, accept: string) -> (int, bool) {
	if len(supported) == 0 || len(accept) == 0 {
		return 0, false
	}
	entries: [32]Ref_Entry
	n := 0
	pos := 0
	seen := 0
	for seen < 32 && pos <= len(accept) {
		end := pos
		for end < len(accept) && accept[end] != ',' {
			end += 1
		}
		if e, ok := ref_parse_entry(accept[pos:end]); ok {
			entries[n] = e
			n += 1
		}
		seen += 1
		if end >= len(accept) {
			break
		}
		pos = end + 1
	}
	best_q := -1
	best_idx := 0
	found := false
	for i in 0 ..< n {
		e := entries[i]
		if e.q <= 0 {
			continue
		}
		m := ref_match(supported, entries[:n], e.tag)
		if m >= 0 && e.q > best_q {
			best_q = e.q
			best_idx = m
			found = true
		}
	}
	if !found {
		return 0, false
	}
	return best_idx, true
}

@(private)
Neg_Rng :: struct {
	state: u64,
}

@(private)
neg_next :: proc(r: ^Neg_Rng) -> u64 {
	r.state ~= r.state >> 12
	r.state ~= r.state << 25
	r.state ~= r.state >> 27
	return r.state * 0x2545_F491_4F6C_DD1D
}

@(private)
neg_below :: proc(r: ^Neg_Rng, n: int) -> int {
	return int(neg_next(r) % u64(n))
}

@(private)
neg_put :: proc(buf: []u8, used: ^int, s: string) {
	if len(s) > len(buf) - used^ {
		return
	}
	copy(buf[used^:], transmute([]u8)s)
	used^ += len(s)
}

@(private)
neg_put_byte :: proc(buf: []u8, used: ^int, b: u8) {
	if used^ < len(buf) {
		buf[used^] = b
		used^ += 1
	}
}

@(private)
NEG_TAGS := [?]string{"en", "en-US", "de", "de-CH", "pt", "pt-BR", "fr", "zh-Hant"}

@(private)
NEG_QS := [?]string{
	"0", "0.0", "0.000", "0.5", "0.50", "0.9", "0.333", "1", "1.000",
	" 0.8", "1.5", "0.", "abc", "0.1234", ".5", "00.5", "0.85", "",
}

@(private)
neg_variant :: proc(r: ^Neg_Rng, dst: []u8, tag: string) -> string {
	for i in 0 ..< len(tag) {
		c := tag[i]
		if c == '-' && neg_below(r, 2) == 0 {
			c = '_'
		} else if c >= 'a' && c <= 'z' && neg_below(r, 2) == 0 {
			c = c - 32
		}
		dst[i] = c
	}
	return string(dst[:len(tag)])
}

@(private)
neg_random_tag :: proc(r: ^Neg_Rng, dst: []u8, junk: bool) -> string {
	alphabet := "abcABC019-_"
	n := 1 + neg_below(r, 9)
	if neg_below(r, 12) == 0 {
		n = 0
	}
	for i in 0 ..< n {
		if junk && neg_below(r, 3) == 0 {
			bad := [7]u8{'!', '/', '.', '*', ' ', '\t', 0x80}
			dst[i] = bad[neg_below(r, len(bad))]
		} else {
			dst[i] = alphabet[neg_below(r, len(alphabet))]
		}
	}
	return string(dst[:n])
}

@(test)
test_language_negotiate_random_matches_reference :: proc(t: ^testing.T) {
	rng := Neg_Rng{state = 0x51A7_9E37_79B9_7F4A}
	failures := 0
	for iter in 0 ..< 20_000 {
		tag_bufs: [5][40]u8
		supported: [5]string
		count := 1 + neg_below(&rng, 5)
		used: [8]bool
		for i in 0 ..< count {
			for {
				k := neg_below(&rng, len(NEG_TAGS))
				if !used[k] {
					used[k] = true
					supported[i] = neg_variant(&rng, tag_bufs[i][:], NEG_TAGS[k])
					break
				}
			}
		}
		accept_buf: [2048]u8
		alen := 0
		mode := neg_below(&rng, 100)
		if mode < 8 {
			n := neg_below(&rng, 300)
			for _ in 0 ..< n {
				neg_put_byte(accept_buf[:], &alen, u8(neg_below(&rng, 256)))
			}
		} else {
			entry_count := neg_below(&rng, 8)
			if mode < 14 {
				entry_count = 28 + neg_below(&rng, 20)
			}
			for ei in 0 ..< entry_count {
				if ei > 0 {
					neg_put_byte(accept_buf[:], &alen, ',')
				}
				if neg_below(&rng, 100) < 15 {
					neg_put(accept_buf[:], &alen, " ")
				}
				kind := neg_below(&rng, 100)
				tmp: [40]u8
				switch {
				case kind < 15:
					neg_put(accept_buf[:], &alen, "*")
				case kind < 65:
					tag := neg_variant(&rng, tmp[:], NEG_TAGS[neg_below(&rng, len(NEG_TAGS))])
					neg_put(accept_buf[:], &alen, tag)
				case kind < 85:
					tag := neg_random_tag(&rng, tmp[:], false)
					neg_put(accept_buf[:], &alen, tag)
				case:
					tag := neg_random_tag(&rng, tmp[:], true)
					neg_put(accept_buf[:], &alen, tag)
				}
				params := neg_below(&rng, 3)
				for _ in 0 ..< params {
					switch neg_below(&rng, 12) {
					case 0, 1, 2, 3, 4:
						neg_put(accept_buf[:], &alen, ";q=")
						neg_put(accept_buf[:], &alen, NEG_QS[neg_below(&rng, len(NEG_QS))])
					case 5:
						neg_put(accept_buf[:], &alen, "; Q = ")
						neg_put(accept_buf[:], &alen, NEG_QS[neg_below(&rng, len(NEG_QS))])
					case 6:
						neg_put(accept_buf[:], &alen, ";level=1")
					case 7:
						neg_put(accept_buf[:], &alen, ";;")
					case 8:
						neg_put(accept_buf[:], &alen, ";q")
					case 9:
						neg_put(accept_buf[:], &alen, ";q=")
					case 10:
						neg_put(accept_buf[:], &alen, " ; q=0")
					case:
						neg_put(accept_buf[:], &alen, ";other=0.5")
					}
				}
				if neg_below(&rng, 100) < 15 {
					neg_put_byte(accept_buf[:], &alen, '\t')
				}
			}
			if neg_below(&rng, 100) < 10 {
				neg_put_byte(accept_buf[:], &alen, ',')
			}
		}
		accept := string(accept_buf[:alen])

		set: Language_Set
		ierr := language_set_init(&set, supported[:count])
		if ierr != .None {
			testing.expectf(t, false, "iter %d init error %v", iter, ierr)
			failures += 1
			break
		}
		got_idx, got_ok := language_negotiate(&set, accept)
		want_idx, want_ok := ref_negotiate(supported[:count], accept)
		language_set_destroy(&set)
		if got_idx != want_idx || got_ok != want_ok {
			testing.expectf(
				t,
				false,
				"iter %d accept %q supported %q: got %d/%v want %d/%v",
				iter,
				accept,
				supported[:count],
				got_idx,
				got_ok,
				want_idx,
				want_ok,
			)
			failures += 1
			break
		}
	}
	testing.expect_value(t, failures, 0)
}
