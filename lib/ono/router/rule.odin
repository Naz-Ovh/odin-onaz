package router

import "core:mem"

// A rule is a small regular expression that must match a whole segment: literals, `.`, classes
// like `[a-z0-9_-]` and `[^x]`, `\d`, `\w`, groups with `|`, and `+ * ? {m} {m,n}`. The rule is
// parsed here, turned into an NFA, and router_rule_dfa.odin turns that into a table of states.
// The matcher then reads one table entry per byte: its time is linear in the segment, it never
// goes back, and it allocates nothing. Escape any other special byte with a backslash.

// MAX_RULE_LEN is the longest rule source.
@(private)
MAX_RULE_LEN :: 256

// MAX_RULE_NFA is the most NFA states a rule may need, counted repeats included.
@(private)
MAX_RULE_NFA :: 1024

// MAX_RULE_REPEAT is the largest count of `{m,n}`.
@(private)
MAX_RULE_REPEAT :: 255

@(private)
MAX_RULE_GROUPS :: 16 // Nesting depth of groups.

// Byte_Set is a set of byte values, one bit each.
@(private)
Byte_Set :: [4]u64

@(private)
set_add :: #force_inline proc "contextless" (s: ^Byte_Set, b: u8) {
	s[b >> 6] |= u64(1) << (b & 63)
}

@(private)
set_has :: #force_inline proc "contextless" (s: ^Byte_Set, b: u8) -> bool {
	return s[b >> 6] & (u64(1) << (b & 63)) != 0
}

@(private)
set_add_range :: proc "contextless" (s: ^Byte_Set, lo, hi: u8) {
	for b := int(lo); b <= int(hi); b += 1 {
		set_add(s, u8(b))
	}
}

@(private)
Rx_Kind :: enum u8 {
	Empty,
	Set,
	Cat,
	Alt,
	Star,
	Plus,
	Opt,
	Rep,
}

// Rx_Node is a node of the parsed rule. A and b are node indexes, set indexes a Byte_Set,
// and max < 0 means no upper bound.
@(private)
Rx_Node :: struct {
	kind: Rx_Kind,
	a, b: int,
	set:  int,
	min:  int,
	max:  int,
}

@(private)
Rx_Parser :: struct {
	src:   string,
	pos:   int,
	depth: int,
	nodes: [dynamic]Rx_Node,
	sets:  [dynamic]Byte_Set,
	err:   Pattern_Error,
}

@(private)
Nfa_Kind :: enum u8 {
	Char, // Takes one byte of set, then goes to out.
	Split, // Goes to out and out2 without a byte.
	Match,
}

@(private)
Nfa_State :: struct {
	kind:      Nfa_Kind,
	set:       int,
	out, out2: int,
}

// Nfa is a parsed rule: its states, the byte sets they use and the first state.
@(private)
Nfa :: struct {
	states: [dynamic]Nfa_State,
	sets:   [dynamic]Byte_Set,
	start:  int,
	failed: bool, // More than MAX_RULE_NFA states.
}

@(private)
rx_fail :: proc(p: ^Rx_Parser, err: Pattern_Error) -> int {
	if p.err == .None {
		p.err = err
	}
	return 0
}

@(private)
rx_new :: proc(p: ^Rx_Parser, n: Rx_Node) -> int {
	if _, err := append(&p.nodes, n); err != nil {
		return rx_fail(p, .Out_Of_Memory)
	}
	return len(p.nodes) - 1
}

@(private)
rx_set :: proc(p: ^Rx_Parser, s: Byte_Set) -> int {
	if _, err := append(&p.sets, s); err != nil {
		return rx_fail(p, .Out_Of_Memory)
	}
	return rx_new(p, Rx_Node{kind = .Set, set = len(p.sets) - 1})
}

// Internal: tells whether c is an ASCII letter or digit.
is_alnum :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
}

// escape_set returns the set of `\d` or `\w`, or false when the byte after the backslash is not one of them.
@(private)
escape_set :: proc "contextless" (c: u8) -> (s: Byte_Set, ok: bool) {
	switch c {
	case 'd':
		set_add_range(&s, '0', '9')
	case 'w':
		set_add_range(&s, '0', '9')
		set_add_range(&s, 'a', 'z')
		set_add_range(&s, 'A', 'Z')
		set_add(&s, '_')
	case:
		return s, false
	}
	return s, true
}

// rx_escaped reads the byte after a backslash that stands for itself. Letters and digits are not allowed:
// they are reserved for `\d` and `\w`, and for features that are not supported.
@(private)
rx_escaped :: proc(p: ^Rx_Parser) -> (c: u8, ok: bool) {
	if p.pos >= len(p.src) || is_alnum(p.src[p.pos]) {
		return 0, false
	}
	c = p.src[p.pos]
	p.pos += 1
	return c, true
}

