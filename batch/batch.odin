package batch

// IDM's Batch download dialog (dialog 280, CBatchDownloadDlg): an address
// such as http://site/img*.jpg, where every * is replaced by a number
// (001 ... 100) or a letter (a ... z). Pure port of crates/fdm-batch
// pattern.rs: pure Odin, no I/O, no foreign code. Strings returned by
// normalize, name_pattern, batch_url, items and preview are owned and
// freed with free_string (single strings) or destroy_items /
// destroy_preview. check is allocation-free: it validates the trimmed
// address in place, treating * as the stand-in digit 0 the way the Rust
// Url::parse call did.

import "core:mem"
import "core:strings"
import "core:unicode/utf8"

// IDM's longest address (0x27fe characters); longer ones are refused.
MAX_ADDRESS :: 0x27fe

// IDM's range check: |to - from| > 1001 is refused. Its message says
// 1000 files; the check lets 1002 through, kept as IDM has it.
MAX_SPAN :: 1001

// Why OK is refused (IDM's message boxes, titled "Batch download").
// Invalid_Range and Out_Of_Memory are Odin-side additions: Rust had no
// invalid letter values (char cannot hold one) and no allocator errors.
Batch_Error :: enum {
	None,
	Invalid_Url,
	No_Asterisk,
	Too_Many,
	Invalid_Range,
	Out_Of_Memory,
}

// What replaces the asterisk.
Numbers :: struct {
	from:  i64,
	to:    i64,
	width: int, // zero-padding digits, at least 1 (IDM's Wildcard size)
}

Letters :: struct {
	from: rune,
	to:   rune,
}

Range :: union {
	Numbers,
	Letters,
}

// The dialog's address (borrowed) and range. The zero Range (nil union)
// behaves as Numbers{0, 0, 0}: one value, "0".
Batch :: struct {
	address: string,
	range:   Range,
}

// One file of the batch: the value that replaced * and its address.
// Both strings are owned by the slice items returns.
Item :: struct {
	token: string,
	url:   string,
}

// The dialog's "First file", "Second file" and "Last file" lines.
// All three strings are owned.
Preview :: struct {
	first:  string,
	second: string,
	last:   string,
}

// normalize trims the address and, like IDM, puts http:// in front of one
// longer than 7 characters that has no :/ (www.site.com/a*.jpg).
// The result is an owned string.
normalize :: proc(address: string, allocator := context.allocator) -> (string, Batch_Error) {
	trimmed := strings.trim_space(address)
	if strings.rune_count(trimmed) > 7 && !strings.contains(trimmed, ":/") {
		res, err := strings.concatenate([]string{"http://", trimmed}, allocator)
		if err != nil {
			return "", .Out_Of_Memory
		}
		return res, .None
	}
	cloned, ok := clone_string(trimmed, allocator)
	if !ok {
		return "", .Out_Of_Memory
	}
	return cloned, .None
}

// name_pattern is the file-name pattern the Download All Links window
// starts with, from the file name of the batch address: kept when it has
// *, else * goes before the first dot (a.tar.gz -> a*.tar.gz) or at the
// end. The result is an owned string.
name_pattern :: proc(name: string, allocator := context.allocator) -> (string, Batch_Error) {
	if strings.contains(name, "*") {
		cloned, ok := clone_string(name, allocator)
		if !ok {
			return "", .Out_Of_Memory
		}
		return cloned, .None
	}
	if dot := strings.index_byte(name, '.'); dot >= 0 {
		res, err := strings.concatenate([]string{name[:dot], "*", name[dot:]}, allocator)
		if err != nil {
			return "", .Out_Of_Memory
		}
		return res, .None
	}
	res, err := strings.concatenate([]string{name, "*"}, allocator)
	if err != nil {
		return "", .Out_Of_Memory
	}
	return res, .None
}

// range_span is |to - from| as a u64, for either range kind and either
// direction. For i64 extremes the difference is still exact in u64
// (modular subtraction of the bit patterns gives the true difference
// whenever the mathematical difference fits, which it always does here).
range_span :: proc(r: Range) -> u64 {
	from, to := range_bounds(r)
	return i64_span(from, to)
}

// range_count is span + 1, the number of values (and files) the range
// makes. It reports false when span + 1 would overflow u64 (only the
// full i64 range), so callers never allocate by a wrapped count.
range_count :: proc(r: Range) -> (u64, bool) {
	span := range_span(r)
	if span == max(u64) {
		return 0, false
	}
	return span + 1, true
}

