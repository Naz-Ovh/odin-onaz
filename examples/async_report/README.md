# async_report

See what `ono.get_async` does, on one loop. Waiting handlers run as light
tasks (`task.sleep`), so the loop stays free for other requests.

| Route | How it runs | Answer |
| --- | --- | --- |
| `GET /` | plain `ono.get` | this page |
| `GET /quick` | plain `ono.get` | at once |
| `GET /wait/:ms` | `ono.get_async`, `task.sleep` (1..10000) | asked and measured milliseconds |
| `GET /many` | `ono.get_async`, 100 tasks with `task.sleep` | 100 waits of 2 seconds, over after 2 seconds |
| `GET /report` | `ono.get_async`, two `task.thread` parts at once | both parts, their total, milliseconds |
| `GET /blocked/:ms` | plain `ono.get`, `time.sleep` (1..3000) | the wrong way: it stops its loop |

## Run

```sh
just run          # in this folder; port 8089
just run 9000     # another port
```

Or from the repository root: `odin run examples/async_report -collection:onaz=lib`
(the first argument is again the port; 8089 is the default).

The page runs nothing until a button is pressed. A browser sends only about
six requests at once, so send 100 real ones from a terminal; they are all
answered after about 2 seconds:

```sh
time seq 100 | xargs -P100 -I{} curl -s -o /dev/null http://127.0.0.1:8089/wait/2000
```

```sh
curl http://127.0.0.1:8089/quick
curl http://127.0.0.1:8089/wait/200
curl http://127.0.0.1:8089/report
curl http://127.0.0.1:8089/blocked/200   # wrong way: stops the loop
```

## Test

```sh
odin test examples/async_report -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```
