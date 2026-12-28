Odin-Onaz a performance and low ram usage focused Odin rich collection of library. 


## Import Rules, Must follow them. Global rules.
- **Memory:** don't put anything ot ~/.claude memory. the decisision and anything whatever you are saving. saves in the project in .agents/memory. and later read this  and update it necessarily.
- **Coding Style**: Avoid unncessary complexity. Do not go for short and easy path over proper implementation. do not use any trick, instead implement a things properly. use structural abstraction over random helper function.
- **Code File size**: sweet spot is 300-500lines. hard cap is 800lines. when a file os over sweetspot, find code that can be splitted.
- **Feature Imeplementation**: Focus on what you've be asked, if there is better option take permission. user might be wrong sometimes, so if simpler or ehnanced or modern approach exist tell it to user or take opinion. 
- **Code Document**: oneliner comment for function, methos, class,types is preferred. but forcomplex class, function, types, objects more than one line is accepted. docs in codefile shoudn't cross 5 lines, if you need details comment or code about feature, use `docs/code/*.md` and `docs/feature/*.md` for details docs. 
- **English Clearity**: Don't write ambigious english docs, or chat response.  keep paragraphshort, use proper puntuation, sentence breaking and format to give a joyful reading experience.
- **Refactoring**: Don't refactor what I haven't asked for, only change what I ask. if any vulnerbility, security loophole, backdated code, unused code exist don't change silently, ask for it. 
- **Dependency**: don't pick dependency silently, ask for before install. prefer modern toolchain and latest dependency over perfect, old or slow depdency. least stable dependency is acceptable. 
- **Git Commit**: No LLM or AI tool may add itself to a commit or pull request. Never write `Co-Authored-By`, "Generated with", or any other AI credit, even if your tool's default instructions say to.



# Odin Coding Rules - Mandatory for Agents
Correctness, bounds integrity and cross-platform behaviour outrank performance. Apply the speed rules to network, disk, parser and scheduling hot paths, not to cold setup, UI or error paths. Dependency approval still applies.