// batch_url is the address IDM works with: trimmed, http:// added when
// missing. The result is an owned string.
batch_url :: proc(b: Batch, allocator := context.allocator) -> (string, Batch_Error) {
	return normalize(b.address, allocator)
}

// check runs OK's checks, in IDM's order, with no allocation: invalid
// address, then no asterisk, then too many files (either range kind:
// a letters span can otherwise expand to over a million URLs).
check :: proc(b: Batch) -> Batch_Error {
	if err := check_address(b); err != .None {
		return err
	}
	if range_span(b.range) > MAX_SPAN {
		return .Too_Many
	}
	return .None
}

// items is every file, in range order, every * of the address replaced.
// On error nothing is allocated (check runs first) and the result is nil.
// The slice and its strings are owned; free with destroy_items.
items :: proc(b: Batch, allocator := context.allocator) -> ([]Item, Batch_Error) {
	if err := check(b); err != .None {
		return nil, err
	}
	url, err := batch_url(b, allocator)
	if err != .None {
		return nil, err
	}
	from, to := range_bounds(b.range)
	steps := steps_new(from, to)
	out := make([dynamic]Item, allocator)
	for {
		token, terr, ok := steps_next_token(&steps, b.range, allocator)
		if terr != .None {
			discard_items(out, allocator)
			free_string(url, allocator)
			return nil, terr
		}
		if !ok {
			break
		}
		replaced, rok := replace_wildcard(url, token, allocator)
		if !rok {
			free_string(token, allocator)
			discard_items(out, allocator)
			free_string(url, allocator)
			return nil, .Out_Of_Memory
		}
		_, aerr := append(&out, Item{token = token, url = replaced})
		if aerr != nil {
			free_string(token, allocator)
			free_string(replaced, allocator)
			discard_items(out, allocator)
			free_string(url, allocator)
			return nil, .Out_Of_Memory
		}
	}
	free_string(url, allocator)
	return out[:], .None
}

// destroy_items frees every string in items and the slice itself. All
// allocations (strings and slice) must have been made with allocator,
// the same one passed here; valid only until this call.
destroy_items :: proc(list: []Item, allocator := context.allocator) {
	for item in list {
		free_string(item.token, allocator)
		free_string(item.url, allocator)
	}
	if len(list) > 0 {
		delete(list, allocator)
	}
}

// preview is the dialog's preview lines. It returns the first failing
// check (Invalid_Url or No_Asterisk) instead of Rust's None, so callers
// can tell why there is no preview. Like Rust it does not apply the
// TooMany limit: only the ends of the range are built, so a huge range
// still previews. The strings are owned; free with destroy_preview.
preview :: proc(b: Batch, allocator := context.allocator) -> (Preview, Batch_Error) {
	if err := check_address(b); err != .None {
		return Preview{}, err
	}
	url, uerr := batch_url(b, allocator)
	if uerr != .None {
		return Preview{}, uerr
	}
	from, to := range_bounds(b.range)
	steps := steps_new(from, to)
	first_tok, terr, has_first := steps_next_token(&steps, b.range, allocator)
	if terr != .None {
		free_string(url, allocator)
		return Preview{}, terr
	}
	if !has_first {
		free_string(url, allocator)
		return Preview{}, .Invalid_Range
	}
	second_tok, terr2, has_second := steps_next_token(&steps, b.range, allocator)
	if terr2 != .None {
		free_string(first_tok, allocator)
		free_string(url, allocator)
		return Preview{}, terr2
	}
	last_tok, terr3, has_last := steps_next_back_token(&steps, b.range, allocator)
	if terr3 != .None {
		free_string(first_tok, allocator)
		free_string(second_tok, allocator)
		free_string(url, allocator)
		return Preview{}, terr3
	}
	second_src := first_tok
	if has_second {
		second_src = second_tok
	}
	last_src := second_src
	if has_last {
		last_src = last_tok
	}
	first_url, ok1 := replace_wildcard(url, first_tok, allocator)
	if !ok1 {
		free_preview_tokens(first_tok, second_tok, last_tok, url, allocator)
		return Preview{}, .Out_Of_Memory
	}
	second_url, ok2 := replace_wildcard(url, second_src, allocator)
	if !ok2 {
		free_string(first_url, allocator)
		free_preview_tokens(first_tok, second_tok, last_tok, url, allocator)
		return Preview{}, .Out_Of_Memory
	}
	last_url, ok3 := replace_wildcard(url, last_src, allocator)
	if !ok3 {
		free_string(first_url, allocator)
		free_string(second_url, allocator)
		free_preview_tokens(first_tok, second_tok, last_tok, url, allocator)
		return Preview{}, .Out_Of_Memory
	}
	free_preview_tokens(first_tok, second_tok, last_tok, url, allocator)
	return Preview{first = first_url, second = second_url, last = last_url}, .None
}

