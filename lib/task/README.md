# onaz:task

Run work beside your code. One import has every call:

```odin
import "onaz:task"

total := task.thread(make_report, 42) // heavy work on a thread of its own
fmt.println(task.await(total))
```

| Calls | For | Rules |
| --- | --- | --- |
| `async` `thread` `await` `detach` `sleep` `yield` `start` `stop` | start work and get its result | [async](async/README.md) |
| `pool_make` `submit` `submit_with` `next_result` `release_result` `cancel` `pump` `parallel_for` `shutdown` `destroy` | jobs with progress, cancel and priorities | [job_pool](job_pool/README.md) |
| `publish_progress` `publish_result` `cancelled` `fail_job` `job_failed` | inside a running job | [job_pool](job_pool/README.md) |

What each call does, with drawings: [`docs/code/task.md`](../../docs/code/task.md).

This folder holds only the names. The code is in `async/`, `job_pool/`, `work_pool/` and `stack/`.
[`work_pool`](work_pool/README.md) is also a package for servers and drivers that need their own threads.
