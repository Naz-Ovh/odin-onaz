// Accessibility dev panel (U10): dumps the ui snapshot of
// the current inspector page as an indented role/name tree,
// so the playground can show exactly what an OS bridge
// (M3) would see. Pure formatting over ui.a11y_snapshot:
// no allocation, output truncated cleanly at buf size.
package inspector

import ui "onaz:ui"

// A11Y_POOL is the snapshot entry count hosts should size
// for the inspector page (its live tree plus synthetic
// composite items); A11Y_OVERRIDES sizes the side table.
A11Y_POOL :: 256
A11Y_OVERRIDES :: 64

// a11y_dump writes one line per snapshot entry:
// indent-by-depth + role + quoted name [+ description] +
// [x,y wxh] [+ {states}]. Returns bytes written (truncated
// at len(buf)); 0 while a11y is disabled or before the
// first committed frame.
a11y_dump :: proc(s: ^State, buf: []u8) -> int {
	if s == nil || !s.initialized || len(buf) == 0 {
		return 0
	}
	snap := ui.a11y_snapshot(&s.ctx)
	n := 0
	for e in snap {
		depth := a11y_depth_of(snap, e)
		for _ in 0..<(depth * 2) {
			dump_put(buf, &n, " ")
		}
		dump_put(buf, &n, ui.a11y_role_name(e.role))
		dump_put(buf, &n, " \"")
		dump_put(buf, &n, e.name)
		dump_put(buf, &n, "\"")
		if len(e.description) > 0 {
			dump_put(buf, &n, " -- ")
			dump_put(buf, &n, e.description)
		}
		dump_put(buf, &n, " [")
		dump_int(buf, &n, e.bounds.x)
		dump_put(buf, &n, ",")
		dump_int(buf, &n, e.bounds.y)
		dump_put(buf, &n, " ")
		dump_int(buf, &n, e.bounds.w)
		dump_put(buf, &n, "x")
		dump_int(buf, &n, e.bounds.h)
		dump_put(buf, &n, "]")
		a11y_dump_states(buf, &n, e.states)
		dump_put(buf, &n, "\n")
		if n >= len(buf) {
			break
		}
	}
	return n
}

a11y_dump_states :: proc(buf: []u8, n: ^int, states: ui.A11y_States) {
	if states == {} {
		return
	}
	dump_put(buf, n, " {")
	first := true
	for st in ui.A11y_State {
		if st in states {
			if !first {
				dump_put(buf, n, ",")
			}
			first = false
			dump_put(buf, n, a11y_state_name(st))
		}
	}
	dump_put(buf, n, "}")
}

a11y_state_name :: proc(st: ui.A11y_State) -> string {
	switch st {
	case .Focused:
		return "focused"
	case .Focusable:
		return "focusable"
	case .Disabled:
		return "disabled"
	case .Checked:
		return "checked"
	case .Mixed:
		return "mixed"
	case .Selected:
		return "selected"
	case .Expanded:
		return "expanded"
	case .Pressed:
		return "pressed"
	case .Read_Only:
		return "read-only"
	case .Required:
		return "required"
	case .Invalid:
		return "invalid"
	case .Modal:
		return "modal"
	case .Hidden:
		return "hidden"
	case .Indeterminate:
		return "indeterminate"
	}
	return ""
}

// a11y_depth_of counts ancestors of e in snap (root = 0).
a11y_depth_of :: proc(snap: []ui.A11y_Node, e: ui.A11y_Node) -> int {
	depth := 0
	parent := e.parent
	for parent != 0 && depth < len(snap) {
		found := false
		for p in snap {
			if p.id == parent {
				parent = p.parent
				found = true
				break
			}
		}
		if !found {
			break
		}
		depth += 1
	}
	return depth
}

dump_put :: proc(buf: []u8, n: ^int, s: string) {
	for i in 0..<len(s) {
		if n^ >= len(buf) {
			return
		}
		buf[n^] = s[i]
		n^ += 1
	}
}

dump_int :: proc(buf: []u8, n: ^int, v: i32) {
	if v < 0 {
		dump_put(buf, n, "-")
	}
	uv: u32 = u32(-i64(v)) if v < 0 else u32(v)
	rev: [12]u8
	d := 0
	if uv == 0 {
		rev[d] = '0'
		d += 1
	}
	for uv > 0 {
		rev[d] = u8('0' + uv % 10)
		d += 1
		uv /= 10
	}
	for d > 0 {
		d -= 1
		dump_put(buf, n, string(rev[d:d + 1]))
	}
}