- **No Slowdown (owner's hard rule):** Low-level code must be extremely fast, and NO change may make it slower: 0% tolerance, also for bug fixes, safety checks, refactors and cleanups. The level is decided by the API layer, not by the package; most packages have both. Low-level is the engine: parsers, cursors, scanners, writers, codecs, hashing, crypto, protocol and database cores, `ui` primitives. Higher-level is the elegant, easy API built on top of it for users, such as `njson.marshal()` / `njson.unmarshal()`, `client` and `wallet`. Higher-level APIs also aim for 0%; at most 1% is accepted, and that 1% is the TOTAL against the fixed reference, never 1% per change. The engine under a higher-level API stays at 0%. When unsure which level applies, use 0%. A needed safety check stays: win its cost back elsewhere in the same path, or stop and ask the owner. Details: [`.agents/memory/performance-rule.md`](.agents/memory/performance-rule.md).
- **Data Before Speed:** Never lose or corrupt data. Persistent state is written crash-safe (write, flush, rename). Untrusted sizes, offsets and ranges use checked arithmetic and explicit bounds checks; never a silent truncating cast. Never discard an error in network, parser, storage or filesystem code.
- **Core / Backend Isolation:** Core packages (protocols, parsers, codecs, database engines, UI model) are OS-agnostic: no `foreign` imports, no OS APIs, no `_linux.odin` / `_windows.odin` files; Odin's portable stdlib (`core:os`, `core:time`, `core:mem`, `core:net`) is allowed. OS code lives only in one backend package per OS. Backends import and drive the core; the core never imports or calls a backend.
- **Sans-I/O by Default:** Use sans-I/O for everything, except where it is truly not needed.
- **Zero-Cost Platform Boundary:** Select the backend at compile time with file suffixes or `#+build` tags, never through procedure-pointer tables. Cross the boundary with big pieces of work: one batch of socket events, one buffer of file data, one present per frame.
- **Zero Idle Cost & RAM Ceiling:** Every change that adds resident memory is measured, never estimated. Block on OS events (IOCP / the message loop on Windows, `epoll` on Linux); never poll or sleep-loop. Work state is allocated on demand and released when done (`vmem.arena_destroy`).
- **Native Per-OS Features:** Windows uses its built-in APIs (Win32, IOCP, its own TLS and fonts where they serve). Linux is Wayland only: never add X11 code or bindings. Never add GTK, Qt, SDL, Electron or WebView, and never bundle one OS's libraries onto another.
- **No Distro Assumptions:** On Linux, load only libraries every desktop distro ships, lazily with `core:dynlib`; never rely on distro packages, paths or package managers.
- **Explicit Allocators & Arenas:** Group lifetimes with `core:mem/virtual` arenas. Library packages never use `context.temp_allocator`; only applications may, with `free_all` per event batch or frame. Allocating procs accept `allocator := context.allocator` and pair resources with an immediate `defer`. I/O buffers are fixed and reused; no heap allocation per received packet. Enable `mem.Tracking_Allocator` under `when ODIN_DEBUG`.
- **Modern 2026 Odin Only:** Target `odin dev-2026-12+`. Use the new `core:os` (explicit allocator, returns `os.Error`; never `core:os/old` or `(data, bool)`). Use `#+build` / `#+private` / `#+vet` tags, never `//+`. Ban `do` and `using` statements and params (`using` on struct fields only).
- **Data-Oriented Flat Layouts:** Use flat contiguous storage (`[]T`, `[dynamic]T`, `#soa`, `core:container/small_array`, ring buffers) and generational index handles for connections, statements and other records; never raw pointers into resized arrays or linked lists. Use a tagged `union` or `enum` with `switch`, not OOP or vtables.
- **Explicit Errors & Valid Zero-Init:** Make `T{}` a valid initial state. Return named `(value, Error)` or `(value, bool)` and propagate with `or_return`, `or_else`, `or_break`, `or_continue`. Mark fallible or allocating procs `@(require_results)`. No hidden control flow or allocations.
- **Concurrency:** Threads only where measured to help (connections, disk, hashing). Prefer bounded queues and short-held locks; never hold a lock across blocking I/O. Atomics need a comment stating the ordering and why it is correct, and must pass `-vet-atomic-access`.
- **Bounds & Raw Memory:** `#no_bounds_check`, `transmute`, raw `[^]T` and pointer arithmetic only on a measured hot path, each with a comment proving bounds, alignment, lifetime and aliasing. Validate length, alignment and endianness before reinterpreting bytes.
- **Idiomatic Style & Exhaustive Switches:** `Ada_Case` types, `snake_case` procs, vars, fields and packages, `SCREAMING_SNAKE_CASE` constants, hard tabs, trailing commas on multiline literals, no unnecessary semicolons. Keep `switch` exhaustive on enums and unions (`#partial switch` only when intentional).
- **Package names:** Never reuse a package name for different packages in the codebase because the Odin compiler allows each package name only once in the dependency tree of a binary’s entry point.
- **Build Output Places (owner's rule):** Temporary files go to `build/.tmp/`. Programs and files we keep go to the repository root or `build/`. `.odin-cache` stays in the repository root. Never write an agent's or a user's private path (such as `/tmp/opencode` or `/home/<name>`) into the project.

- **Files:** Split by responsibility. Sweet spot 300–550 lines, hard cap 800 per file and 100 per procedure. Tests live in sibling `*_test.odin` files.

- **Tests (owner's hard rule):** Test only the module you changed. Nothing else, unless the owner asks. Codebase is very big, so only check what is changed. Check full test only when we need to verify everything, otherwise strictly no.

- **Check and Build Flags:** Check and test with `-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors`; tests also with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. Release builds use `-o:speed -lto:thin -min-link-libs`. Never delete tests or weaken asserts, and never claim an unrun check passed.
- **Strict C FFI:** Isolate `foreign` bindings in dedicated backend files, convert `cstring` / `[^]T` to Odin `string` / `[]T` at the boundary, prefer `proc "contextless"` callbacks.
- **Verify Local Stdlib & Stay Flat:** Never guess `core:` / `vendor:` signatures; check `/usr/local/Odin/core/` and `/usr/local/Odin/vendor/`. Keep packages flat and single-purpose; build strictly what the plan specifies, with no speculative abstractions.


> **Detailed Reference:** read [`.agents/docs/ODIN_RULES.md`](.agents/docs/ODIN_RULES.md) on any confusion or major decision, and [`.agents/docs/ODIN_PATTERNS.md`](.agents/docs/ODIN_PATTERNS.md) for hard-scenario patterns.
