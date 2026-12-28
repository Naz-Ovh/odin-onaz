# Realtime examples

Six small programs built on `onaz:ono/realtime`, each with a browser page.
Each `main.odin` is under 150 lines, and each page is one file with no build step.

| What do you want to build | What you use | Program |
| --- | --- | --- |
| Chat rooms with history and who is online | Topic with history and presence | `examples/realtime/chat` |
| A multiplayer game with a server tick | Space with `tick`, position in `member_data` | `examples/realtime/game` |
| A shared whiteboard | Space with binary messages | `examples/realtime/whiteboard` |
| Live prices for many symbols | Topic `.Newest` with keys | `examples/realtime/prices` |
| A note to one user on every tab | `identify`, `publish_user`, HTTP POST `/notify` | `examples/realtime/notifications` |
| Questions with late answers and limits | `ask`, `answer_later`, limits | `examples/realtime/questions` |

## Run

Build one program and open <http://127.0.0.1:8080/>:

```sh
odin build examples/realtime/chat -collection:onaz=lib -out:build/.tmp/chat
./build/.tmp/chat 8080
```

Replace `chat` with `game`, `whiteboard`, `prices`, `notifications` or
`questions`. The port argument is optional and defaults to 8080.

## Test

```sh
odin test examples/realtime/chat -collection:onaz=lib -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```
