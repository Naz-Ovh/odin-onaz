# Scope rule (owner, 2026-12-26)

The owner asked for the Odin build cache so that binaries are not compiled again and again. The boss let a worker add a cache helper that every file in `examples/` had to load. The owner rejected it; it was removed in `a661771`.

- `examples/` shows users how to use the library. It never loads or mentions our own build tools, caches or test shortcuts.
- A brief names the folders that may change. Anything outside them needs a question to the owner first.
- The first question of every review is "should this file change at all?", before speed, size and bugs.
- When a one-word change needs a helper file to be safe, stop and ask the owner; do not build the helper.
