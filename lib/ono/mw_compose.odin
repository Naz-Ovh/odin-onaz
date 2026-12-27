package ono

// Combinations of middleware: every, except and some. Each returns a Middleware that use, group and the
// route procedures take, and that another combination takes too. The app keeps the parts until
// app_destroy, so the returned value may be stored and used more than once.

// Compose_Kind tells how the parts of a combination work together.
Compose_Kind :: enum u8 {
	Every,
	Except,
	Some,
}

// Compose is the value that every, except and some return.
Compose :: struct($State: typeid) {
	kind:  Compose_Kind,
	skip:  Skip,
	parts: []Middleware(State),
}

// every runs all parts in order, as if they were written one after the other.
every :: proc(a: ^App($S), mws: ..Middleware(S)) -> Middleware(S) {
	return compose_make(a, .Every, nil, mws)
}

// except runs the parts unless skip says true for the request; then none of them runs.
except :: proc(a: ^App($S), skip: Skip, mws: ..Middleware(S)) -> Middleware(S) {
	return compose_make(a, .Except, skip, mws)
}

// some tries the parts in order. A part lets the request pass when it calls next. The first one that
// does wins, and the rest of the chain runs from there. When none does, the answer of the last part is
// the answer. Headers that a failed part set are dropped.
some :: proc(a: ^App($S), mws: ..Middleware(S)) -> Middleware(S) {
	return compose_make(a, .Some, nil, mws)
}

// compose_make builds a combination. The parts are copied into memory of the app, because variadic
// arguments live on the stack of the caller. Without memory it notes the problem, so start fails.
@(private)
compose_make :: proc(a: ^App($S), kind: Compose_Kind, skip: Skip, mws: []Middleware(S)) -> Middleware(S) {
	root := app_root(a)
	if root == nil {
		return nil
	}
	parts, err := make([]Middleware(S), len(mws), root.allocator)
	if err != nil {
		app_note(root, "middleware", "combination", "out of memory")
		return nil
	}
	copy(parts, mws)
	if _, aerr := append(&root.mw_parts, parts); aerr != nil {
		delete(parts, root.allocator)
		app_note(root, "middleware", "combination", "out of memory")
		return nil
	}
	return Compose(S){kind = kind, skip = skip, parts = parts}
}

// Guard_Data is the prepared data of the entry in front of the parts of an except.
@(private)
Guard_Data :: struct {
	skip: Skip,
	span: int, // How many entries of the parts follow the guard.
}

// Some_Data is the prepared data of a some: one chain for each part, each ended by some_pass.
@(private)
Some_Data :: struct($State: typeid) {
	alts: [][]Chain_Entry(State),
}

// compose_prepare appends the entries of a combination to out.
@(private)
compose_prepare :: proc(root: ^App($S), v: Compose(S), env: ^Prepare_Env, out: ^[dynamic]Chain_Entry(S)) -> bool {
	switch v.kind {
	case .Every:
		return compose_parts(root, v.parts, env, out)
	case .Except:
		return except_prepare(root, v, env, out)
	case .Some:
		return some_prepare(root, v, env, out)
	}
	return true
}

@(private)
compose_parts :: proc(root: ^App($S), parts: []Middleware(S), env: ^Prepare_Env, out: ^[dynamic]Chain_Entry(S)) -> bool {
	ok := true
	for part in parts {
		ok = mw_prepare_one(root, part, env, out) && ok
	}
	return ok
}

@(private)
except_prepare :: proc(root: ^App($S), v: Compose(S), env: ^Prepare_Env, out: ^[dynamic]Chain_Entry(S)) -> bool {
	if v.skip == nil {
		app_note(root, "middleware", "except", "the skip procedure is nil")
		return false
	}
	data, p := prepared_new(env, Guard_Data)
	if !mw_add(root, out, "except", guard_run, p) {
		return false
	}
	data.skip = v.skip
	first := len(out)
	ok := compose_parts(root, v.parts, env, out)
	data.span = len(out) - first
	return ok
}

@(private)
some_prepare :: proc(root: ^App($S), v: Compose(S), env: ^Prepare_Env, out: ^[dynamic]Chain_Entry(S)) -> bool {
	if len(v.parts) == 0 {
		app_note(root, "middleware", "some", "it needs at least one middleware")
		return false
	}
	data, p := prepared_new(env, Some_Data(S))
	if !mw_add(root, out, "some", some_run, p) {
		return false
	}
	alts, err := make([][]Chain_Entry(S), len(v.parts), env.allocator)
	if err != nil {
		app_note(root, "middleware", "some", "out of memory")
		return false
	}
	ok := true
	for part, i in v.parts {
		list := make([dynamic]Chain_Entry(S), 0, 2, env.allocator)
		ok = mw_prepare_one(root, part, env, &list) && ok
		ok = mw_add(root, &list, "some", some_pass, Prepared{}) && ok
		alts[i] = list[:]
	}
	data.alts = alts
	return ok
}

// guard_run is the entry in front of the parts of an except: it jumps over them when skip says so.
@(private)
guard_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Guard_Data)(data)
	if d.skip(c) {
		c._cursor += d.span
	}
	return next(c)
}

// some_run tries the parts one by one. The chain of a part ends in some_pass, which sets passed.
@(private)
some_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Some_Data(S))(data)
	frame, err := new(Some_Frame(S), c.arena)
	if err != nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	frame.prev, frame.chain, frame.cursor = c._frame, c._chain, c._cursor
	c._frame = frame
	headers := c.resp_hdr_len
	res: Res
	for alt in d.alts {
		c._chain, c._cursor = alt, 0
		res = next(c)
		if frame.passed {
			break
		}
		c.resp_hdr_len = headers
	}
	c._chain, c._cursor, c._frame = frame.chain, frame.cursor, frame.prev
	return res
}

// some_pass ends the chain of a part: the part passed, so the chain of the outer level goes on.
@(private)
some_pass :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	_ = data
	frame := c._frame
	frame.passed = true
	chain, cursor := c._chain, c._cursor
	c._chain, c._cursor, c._frame = frame.chain, frame.cursor, frame.prev
	res := next(c)
	c._chain, c._cursor, c._frame = chain, cursor, frame
	return res
}
