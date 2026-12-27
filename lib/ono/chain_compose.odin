package ono

// Combinations of middleware: every, except and some. Each returns a Middleware that use, group and the
// route procedures take, and that another combination takes too. The parts are prepared at once in
// memory of the app, so the returned value may be stored and used more than once until app_destroy.

// Compose is the value that every, except and some return: the prepared steps of their parts.
Compose :: struct($State: typeid) {
	entries: []Chain_Entry(State),
	broken:  bool, // A part could not be prepared; the app that made it has the reason.
}

// every combines mws into one Middleware value that runs them in order, as if written out.
// Fails: a nil app returns nil; a part that cannot be prepared makes a broken value, noted
// for app_error when it is registered. Memory: prepared once in the app; store it until app_destroy.
// Use: ono.use(&app, ono.every(&app, a, b))
// See: except, some, use
every :: proc(a: ^App($S), mws: ..Middleware(S)) -> Middleware(S) {
	root := app_root(a)
	if root == nil {
		return nil
	}
	env, ok := prepare_env(root)
	if !ok {
		return Compose(S){broken = true}
	}
	list := make([dynamic]Chain_Entry(S), 0, len(mws), env.allocator)
	return compose_made(&list, compose_parts(root, mws, &env, &list))
}

// except combines mws into one Middleware value that runs them unless skip(r) is true, then none runs.
// Fails: a nil app returns nil; a nil skip or an unpreparable part makes a broken value, noted
// for app_error when registered. Memory: prepared once in the app until app_destroy.
// Use: ono.use(&app, ono.except(&app, is_health, auth))
// See: every, some, Skip
except :: proc(a: ^App($S), skip: Skip, mws: ..Middleware(S)) -> Middleware(S) {
	root := app_root(a)
	if root == nil {
		return nil
	}
	if skip == nil {
		app_note(root, "middleware", "except", "the skip procedure is nil")
		return Compose(S){broken = true}
	}
	env, ok := prepare_env(root)
	if !ok {
		return Compose(S){broken = true}
	}
	list := make([dynamic]Chain_Entry(S), 0, len(mws) + 1, env.allocator)
	data, p := prepared_new(&env, Guard_Data)
	if !mw_add(root, &list, "except", guard_run, p) {
		return Compose(S){broken = true}
	}
	data.skip = skip
	ok = compose_parts(root, mws, &env, &list)
	data.span = len(list) - 1
	return compose_made(&list, ok)
}

// some tries the parts in order. A part passes when it calls next; the first that does wins and the rest of the
// chain runs from there. When none does, the last part's answer is the answer. Body limits cannot be alternatives.
// Fails: a nil app returns nil; no parts, a body limit part, or a bad part makes a broken value (app_error).
// Memory: prepared once in the app until app_destroy. Use: ono.use(&app, ono.some(&app, basic_auth, bearer_auth))
// See: every, except
some :: proc(a: ^App($S), mws: ..Middleware(S)) -> Middleware(S) {
	root := app_root(a)
	if root == nil {
		return nil
	}
	if len(mws) == 0 {
		app_note(root, "middleware", "some", "it needs at least one middleware")
		return Compose(S){broken = true}
	}
	env, ok := prepare_env(root)
	if !ok {
		return Compose(S){broken = true}
	}
	list := make([dynamic]Chain_Entry(S), 0, 1, env.allocator)
	data, p := prepared_new(&env, Some_Data(S))
	if !mw_add(root, &list, "some", some_run, p) {
		return Compose(S){broken = true}
	}
	alts, err := make([][]Chain_Entry(S), len(mws), env.allocator)
	if err != nil {
		app_note(root, "middleware", "some", "out of memory")
		return Compose(S){broken = true}
	}
	for part, i in mws {
		alt := make([dynamic]Chain_Entry(S), 0, 2, env.allocator)
		ok = mw_prepare_one(root, part, &env, &alt) && ok
		body_marker: proc(c: ^Ctx(S), data: rawptr) -> Res = body_limit_run
		for entry in alt {
			if entry.run == body_marker {
				app_note(root, "middleware", "some", "body limits cannot be alternatives")
				ok = false
			}
		}
		ok = mw_add(root, &alt, "some", some_pass, Prepared{}) && ok
		alts[i] = alt[:]
	}
	data.alts = alts
	return compose_made(&list, ok)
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

@(private)
compose_made :: proc(list: ^[dynamic]Chain_Entry($S), ok: bool) -> Middleware(S) {
	return Compose(S){entries = list[:], broken = !ok}
}

@(private)
compose_parts :: proc(root: ^App($S), parts: []Middleware(S), env: ^Prepare_Env, out: ^[dynamic]Chain_Entry(S)) -> bool {
	ok := true
	for part in parts {
		ok = mw_prepare_one(root, part, env, out) && ok
	}
	return ok
}

// compose_add appends the steps of a combination to out.
@(private)
compose_add :: proc(root: ^App($S), v: Compose(S), out: ^[dynamic]Chain_Entry(S)) -> bool {
	if v.broken {
		app_note(root, "middleware", "combination", "one of its parts has a wrong setting")
		return false
	}
	if _, err := append(out, ..v.entries); err != nil {
		app_note(root, "middleware", "combination", "out of memory")
		return false
	}
	return true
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
		if _, is_later := res.(Later); is_later {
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
