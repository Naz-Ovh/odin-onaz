package request

// The two hooks run after the handler. Code after next(c) in a middleware sees an answer only when the
// handler answered inside the chain; an answer that comes later (from another thread, or from the error
// handler) is not seen there. A built-in middleware that reads or changes an answer uses on_answer.
// A request that sets no hook pays one check, for both kinds.

// on_answer sets a hook that runs with the final answer, also one from the error handler, just before
// it goes to the engine. The hook may change status, headers and body. Hooks run newest first.
// Fails: false for a nil hook, a nil request, or when the arena has no memory.
// Memory: data must stay valid until the answer is sent.
// Thread: call it in a handler, middleware or skip, on the request loop. See: on_finish, answer_hold
on_answer :: proc(r: ^Request, run: proc(r: ^Request, res: ^Res, data: rawptr), data: rawptr = nil) -> bool {
	return hook_add_answer(r, run, data, nil)
}

// hook_add_answer is on_answer with an optional head relocation callback for built-in hooks.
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

// on_finish sets a hook that runs after the answer went to the engine, with its status and the
// number of body bytes sent. Hooks run newest first.
// Fails: false for a nil hook, a nil request, or when the arena has no memory.
// Memory: data must stay valid until the hook runs.
// Thread: call it in a handler, middleware or skip, on the request loop. See: on_answer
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
hook_link :: proc(r: ^Request, node: ^Hook_Node) {
	node.next = r._hooks
	r._hooks = node
}

// answer_hold pauses this answer inside an on_answer hook, once per hook run. After the hook returns, no more hooks
// run and nothing is sent until the hold is released.
// Fails: false when the hook must finish at once: a stream started, the server stops, no server loop, or no arena memory.
// Thread: loop thread only, inside an on_answer hook. Use: hold, ok := ono.answer_hold(c)
// See: answer_release, answer_replace
answer_hold :: proc(r: ^Request) -> (hold: Answer_Hold, ok: bool) {
	if r == nil || r._loops == nil || r._loops.answer_hold == nil {
		return {}, false
	}
	return r._loops.answer_hold(r)
}

// answer_release lets a held answer go on: the remaining answer hooks run, then it is sent.
// Fails: false when the hold has already ended, or inside the holding hook before it returned.
// Thread: loop thread only. Call it from a loop timer or a loop post, not from any thread.
// See: answer_hold, answer_replace
answer_release :: proc(hold: Answer_Hold) -> bool {
	if hold.loop == nil {
		return false
	}
	iface := cast(^Hold_Iface)hold.loop
	if iface.release == nil {
		return false
	}
	return iface.release(hold.loop, hold, nil)
}

// answer_replace lets a held answer go on with res instead of the paused answer.
// Fails: false when the hold has already ended, or inside the holding hook before it returned.
// Memory: res is not copied; its texts must live until the answer is sent.
// Thread: loop thread only. Call it from a loop timer or a loop post, not from any thread.
// See: answer_hold, answer_release
answer_replace :: proc(hold: Answer_Hold, res: Res) -> bool {
	if hold.loop == nil {
		return false
	}
	iface := cast(^Hold_Iface)hold.loop
	if iface.release == nil {
		return false
	}
	replacement := res
	return iface.release(hold.loop, hold, &replacement)
}

// hooks_answer runs the answer hooks from first, newest first. It returns true after a hook that held
// the answer: run then names the slot and the hooks that are left, and the caller parks the answer.
hooks_answer :: proc(r: ^Request, res: ^Res, first: ^Hook_Node, run: ^Answer_Run) -> bool {
	run.pending = false
	r._answer_run = run
	for node := first; node != nil; node = node.next {
		if node.answer == nil {
			continue
		}
		run.asked = false
		node.answer(r, res, node.data)
		if run.pending {
			run.next = node.next
			r._answer_run = nil
			return true
		}
	}
	r._answer_run = nil
	return false
}

// hooks_finish runs the finish hooks, the newest first.
hooks_finish :: proc(r: ^Request, status: u16, body_bytes: int) {
	for node := r._hooks; node != nil; node = node.next {
		if node.finish != nil {
			node.finish(r, status, body_bytes, node.data)
		}
	}
}