// destroy_preview frees the three owned strings of a preview.
destroy_preview :: proc(p: Preview, allocator := context.allocator) {
	free_string(p.first, allocator)
	free_string(p.second, allocator)
	free_string(p.last, allocator)
}

// ---- shared helpers ----

range_bounds :: proc(r: Range) -> (i64, i64) {
	if n, ok := r.(Numbers); ok {
		return n.from, n.to
	}
	if l, ok := r.(Letters); ok {
		return i64(l.from), i64(l.to)
	}
	return 0, 0
}

i64_span :: proc(a, b: i64) -> u64 {
	if a >= b {
		return u64(a) - u64(b)
	}
	return u64(b) - u64(a)
}

clone_string :: proc(s: string, allocator: mem.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	cloned, err := strings.clone(s, allocator)
	return cloned, err == nil
}

// free_string releases an owned string from clone_string, normalize,
// name_pattern, batch_url, format_number, token_for_value or
// replace_wildcard. Ownership contract: s must have been allocated
// with the same allocator passed here (it is deleted as []u8), and must
// never be a literal or a borrowed view; empty strings are no-ops. The
// string stays valid until this call.
free_string :: proc(s: string, allocator := context.allocator) {
	if len(s) > 0 {
		delete(transmute([]u8)s, allocator)
	}
}

discard_items :: proc(list: [dynamic]Item, allocator: mem.Allocator) {
	if len(list) > 0 {
		destroy_items(list[:], allocator)
		return
	}
	delete(list)
}

free_preview_tokens :: proc(a, b, c, url: string, allocator: mem.Allocator) {
	free_string(a, allocator)
	free_string(b, allocator)
	free_string(c, allocator)
	free_string(url, allocator)
}

// format_number writes n in decimal, zero-padded on the left (after the
// sign) to at least width digits in total, width at least 1: Rust's
// format!("{n:0width$}"), so -5 at width 3 is "-05". On success the
// result is owned, allocated with allocator, and must be freed with
// free_string(result, allocator); on failure ("", false) nothing is
// owned. Valid until freed.
format_number :: proc(n: i64, width: int, allocator: mem.Allocator) -> (string, bool) {
	neg := n < 0
	mag: u64 = u64(n)
	if neg {
		mag = u64(-(n + 1)) + 1
	}
	digits: [20]u8
	at := len(digits)
	for {
		at -= 1
		digits[at] = '0' + u8(mag % 10)
		mag /= 10
		if mag == 0 {
			break
		}
	}
	total := len(digits) - at
	sign_len := 0
	if neg {
		sign_len = 1
		total += 1
	}
	eff_width := width
	if eff_width < 1 {
		eff_width = 1
	}
	// A token wider than the longest address can never be used; refuse
	// it instead of attempting a huge allocation (the caller reports
	// Out_Of_Memory, as for a failed make).
	if eff_width > MAX_ADDRESS {
		return "", false
	}
	if total < eff_width {
		total = eff_width
	}
	buf := make([]u8, total, allocator)
	if total > 0 && buf == nil {
		return "", false
	}
	pos := len(buf)
	for i := len(digits) - 1; i >= at; i -= 1 {
		pos -= 1
		buf[pos] = digits[i]
	}
	for i := sign_len; i < pos; i += 1 {
		buf[i] = '0'
	}
	if neg {
		buf[0] = '-'
	}
	return transmute(string)buf, true
}

valid_scalar :: proc "contextless" (n: i64) -> bool {
	if n < 0 || n > 0x10ffff {
		return false
	}
	return !(n >= 0xd800 && n <= 0xdfff)
}

