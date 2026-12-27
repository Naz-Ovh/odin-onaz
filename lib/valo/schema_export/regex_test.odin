// Test helper: a small regular expression search for the pattern syntax the exporter writes.
// It knows groups, `|`, `*`, `+`, `?`, `.`, `^`, `$`, `[...]` ranges and `\` escapes.
package schema_export

import "core:unicode/utf8"

Re_Range :: struct {
	lo, hi: rune,
}

Re_Kind :: enum u8 {
	Empty,
	Lit,
	Class,
	Any,
	Bol,
	Eol,
	Cat,
	Alt,
	Star,
	Plus,
	Quest,
}

Re_Node :: struct {
	kind:   Re_Kind,
	r:      rune,
	ranges: []Re_Range,
	a, b:   int,
}

Re_Op :: enum u8 {
	Char,
	Class,
	Any,
	Split,
	Jmp,
	Bol,
	Eol,
	Match,
}

Re_Inst :: struct {
	op:     Re_Op,
	r:      rune,
	ranges: []Re_Range,
	x, y:   int,
}

Re_Parser :: struct {
	src:   []rune,
	pos:   int,
	nodes: [dynamic]Re_Node,
	ok:    bool,
}

re_node :: proc(p: ^Re_Parser, n: Re_Node) -> int {
	append(&p.nodes, n)
	return len(p.nodes) - 1
}

re_peek :: proc(p: ^Re_Parser) -> rune {
	return p.src[p.pos] if p.pos < len(p.src) else 0
}

re_alt :: proc(p: ^Re_Parser) -> int {
	left := re_cat(p)
	for p.pos < len(p.src) && p.src[p.pos] == '|' {
		p.pos += 1
		right := re_cat(p)
		left = re_node(p, Re_Node{kind = .Alt, a = left, b = right})
	}
	return left
}

re_cat :: proc(p: ^Re_Parser) -> int {
	left := -1
	for p.pos < len(p.src) && p.src[p.pos] != '|' && p.src[p.pos] != ')' {
		item := re_quantified(p)
		left = item if left < 0 else re_node(p, Re_Node{kind = .Cat, a = left, b = item})
	}
	return left if left >= 0 else re_node(p, Re_Node{kind = .Empty})
}

re_quantified :: proc(p: ^Re_Parser) -> int {
	atom := re_atom(p)
	for p.pos < len(p.src) {
		kind: Re_Kind
		switch p.src[p.pos] {
		case '*':
			kind = .Star
		case '+':
			kind = .Plus
		case '?':
			kind = .Quest
		case:
			return atom
		}
		p.pos += 1
		atom = re_node(p, Re_Node{kind = kind, a = atom})
	}
	return atom
}

re_atom :: proc(p: ^Re_Parser) -> int {
	c := p.src[p.pos]
	p.pos += 1
	switch c {
	case '(':
		inner := re_alt(p)
		if re_peek(p) != ')' {
			p.ok = false
		}
		p.pos += 1
		return inner
	case '[':
		return re_class(p)
	case '\\':
		if p.pos >= len(p.src) {
			p.ok = false
			return re_node(p, Re_Node{kind = .Empty})
		}
		lit := p.src[p.pos]
		p.pos += 1
		return re_node(p, Re_Node{kind = .Lit, r = lit})
	case '.':
		return re_node(p, Re_Node{kind = .Any})
	case '^':
		return re_node(p, Re_Node{kind = .Bol})
	case '$':
		return re_node(p, Re_Node{kind = .Eol})
	}
	return re_node(p, Re_Node{kind = .Lit, r = c})
}

re_class :: proc(p: ^Re_Parser) -> int {
	ranges: [dynamic]Re_Range
	for p.pos < len(p.src) && p.src[p.pos] != ']' {
		lo := p.src[p.pos]
		p.pos += 1
		hi := lo
		if p.pos + 1 < len(p.src) && p.src[p.pos] == '-' && p.src[p.pos + 1] != ']' {
			hi = p.src[p.pos + 1]
			p.pos += 2
		}
		append(&ranges, Re_Range{lo, hi})
	}
	if re_peek(p) != ']' {
		p.ok = false
	}
	p.pos += 1
	return re_node(p, Re_Node{kind = .Class, ranges = ranges[:]})
}

