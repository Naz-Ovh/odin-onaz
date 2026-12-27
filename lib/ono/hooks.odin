package ono

// The two hooks run after the handler. Code after next(c) in a middleware sees an answer only when the
// handler answered inside the chain; an answer that comes later (from another thread, or from the error
// handler) is not seen there. A built-in middleware that reads or changes an answer uses on_answer.
// A request that sets no hook pays one check, for both kinds.

// on_answer sets a hook that runs with the final answer, also one made by the error handler, just before
// it goes to the engine. The hook may change the status, the headers and the body. Hooks run in the reverse
// order of their registration. They do not run for a stream that has already started. It returns false
// when the arena has no memory. data must stay valid until the answer is sent.
on_answer :: proc(r: ^Request, run: proc(r: ^Request, res: ^Res, data: rawptr), data: rawptr = nil) -> bool {
	return hook_add_answer(r, run, data, nil)
}

// hook_add_answer is on_answer with an optional head relocation callback for built-in hooks.
@(private)
hook_add_answer :: proc(
	r: ^Request,
	run: proc(r: ^Request, res: ^Res, data: rawptr),
	data: rawptr,
	move: Hook_Move,
) -> bool {
	if r == nil || run == nil {
		return false
	}
	node, err := new(Hook_Node, r.arena)
	if err != nil {
		return false
	}
	node.answer = run
	node.move = move
	node.data = data
	hook_link(r, node)
	return true
}

// on_finish sets a hook that runs after the answer went to the engine, with its status and the number of
// body bytes. Logs and metrics use it. Hooks run in the reverse order of their registration.
// It returns false when the arena has no memory. data must stay valid until the answer is sent.
on_finish :: proc(r: ^Request, run: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr), data: rawptr = nil) -> bool {
	if r == nil || run == nil {
		return false
	}
	node, err := new(Hook_Node, r.arena)
	if err != nil {
		return false
	}
	node.finish = run
	node.data = data
	hook_link(r, node)
	return true
}

// hook_link puts a node, made in the arena by the caller, in front of the hooks of the request.
@(private)
hook_link :: proc(r: ^Request, node: ^Hook_Node) {
	node.next = r._hooks
	r._hooks = node
}

// hooks_answer runs the answer hooks, the newest first.
@(private)
hooks_answer :: proc(r: ^Request, res: ^Res) {
	for node := r._hooks; node != nil; node = node.next {
		if node.answer != nil {
			node.answer(r, res, node.data)
		}
	}
}

// hooks_finish runs the finish hooks, the newest first.
@(private)
hooks_finish :: proc(r: ^Request, status: u16, body_bytes: int) {
	for node := r._hooks; node != nil; node = node.next {
		if node.finish != nil {
			node.finish(r, status, body_bytes, node.data)
		}
	}
}