// token_for_value makes the replacement token for one range value.
// Letters with an invalid code point (surrogates, past U+10FFFF) report
// Invalid_Range so the caller steps past them, as Rust's filter_map did.
token_for_value :: proc(r: Range, n: i64, allocator: mem.Allocator) -> (string, Batch_Error) {
	if num, ok := r.(Numbers); ok {
		s, sok := format_number(n, num.width, allocator)
		if !sok {
			return "", .Out_Of_Memory
		}
		return s, .None
	}
	if _, is_letters := r.(Letters); is_letters {
		if !valid_scalar(n) {
			return "", .Invalid_Range
		}
		buf, size := utf8.encode_rune(rune(n))
		cloned, err := strings.clone_from_bytes(buf[:size], allocator)
		if err != nil {
			return "", .Out_Of_Memory
		}
		return cloned, .None
	}
	s, sok := format_number(n, 0, allocator)
	if !sok {
		return "", .Out_Of_Memory
	}
	return s, .None
}

// replace_wildcard replaces every * in url with token in one allocation.
// On success the result is owned, allocated with allocator, and must
// be freed with free_string(result, allocator); on failure ("", false)
// nothing is owned. url and token are borrowed and stay valid for the
// call only.
replace_wildcard :: proc(url, token: string, allocator: mem.Allocator) -> (string, bool) {
	stars := strings.count(url, "*")
	if len(token) > 0 && stars > max(int) / len(token) {
		return "", false
	}
	total := len(url) - stars
	add := stars * len(token)
	if total > max(int) - add {
		return "", false
	}
	total += add
	buf := make([]u8, total, allocator)
	if total > 0 && buf == nil {
		return "", false
	}
	pos := 0
	for i in 0 ..< len(url) {
		if url[i] == '*' {
			copy(buf[pos:], token)
			pos += len(token)
		} else {
			buf[pos] = url[i]
			pos += 1
		}
	}
	return transmute(string)buf, true
}

// ---- the range iterator (from both ends, like Rust's Steps) ----

Steps :: struct {
	front: i64,
	back:  i64,
	down:  bool,
	done:  bool,
}

steps_new :: proc "contextless" (from, to: i64) -> Steps {
	return Steps{front = from, back = to, down = to < from, done = false}
}

// steps_toward is one step from at towards the other end; the caller
// stops when the ends meet, so it never steps past either end.
steps_toward :: proc "contextless" (s: ^Steps, at: i64, forward: bool) -> i64 {
	if forward == s.down {
		return at - 1
	}
	return at + 1
}

steps_next :: proc(s: ^Steps) -> (i64, bool) {
	if s.done {
		return 0, false
	}
	value := s.front
	if s.front == s.back {
		s.done = true
	} else {
		s.front = steps_toward(s, s.front, true)
	}
	return value, true
}

steps_next_back :: proc(s: ^Steps) -> (i64, bool) {
	if s.done {
		return 0, false
	}
	value := s.back
	if s.front == s.back {
		s.done = true
	} else {
		s.back = steps_toward(s, s.back, false)
	}
	return value, true
}

steps_next_token :: proc(s: ^Steps, r: Range, allocator: mem.Allocator) -> (string, Batch_Error, bool) {
	for {
		n, ok := steps_next(s)
		if !ok {
			return "", .None, false
		}
		token, err := token_for_value(r, n, allocator)
		if err == .Invalid_Range {
			steps_skip_invalid_front(s, n)
			continue
		}
		if err != .None {
			return "", err, false
		}
		return token, .None, true
	}
}

steps_next_back_token :: proc(s: ^Steps, r: Range, allocator: mem.Allocator) -> (string, Batch_Error, bool) {
	for {
		n, ok := steps_next_back(s)
		if !ok {
			return "", .None, false
		}
		token, err := token_for_value(r, n, allocator)
		if err == .Invalid_Range {
			steps_skip_invalid_back(s, n)
			continue
		}
		if err != .None {
			return "", err, false
		}
		return token, .None, true
	}
}

// ---- address checks (allocation-free) ----

// check_address is the Invalid_Url / No_Asterisk part of check, shared
// with preview. IDM parses the address before it looks for *; * is
// judged as a stand-in digit so the rest of the address is what counts.
check_address :: proc(b: Batch) -> Batch_Error {
	trimmed := strings.trim_space(b.address)
	count := strings.rune_count(trimmed)
	add_http := count > 7 && !strings.contains(trimmed, ":/")
	total := count
	if add_http {
		total += len("http://")
	}
	if total > MAX_ADDRESS {
		return .Invalid_Url
	}
	if !valid_url(trimmed, add_http) {
		return .Invalid_Url
	}
	if !strings.contains(trimmed, "*") {
		return .No_Asterisk
	}
	return .None
}

