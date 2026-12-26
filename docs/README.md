# Onaz docs

Library-wide documents for Onaz. Package-level detail stays in each
package's own `README.md`.

| Doc | Brief |
| --- | --- |
| [ono-audit.md](../.agents/Reports/ono-audit.md) | Ono framework review, measured performance, open issues and acceptance criteria. |
| [ecosystem-plan.md](ecosystem-plan.md) | Original scope for HTTP, auth, SDKs, Redis, mail and tooling. |
| [next-wave-plan.md](next-wave-plan.md) | Original scope for IDs, caching, compression, text, CBOR, WebAuthn and HTTP/2. |
| [gui-plan.md](gui-plan.md) | Plan and model for `onaz:gui`: a declarative widget-tree framework on top of `ui` (widgets as structs, build procedures, stateful and stateless widgets, `on_*` handlers, change detection), with `app` moved to `gui/app`. |
| [design/final-style.md](design/final-style.md) | The locked default look of `onaz:ui`: every size, colour and rule, with a live [page](design/final-style.html). |
| [ui-and-gui-plan.md](ui-and-gui-plan.md) | Draft plan for the two GUI layers: refining and speeding up the low-level `onaz:ui` API before the high-level `onaz:gui` is built on it. |
| [port-plan.md](port-plan.md) | Plan for nine new packages (db/sqlite port, compress/zstd, net/ssh, net/sftp, term, db/postgres, db/mysql, db/turso port, db): scope, the reference implementation to port from, API tiers, platform order and the done bar. |
| [benchmarks.md](benchmarks.md) | Dated results of the `tools/bench_*` runs, with machine, commit and how to rerun. |
| [learn.md](learn.md) | The owner's list of concepts to learn (epoll, event loop, sans-I/O, ...), with where each lives in Onaz. |
| [let-ai-learn.md](let-ai-learn.md) | Plan to make the Onaz paradigm clear to humans and AI agents: paradigm doc, moving the design docs here, `AGENTS.md`, `llms.txt`, examples, publishing. |
