# task/stack

Every task gets its own stack. A stack works on any thread: a task stops in the middle on one thread and continues later on another. The address of a stack never changes while its task lives.

## Use

`pool_init(pool, stack_size, allocator)` prepares a pool. It allocates nothing. `stack_acquire(pool, entry)` returns a stack that enters `entry` (a `proc "c" ()`) at the first `switch_to`. `switch_to(&save, to)` stops the running task, stores its stack pointer in `save`, and continues on the stack behind `to`. `Stack.sp` holds that pointer while the task does not run. `stack_release(pool, s)` gives the stack back; the caller must not run on it. Before `pool_destroy(pool)`, release every stack. Each other thread that used the pool must call `pool_flush()` or end through Odin's thread API. Threads must not use the pool after that point. The pool owns the free stacks.

`stack_top(s)` is the top of the stack. The stack grows down from there.

## Systems

Linux and macOS on amd64 and arm64, and Windows on amd64, have a switch and a memory backend. Other systems fail `pool_init` and `stack_acquire` with `Unsupported`. Tested by running: Linux on amd64. The others compile, but nobody has run them yet.

The switch is in Odin `asm` templates. Linux, macOS and Windows amd64 and arm64 keep the callee-saved registers of the stopped task. Windows amd64 also saves xmm6 to xmm15, and sets the stack fields of the TIB (StackBase, StackLimit, DeallocationStack) of the task it continues on, from values in that task's frame.

Each stack has a guard page at its low end. Writing into it crashes the process. Linux uses `MADV_GUARD_INSTALL` when available and falls back to `mprotect` on `EINVAL`. If the guard cannot be installed, acquisition fails.

## Slabs and reuse

A slab is one mapping of 64 stacks with all 64 guard pages installed. A slab is mapped outside the pool lock; two threads that need one at the same time may map two. If a 64-stack slab cannot be mapped, acquisition tries a slab of one stack before reporting `Out_Of_Memory`. `Stack.slab` is the index of the stack's slab, and `pool_destroy` unmaps every slab, even when a caller lost a stack.

A released stack is never unmapped. It is *warm* when its pages stay resident, or *cold* when only its address is kept and the pages were given back. At most `MAX_WARM_STACKS` (1,024) stacks are warm in the pool list; thread caches come on top. A released stack first goes to the releasing thread's warm cache (64 stacks). When the cache is full, half of it moves to the pool list under the lock; stacks above the warm limit go to a per-thread drop batch of 32, are dropped with one vectored call, and then join the pool cold list. Acquire takes from the thread cache first, refills up to 32 stacks from the pool list under the lock (warm before cold), then takes a cold stack, and only then maps a new slab. There is no shared atomic on the acquire or release fast path; the warm limit is counted under the pool lock at these moves. A thread that ends through Odin's thread API flushes its caches to the pool.

`pool_trim(pool, keep_warm)` gives back what is idle in the pool lists: pages of warm stacks above `keep_warm` (they become cold), and the mapping of each slab whose stacks are all in the pool lists and none of which is kept warm. Thread caches are not touched; a thread calls `pool_flush()` for its own. This matters because idle addresses still cost page tables (about 4 KiB per 8 stacks).

A task that ends while it is deeper than 32 KiB gives the deep pages back at once. A task that went deep and came back is not noticed, because looking for it would cost every other task time or memory. Its pages are used again by the next deep task, and `pool_trim` gives them back when the pool is idle.

## Shrinking

`stack_shrink(pool, s)` works on a stack whose task does not run. `s.sp` must hold the stopped stack pointer then; a task that switches out with `&s.sp` as its save slot keeps it current. It copies the used bytes (from `s.sp` to the top) into a block from the pool allocator, then gives all stack pages back (`madvise` with DONTNEED on Linux and macOS, decommit on Windows). `s.saved` holds the block. A failed allocation leaves the stack unchanged. If the used bytes fill the stack, shrinking saves nothing: the call returns `Not_Shrunk` and does nothing. Shrinking a shrunk stack also returns `Not_Shrunk`.

`stack_shrink_many(pool, stacks)` does the same for any number of stopped stacks, giving their pages back with one vectored call per 64 stacks. A stack that cannot be shrunk (already saved, used part too big, or no memory for its copy) is left unchanged with `saved == nil`. If a vectored call fails or stops partway, the rest is finished with single calls; a stack whose pages could not all be dropped keeps `saved == nil` and its bytes are written back over any page the partial drop already took, so no saved byte is lost.

`stack_restore(pool, s)` commits the pages again on Windows, copies the bytes back to the same addresses, and frees the block. It returns `Out_Of_Memory` and keeps the block if the pages cannot be committed. With nothing shrunk, it does nothing and returns `None`.

On Linux, batched drops and guard installs use `process_madvise` with `PIDFD_SELF` where the kernel supports it (6.13+ for most advice). A partial result is completed with single `madvise` calls, and any error falls back to single calls and is remembered for later batches. Tests can force the single-call path with the private `force_single_drop` switch. Windows and macOS always use loops.

All errors are in `Error`. `Out_Of_Memory` comes from a failed mapping or block allocation.

## Files

`stack.odin` is the pool, shrinking, and deep release. `slab.odin` is slab mapping, registration, and `pool_trim`. `cache.odin` is the per-thread warm, cold, and drop caches. `memory_linux.odin`, `memory_darwin.odin`, and `memory_windows.odin` are the per-system memory backends; `memory_unsupported.odin` covers the rest. `switch_amd64.odin` is the System V switch, `switch_arm64.odin` the arm64 switch, `switch_windows_amd64.odin` the Windows amd64 switch, and `switch_unsupported.odin` covers the rest.