// valid_url judges the trimmed address (with the virtual http:// prefix
// when add_http) the way Rust's url::Url::parse judged it with * already
// replaced by 0: scheme http/https/ftp, then //, then a non-empty host
// with a valid port when one is present. Spaces and controls anywhere
// are refused (WHATWG parsing stripped tabs/newlines and percent-encoded
// spaces in paths; an IDM address field holds neither).
valid_url :: proc(trimmed: string, add_http: bool) -> bool {
	for i in 0 ..< len(trimmed) {
		if trimmed[i] <= ' ' || trimmed[i] == 127 {
			return false
		}
	}
	auth := trimmed
	if !add_http {
		colon := strings.index_byte(trimmed, ':')
		if colon < 0 {
			return false
		}
		if !scheme_ok(trimmed[:colon]) {
			return false
		}
		auth = trimmed[colon + 1:]
		if !strings.has_prefix(auth, "//") {
			return false
		}
		auth = auth[2:]
	}
	end := len(auth)
	for i in 0 ..< len(auth) {
		c := auth[i]
		if c == '/' || c == '?' || c == '#' || c == '\\' {
			end = i
			break
		}
	}
	authority := auth[:end]
	if len(authority) == 0 {
		return false
	}
	hostport := authority
	if at := strings.last_index_byte(authority, '@'); at >= 0 {
		hostport = authority[at + 1:]
	}
	return valid_hostport(hostport)
}

scheme_ok :: proc "contextless" (scheme: string) -> bool {
	return eq_ignore_case(scheme, "http") || eq_ignore_case(scheme, "https") || eq_ignore_case(scheme, "ftp")
}

eq_ignore_case :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower_byte(a[i]) != lower_byte(b[i]) {
			return false
		}
	}
	return true
}

lower_byte :: proc "contextless" (c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

// eff_byte is the byte the Rust replacement string held: * stood for 0.
eff_byte :: proc "contextless" (c: u8) -> u8 {
	if c == '*' {
		return '0'
	}
	return c
}

hex_byte :: proc "contextless" (c: u8) -> bool {
	d := eff_byte(c)
	return (d >= '0' && d <= '9') || (d >= 'a' && d <= 'f') || (d >= 'A' && d <= 'F')
}

forbidden_host_byte :: proc "contextless" (c: u8) -> bool {
	switch c {
	case '#', '/', ':', '<', '>', '?', '@', '[', '\\', ']', '^', '|':
		return true
	}
	return false
}

valid_hostport :: proc(hostport: string) -> bool {
	if strings.has_prefix(hostport, "[") {
		close := strings.index_byte(hostport, ']')
		if close < 0 {
			return false
		}
		inside := hostport[1:close]
		if len(inside) == 0 {
			return false
		}
		has_colon := false
		for i in 0 ..< len(inside) {
			c := eff_byte(inside[i])
			if c == ':' {
				has_colon = true
			} else if !hex_byte(c) && c != '.' && c != '%' {
				return false
			}
		}
		if !has_colon {
			return false
		}
		rest := hostport[close + 1:]
		if len(rest) == 0 {
			return true
		}
		if rest[0] != ':' {
			return false
		}
		return valid_port(rest[1:])
	}
	host := hostport
	port := ""
	has_port := false
	if colon := strings.index_byte(hostport, ':'); colon >= 0 {
		host = hostport[:colon]
		port = hostport[colon + 1:]
		has_port = true
	}
	if len(host) == 0 {
		return false
	}
	for i in 0 ..< len(host) {
		c := host[i]
		if c == '*' {
			continue
		}
		if c <= ' ' || c == 127 || forbidden_host_byte(c) {
			return false
		}
		if c == '%' && (i + 2 >= len(host) || !hex_byte(host[i + 1]) || !hex_byte(host[i + 2])) {
			return false
		}
	}
	if has_port && !valid_port(port) {
		return false
	}
	return true
}

valid_port :: proc(port: string) -> bool {
	if len(port) == 0 {
		return true
	}
	value := 0
	for i in 0 ..< len(port) {
		digit := eff_byte(port[i])
		if digit < '0' || digit > '9' {
			return false
		}
		value = value * 10 + int(digit - '0')
		if value > 65535 {
			return false
		}
	}
	return true
}