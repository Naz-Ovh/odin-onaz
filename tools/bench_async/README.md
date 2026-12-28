# bench_async: Odin async tasks against Go goroutines

Each case exists twice: `odin/<case>/main.odin` and `go/<case>/main.go`.
Both programs do the same work. Both print one `result` line with the same
checksum for the same sizes. `run.py` asks for the sizes, checks the printed
sizes and the checksum, and shows a failed sample as failed. It never drops
a case from the tables.

The runner needs Linux. CPU time comes from the system when a case ends. The case programs
read their own `/proc/self/status` for peak memory (`VmHWM`) and live thread
count (`Threads`). Python 3 standard library is enough for the runner.
Go needs the `go.mod` in `go/`. Nothing is downloaded.

## Cases

| case | work | printed sizes |
| --- | --- | --- |
| `spawn` | Start a task that returns its index + 1, `n` times one after the other, then `n` more times in groups of `group`. Sum all results. | `n`, `group` |
| `yield` | `tasks` tasks each yield `yields` times and sum the loop indices. Go calls `runtime.Gosched` for the yield. | `tasks`, `yields` |
| `sleep` | `tasks` tasks sleep `sleep-ms`, then return their index + 1. The runner asks for this at 100,000 and at 10,000 tasks. | `tasks`, `sleep_ms` |
| `sleep_work` | The same, but each task first formats `user-<id> score=<float>` into a stack buffer (a helper call deepens the stack) and returns the byte sum. | `tasks`, `sleep_ms` |
| `fan` | A task at depth `d` starts two children at depth `d - 1` and sums their results. A leaf returns its value + 1. | `depth` |
| `compute` | `parts` heavy parts run with `task.thread` (Go: goroutines). One light task sleeps 1 ms in a loop and records how late each wake is. Main sets a shared atomic flag after the heavy parts end. The case prints p50, p99 and max lateness in ns, plus the sample count. | `parts`, `iters`, `samples`, `p50_ns`, `p99_ns`, `max_ns` |
| `stuck` | 4 tasks loop for ever with no stop. `tasks` other tasks each count themselves done. After `timeout-ms` the count is printed and the process exits. Exit code 0 means every task finished. Exit code 3 means some did not. | `tasks`, `stuck`, `timeout_ms`, `finished` |
| `idle` | Start the runtime, sleep `timeout-ms`, stop the runtime. Go sleeps with no stop call. | `timeout_ms` |

Notes on the two cases that cannot be written the same way:

- `stuck` in Odin: main does not await the spinning tasks and does not call
  `task.stop()`, because `stop` waits for all tasks. A watchdog runs as a
  `task.thread` task, sleeps `timeout-ms`, prints the finished count and
  calls `os.exit`. A thread task is used so a spinning light task cannot
  starve the watchdog. Main sleeps 1 s longer as a backstop and exits with
  code 3 if it ever gets there. Go sleeps in main and calls `os.Exit`,
  because Go preempts spinning goroutines.
- `compute` in both programs: the sleeper writes samples into a buffer that
  main owns. The sleeper returns the count. Main reads the buffer only after
  the sleeper task ends. The `done` flag moves only through atomic
  operations. The buffer has 100,000 slots in both programs.

## Run it

From the repository root:

```sh
python3 tools/bench_async/run.py --quick
python3 tools/bench_async/run.py
python3 tools/bench_async/run.py --cases fan,compute --rounds 3
python3 tools/bench_async/run.py --langs odin
```

`--quick` asks for the small sizes and defaults to 1 round. Without
`--quick` the runner uses the full sizes and 2 rounds by default. `--rounds`
overrides both. `--cases` takes case names or parts of names. `--langs`
takes `odin`, `go`, or both.

Builds go to `build/.tmp/bench_async/`. Odin builds with
`-o:speed -lto:thin -min-link-libs -microarch:native` and
`-collection:onaz=lib`. Go builds with its defaults.

Each case program also runs alone. All programs take `--threads=N`
(0 means all threads) and `--quick`. A size flag with an explicit value
beats the `--quick` value. Examples:

```sh
odin build tools/bench_async/odin/spawn -collection:onaz=lib -o:speed -out:build/.tmp/bench_async/odin_spawn
./build/.tmp/bench_async/odin_spawn --threads=1
./build/.tmp/bench_async/odin_spawn --quick --threads=0
```

Exit codes of a case program: 0 for a finished run, 2 for bad arguments.
`stuck` also uses 3 as above.

## Output

One table per case. One row per language and thread setting (1, then all).
Columns: wall time (median and range over the good samples), CPU seconds
(median, from `wait4`), peak memory in MiB (median `VmHWM` of the
fresh case process), live OS threads (median), the printed sizes for the
case, and a status. Status is `-` for a clean row and `FAILED` when any
sample in the row failed. A row with no good sample shows `-` for the
numbers and `FAILED`. A language that does not build shows `FAILED build`.

Rounds run in mixed order. Each round holds every case, language and thread
setting once. Later rounds rotate that order. Raw samples and the machine
info go to `build/.tmp/bench_async/results.json`.

## Checksums

`run.py` computes the expected checksum from the sizes it asked for.

- `spawn`: `n*(n+1)`.
- `yield`: `tasks*(tasks+1)/2 + tasks*yields*(yields-1)/2`.
- `sleep`: `tasks*(tasks+1)/2`.
- `sleep_work`: the byte sum of `user-<i> score=<i*0.5+0.25 with %.3f>` over
  all tasks. The values are exact quarters, so the formatting has no
  rounding case.
- `fan`: leaf values summed by level. Level sum next is
  `4*sum + 3*count`, with `count` doubling each level. The result is the
  leaf sum plus the leaf count.
- `compute`: each heavy part is a xorshift chain on 64 bits. A plain
  multiply-add chain is no use here, because LLVM replaces it with a
  formula. One step is linear over bits, so `run.py` raises its 64x64 bit
  matrix to the power `iters` and does not run the chain.
- `stuck`: the checksum is the finished count. Expected is `tasks`.
- `idle`: the checksum is `timeout_ms`.

Percentiles in `compute` use index `(pct*(count-1))/100` on the sorted
samples. The same rule is in both programs.

## Stress program

`stress/main.odin` runs random trees for a number of seconds. Each tree is
generated in main first. A node record holds its seed, its children, three
stop kinds, and the expected sum of its subtree. A task then checks, after
every stop:

- its two locals against values recomputed from its seed,
- a 48-byte buffer on its stack against its pattern,
- a 48-byte buffer from `context.temp_allocator` against its pattern.

Stops are `task.yield`, `task.sleep`, awaiting a short `task.async` task,
and awaiting a `task.thread` task. A node also awaits a `task.thread` child
for some nodes and verifies its closed-form result. Some children are
detached with `task.detach`. A detached node counts itself done in shared
atomic counters. Main waits for each tree's detached tasks before it frees
that tree. At the end, after `task.stop()`, main checks the task count and
the detached counts.

The first wrong value prints `FAIL stress ...` and exits with code 1.
Bad arguments exit with code 2. Arguments: `--seconds=N` (default 10),
`--seed=N`, `--threads=N`. The seed in use is printed before any tree runs.
With no `--seed`, the seed comes from the wall clock time in nanoseconds and
is printed the same way, so a run can be repeated with `--seed=<printed>`.

```sh
odin build tools/bench_async/stress -collection:onaz=lib -o:speed -out:build/.tmp/bench_async/stress
./build/.tmp/bench_async/stress --seconds=10 --seed=42
```

`run.py` does not build or run the stress program.

## How the cases use the package

- Each Odin case calls `task.start(task.Options{workers = cfg.threads})`
  before any task. 0 means one worker per processor thread.
- `task.stop()` waits for all tasks, so `stuck` cannot call it. With one
  thread `stuck` always fails: a stuck task keeps its thread, by design. Go
  interrupts it.
- `compute` stops its sleeper with a shared atomic flag, because the package
  has no channel or event.