// rx_class parses a class after its `[`.
@(private)
rx_class :: proc(p: ^Rx_Parser) -> int {
	s: Byte_Set
	negate := p.pos < len(p.src) && p.src[p.pos] == '^'
	if negate {
		p.pos += 1
	}
	items := 0
	for {
		if p.pos >= len(p.src) {
			return rx_fail(p, .Bad_Rule)
		}
		c := p.src[p.pos]
		p.pos += 1
		if c == ']' {
			break
		}
		lo := c
		if c == '\\' {
			if p.pos < len(p.src) {
				if es, is_set := escape_set(p.src[p.pos]); is_set {
					p.pos += 1
					for i in 0 ..< len(s) {
						s[i] |= es[i]
					}
					items += 1
					continue
				}
			}
			ok: bool
			if lo, ok = rx_escaped(p); !ok {
				return rx_fail(p, .Bad_Rule)
			}
		}
		hi := lo
		if p.pos + 1 < len(p.src) && p.src[p.pos] == '-' && p.src[p.pos + 1] != ']' {
			p.pos += 1
			hi = p.src[p.pos]
			p.pos += 1
			if hi == '\\' {
				ok: bool
				if hi, ok = rx_escaped(p); !ok {
					return rx_fail(p, .Bad_Rule)
				}
			}
			if hi < lo {
				return rx_fail(p, .Bad_Rule)
			}
		}
		set_add_range(&s, lo, hi)
		items += 1
	}
	if items == 0 {
		return rx_fail(p, .Bad_Rule)
	}
	if negate {
		for i in 0 ..< len(s) {
			s[i] = ~s[i]
		}
	}
	return rx_set(p, s)
}

@(private)
rx_atom :: proc(p: ^Rx_Parser) -> int {
	c := p.src[p.pos]
	p.pos += 1
	switch c {
	case '(':
		if p.depth >= MAX_RULE_GROUPS {
			return rx_fail(p, .Rule_Too_Complex)
		}
		p.depth += 1
		inner := rx_alt(p)
		p.depth -= 1
		if p.pos >= len(p.src) || p.src[p.pos] != ')' {
			return rx_fail(p, .Bad_Rule)
		}
		p.pos += 1
		return inner
	case '[':
		return rx_class(p)
	case '.':
		s: Byte_Set
		for i in 0 ..< len(s) {
			s[i] = ~u64(0)
		}
		return rx_set(p, s)
	case '\\':
		if p.pos >= len(p.src) {
			return rx_fail(p, .Bad_Rule)
		}
		s, is_set := escape_set(p.src[p.pos])
		if is_set {
			p.pos += 1
			return rx_set(p, s)
		}
		lit, ok := rx_escaped(p)
		if !ok {
			return rx_fail(p, .Bad_Rule)
		}
		set_add(&s, lit)
		return rx_set(p, s)
	case '*', '+', '?', '{', '}', '^', '$', ']', ')', '|':
		return rx_fail(p, .Bad_Rule)
	}
	s: Byte_Set
	set_add(&s, c)
	return rx_set(p, s)
}

// rx_count reads a decimal number of at most MAX_RULE_REPEAT, or returns -1.
@(private)
rx_count :: proc(p: ^Rx_Parser) -> int {
	start := p.pos
	n := 0
	for p.pos < len(p.src) && p.src[p.pos] >= '0' && p.src[p.pos] <= '9' {
		n = n * 10 + int(p.src[p.pos] - '0')
		if n > MAX_RULE_REPEAT {
			return -1
		}
		p.pos += 1
	}
	return n if p.pos > start else -1
}

// rx_repeat reads an atom and the quantifier after it, if there is one.
@(private)
rx_repeat :: proc(p: ^Rx_Parser) -> int {
	atom := rx_atom(p)
	if p.pos >= len(p.src) {
		return atom
	}
	kind := Rx_Kind.Empty
	switch p.src[p.pos] {
	case '*':
		kind = .Star
	case '+':
		kind = .Plus
	case '?':
		kind = .Opt
	case '{':
		p.pos += 1
		lo := rx_count(p)
		hi := lo
		if lo >= 0 && p.pos < len(p.src) && p.src[p.pos] == ',' {
			p.pos += 1
			hi = -1 // `{m,}` has no upper bound.
			if p.pos < len(p.src) && p.src[p.pos] != '}' {
				if hi = rx_count(p); hi < lo {
					return rx_fail(p, .Bad_Rule)
				}
			}
		}
		if lo < 0 || p.pos >= len(p.src) || p.src[p.pos] != '}' {
			return rx_fail(p, .Bad_Rule)
		}
		p.pos += 1
		return rx_new(p, Rx_Node{kind = .Rep, a = atom, min = lo, max = hi})
	case:
		return atom
	}
	p.pos += 1
	return rx_new(p, Rx_Node{kind = kind, a = atom})
}

