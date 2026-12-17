# onaz:download/detect/youtube/jsdecipher

Ready-made YouTube deciphering for `onaz:download/detect/youtube`: the
`Js_Eval_Hook` the solver was designed around, wired to `onaz:js`
(QuickJS-ng). Lives in its own subpackage so apps that do not want
QuickJS never link it: the parent package stays hook-only and
`foreign`-free.

    import jsdecipher `onaz:download/detect/youtube/jsdecipher`

    solver, ok := jsdecipher.solver_create() // js.Config limits, optional
    if !ok { /* no QuickJS archive on this platform */ }
    defer jsdecipher.solver_destroy(solver)
    options.solver = jsdecipher.make_context(solver)

`solver_create(config, allocator)` builds one Solver owning one
QuickJS engine. `make_context` wraps it as the
`youtube.Solver_Context` the resolver consumes (nil wraps to the
empty no-solver context). `js_eval_hook` is the hook itself: it
evaluates the patched-player script with `js.engine_eval_string`
and returns the result string allocated with the caller's
allocator, exactly like every `Js_Eval_Hook`; any engine error
(exception, timeout, out-of-memory) returns `("", false)` with
the partial result freed, never leaked.

## Limits on every eval

Zero `js.Config` fields take the onaz:js defaults (128 MiB heap,
512 KiB JS stack, 2 s per eval); a negative `timeout_ms` disables
the wall-clock limit. The memory limit and timeout are
re-applied to the engine before every eval, so a hostile player
script stops by timeout or out-of-memory instead of hanging the
solve. One Solver is driven from one thread at a time (it may
move between threads between solves, like the engine itself).

## Platforms

Needs the QuickJS archive of `onaz:js` (Linux today: build with
`just qjs` at the repo root, or `js/build_lib.sh`). Where no
archive exists `solver_create` returns `false` and the hook
never installs; the solver then reports its usual "no player JS"
path instead of failing to link.

## Tests

End to end through `youtube.solve_batch` on a tiny fake player
(`n` reversed, signature reversed then truncated), a hostile
infinite-loop script and player hitting the time limit, an
allocation bomb hitting the memory limit, and nil-safety.
