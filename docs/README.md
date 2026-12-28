# Onaz docs

Library-wide documents for Onaz. Package-level detail stays in each
package's own `README.md`.

| Doc | Brief |
| --- | --- |
| [ono-audit.md](../.agents/Reports/ono-audit.md) | Ono framework review, measured performance, open issues and acceptance criteria. |
| [development.md](development.md) | Checks, tests, the playground and build folders for contributors. |
| [releasing.md](releasing.md) | How to make a versioned release. |
| [gui-plan.md](gui-plan.md) | Plan and model for `onaz:gui`: a declarative widget-tree framework on top of `ui` (widgets as structs, build procedures, stateful and stateless widgets, `on_*` handlers, change detection), with `app` moved to `gui/app`. |
| [design/final-style.md](design/final-style.md) | The locked default look of `onaz:ui`: every size, colour and rule, with a live [page](design/final-style.html). |
| [ui-and-gui-plan.md](ui-and-gui-plan.md) | Draft plan for the two GUI layers: refining and speeding up the low-level `onaz:ui` API before the high-level `onaz:gui` is built on it. |
| [code/protocol-packages.md](code/protocol-packages.md) | Rules for protocol packages: sans-I/O core and drivers, speed rules, one loop per thread, and when a package is done. |
| [code/task.md](code/task.md) | Every way to run work in `lib/task`: async and await, the job pool with progress and `parallel_for`, and the thread pool, with drawings. |
| [benchmarks.md](benchmarks.md) | Dated results of the `tools/bench_*` runs, with machine, commit and how to rerun. |
| [learn.md](learn.md) | The owner's list of concepts to learn (epoll, event loop, sans-I/O, ...), with where each lives in Onaz. |