@(private)
rx_cat :: proc(p: ^Rx_Parser) -> int {
	left := -1
	for p.err == .None && p.pos < len(p.src) && p.src[p.pos] != '|' && p.src[p.pos] != ')' {
		item := rx_repeat(p)
		left = item if left < 0 else rx_new(p, Rx_Node{kind = .Cat, a = left, b = item})
	}
	if left < 0 {
		return rx_new(p, Rx_Node{kind = .Empty})
	}
	return left
}

@(private)
rx_alt :: proc(p: ^Rx_Parser) -> int {
	left := rx_cat(p)
	for p.err == .None && p.pos < len(p.src) && p.src[p.pos] == '|' {
		p.pos += 1
		left = rx_new(p, Rx_Node{kind = .Alt, a = left, b = rx_cat(p)})
	}
	return left
}

@(private)
nfa_add :: proc(n: ^Nfa, s: Nfa_State) -> int {
	if len(n.states) >= MAX_RULE_NFA {
		n.failed = true
		return 0
	}
	if _, err := append(&n.states, s); err != nil {
		n.failed = true
		return 0
	}
	return len(n.states) - 1
}

// nfa_emit adds the states of node so that a match of it goes on at next, and returns its first state.
// The states are made from the end of the rule to its start, so a repeat is a copy of the states of its part.
@(private)
nfa_emit :: proc(n: ^Nfa, nodes: []Rx_Node, node: int, next: int) -> int {
	if n.failed {
		return 0
	}
	x := nodes[node]
	switch x.kind {
	case .Empty:
		return next
	case .Set:
		return nfa_add(n, Nfa_State{kind = .Char, set = x.set, out = next})
	case .Cat:
		tail := nfa_emit(n, nodes, x.b, next)
		return nfa_emit(n, nodes, x.a, tail)
	case .Alt:
		left := nfa_emit(n, nodes, x.a, next)
		right := nfa_emit(n, nodes, x.b, next)
		return nfa_add(n, Nfa_State{kind = .Split, out = left, out2 = right})
	case .Opt:
		body := nfa_emit(n, nodes, x.a, next)
		return nfa_add(n, Nfa_State{kind = .Split, out = body, out2 = next})
	case .Star, .Plus:
		loop := nfa_add(n, Nfa_State{kind = .Split, out2 = next})
		body := nfa_emit(n, nodes, x.a, loop)
		n.states[loop].out = body
		return loop if x.kind == .Star else body
	case .Rep:
		cur := next
		if x.max < 0 {
			loop := nfa_add(n, Nfa_State{kind = .Split, out2 = next})
			body := nfa_emit(n, nodes, x.a, loop)
			n.states[loop].out = body
			cur = loop
		}
		for _ in 0 ..< x.max - x.min {
			body := nfa_emit(n, nodes, x.a, cur)
			cur = nfa_add(n, Nfa_State{kind = .Split, out = body, out2 = next})
		}
		for _ in 0 ..< x.min {
			cur = nfa_emit(n, nodes, x.a, cur)
		}
		return cur
	}
	return next
}

// rule_parse turns a rule source into an NFA. Everything is allocated in allocator.
@(private)
rule_parse :: proc(src: string, allocator: mem.Allocator) -> (nfa: Nfa, err: Pattern_Error) {
	if len(src) == 0 {
		return {}, .Bad_Rule
	}
	if len(src) > MAX_RULE_LEN {
		return {}, .Rule_Too_Complex
	}
	p := Rx_Parser{src = src}
	p.nodes = make([dynamic]Rx_Node, 0, 16, allocator)
	p.sets = make([dynamic]Byte_Set, 0, 8, allocator)
	root := rx_alt(&p)
	if p.err == .None && p.pos < len(p.src) {
		p.err = .Bad_Rule // An unmatched `)`.
	}
	if p.err != .None {
		return {}, p.err
	}
	nfa.states = make([dynamic]Nfa_State, 0, 32, allocator)
	nfa.sets = p.sets
	match := nfa_add(&nfa, Nfa_State{kind = .Match})
	nfa.start = nfa_emit(&nfa, p.nodes[:], root, match)
	if nfa.failed {
		return {}, .Rule_Too_Complex
	}
	return nfa, .None
}
