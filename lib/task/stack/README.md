# task/stack

Every task gets its own stack. A stack works on any thread: a task stops in the middle on one thread and continues later on another. The address of a stack never changes while its task lives.

## Use

`pool_init(pool, stack_size, allocator)` prepares a pool. It allocates nothing. `stack_acquire(pool, entry)` returns a stack that enters `entry` (a `proc "c" ()`) at the first `switch_to`. `switch_to(&save, to)` stops the running task, stores its stack pointer in `save`, and continues on the stack behind `to`. `Stack.sp` holds that pointer while the task does not run. `stack_release(pool, s)` gives the stack back; the caller must not run on it. Before `pool_destroy(pool)`, release every stack. Each other thread that used the pool must call `pool_flush()` or end through Odin's thread API. Threads must not use the pool after that point. The pool owns the free stacks.

`stack_top(s)` is the top of the stack. The stack grows down from there.

## Systems

Linux and macOS on amd64 and arm64, and Windows on amd64, have a switch and a memory backend. Other systems fail `pool_init` and `stack_acquire` with `Unsupported`. Tested by running: Linux on amd64. The others compile, but nobody has run them yet.

The switch is in Odin `asm` templates. Linux, macOS and Windows amd64 and arm64 keep the callee-saved registers of the stopped task. Windows amd64 also saves xmm6 to xmm15, and sets the stack fields of the TIB (StackBase, StackLimit, DeallocationStack) of the task it continues on, from values in that task's frame.

Each stack has a guard page at its low end. Writing into it crashes the process. Linux uses `MADV_GUARD_INSTALL` when available and falls back to `mprotect` on `EINVAL`. If the guard cannot be installed, acquisition fails.

## Reuse

A released stack goes to a small cache of the releasing thread (8 stacks), then to a global list when the cache is full. Acquire and release of a used stack take the cache and make no system call. At most 1,024 stacks are kept warm in total; the rest give their pages back. A thread that ends through Odin's thread API flushes its cache to the pool.

Releasing a stack that used more than 32 KiB gives the deep pages back. The top 32 KiB stays mapped.

## Shrinking

`stack_shrink(pool, s)` works on a stack whose task does not run. `s.sp` must hold the stopped stack pointer then; a task that switches out with `&s.sp` as its save slot keeps it current. It copies the used bytes (from `s.sp` to the top) into a block from the pool allocator, then gives all stack pages back (`madvise` with DONTNEED on Linux and macOS, decommit on Windows). `s.saved` holds the block. A failed allocation leaves the stack unchanged. If the used bytes fill the stack, shrinking saves nothing: the call returns `Not_Shrunk` and does nothing. Shrinking a shrunk stack also returns `Not_Shrunk`.

`stack_restore(pool, s)` commits the pages again on Windows, copies the bytes back to the same addresses, and frees the block. It returns `Out_Of_Memory` and keeps the block if the pages cannot be committed. With nothing shrunk, it does nothing and returns `None`.

All errors are in `Error`. `Out_Of_Memory` comes from a failed mapping or block allocation.

## Files

`stack.odin` is the pool, the cache, shrinking, and deep release. `memory_linux.odin`, `memory_darwin.odin`, and `memory_windows.odin` are the per-system memory backends; `memory_unsupported.odin` covers the rest. `switch_amd64.odin` is the System V switch, `switch_arm64.odin` the arm64 switch, `switch_windows_amd64.odin` the Windows amd64 switch, and `switch_unsupported.odin` covers the rest.