re_gen :: proc(nodes: []Re_Node, prog: ^[dynamic]Re_Inst, id: int) {
	n := nodes[id]
	switch n.kind {
	case .Empty:
	case .Lit:
		append(prog, Re_Inst{op = .Char, r = n.r})
	case .Class:
		append(prog, Re_Inst{op = .Class, ranges = n.ranges})
	case .Any:
		append(prog, Re_Inst{op = .Any})
	case .Bol:
		append(prog, Re_Inst{op = .Bol})
	case .Eol:
		append(prog, Re_Inst{op = .Eol})
	case .Cat:
		re_gen(nodes, prog, n.a)
		re_gen(nodes, prog, n.b)
	case .Alt:
		split := len(prog)
		append(prog, Re_Inst{op = .Split})
		prog[split].x = len(prog)
		re_gen(nodes, prog, n.a)
		jmp := len(prog)
		append(prog, Re_Inst{op = .Jmp})
		prog[split].y = len(prog)
		re_gen(nodes, prog, n.b)
		prog[jmp].x = len(prog)
	case .Star:
		split := len(prog)
		append(prog, Re_Inst{op = .Split})
		prog[split].x = len(prog)
		re_gen(nodes, prog, n.a)
		append(prog, Re_Inst{op = .Jmp, x = split})
		prog[split].y = len(prog)
	case .Plus:
		start := len(prog)
		re_gen(nodes, prog, n.a)
		append(prog, Re_Inst{op = .Split, x = start, y = len(prog) + 1})
	case .Quest:
		split := len(prog)
		append(prog, Re_Inst{op = .Split})
		prog[split].x = len(prog)
		re_gen(nodes, prog, n.a)
		prog[split].y = len(prog)
	}
}

// re_compile builds a program; the result lives in context.allocator.
re_compile :: proc(pattern: string) -> (prog: []Re_Inst, ok: bool) {
	p := Re_Parser{ok = true}
	p.src = make_runes(pattern)
	root := re_alt(&p)
	if p.pos != len(p.src) {
		p.ok = false
	}
	code: [dynamic]Re_Inst
	re_gen(p.nodes[:], &code, root)
	append(&code, Re_Inst{op = .Match})
	return code[:], p.ok
}

make_runes :: proc(text: string) -> []rune {
	out: [dynamic]rune
	for r in text {
		append(&out, r)
	}
	return out[:]
}

// re_add follows jumps and anchors from pc and returns true when a match is reachable.
re_add :: proc(prog: []Re_Inst, list: ^[dynamic]int, mark: []int, gen, pc, pos, total: int) -> bool {
	if mark[pc] == gen {
		return false
	}
	mark[pc] = gen
	inst := prog[pc]
	switch inst.op {
	case .Jmp:
		return re_add(prog, list, mark, gen, inst.x, pos, total)
	case .Split:
		a := re_add(prog, list, mark, gen, inst.x, pos, total)
		b := re_add(prog, list, mark, gen, inst.y, pos, total)
		return a || b
	case .Bol:
		return pos == 0 && re_add(prog, list, mark, gen, pc + 1, pos, total)
	case .Eol:
		return pos == total && re_add(prog, list, mark, gen, pc + 1, pos, total)
	case .Match:
		return true
	case .Char, .Class, .Any:
		append(list, pc)
	}
	return false
}

re_consumes :: proc(inst: Re_Inst, r: rune) -> bool {
	switch inst.op {
	case .Char:
		return inst.r == r
	case .Any:
		return true
	case .Class:
		for rg in inst.ranges {
			if r >= rg.lo && r <= rg.hi {
				return true
			}
		}
	case .Split, .Jmp, .Bol, .Eol, .Match:
	}
	return false
}

// re_search reports whether the program matches anywhere in the text.
re_search :: proc(prog: []Re_Inst, text: string) -> bool {
	mark := make([]int, len(prog))
	defer delete(mark)
	clist, nlist: [dynamic]int
	defer delete(clist)
	defer delete(nlist)
	gen, pos := 1, 0
	for {
		if re_add(prog, &clist, mark, gen, 0, pos, len(text)) {
			return true
		}
		if pos >= len(text) {
			return false
		}
		r, width := utf8.decode_rune_in_string(text[pos:])
		gen += 1
		clear(&nlist)
		for pc in clist {
			if re_consumes(prog[pc], r) && re_add(prog, &nlist, mark, gen, pc + 1, pos + width, len(text)) {
				return true
			}
		}
		clist, nlist = nlist, clist
		pos += width
	}
}
