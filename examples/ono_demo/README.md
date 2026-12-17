# ono_demo

A compact REST and Server-Sent Events showcase built on `onaz:ono` and
`onaz:db` with an in-memory SQLite database (`onaz:db/sqlite`).

## Run

```bash
odin run examples/ono_demo -collection:onaz=lib
```

Flags:

- `--port N` — listen port (default `8081`; `0` picks an ephemeral port)
- `--loops N` — worker loops (default `4` on Linux, `1` elsewhere)
- `--api-key KEY` — `X-API-Key` value (default `secret`)
- `-h`, `--help` — print usage

## curl tour

```bash
# Public health probe
curl -i http://127.0.0.1:8081/health

# Server-Sent Events stream
curl -N http://127.0.0.1:8081/events

# Unauthorized request (missing X-API-Key)
curl -i http://127.0.0.1:8081/api/v1/notes

# Create a note
curl -i -X POST http://127.0.0.1:8081/api/v1/notes \
  -H 'X-API-Key: secret' -H 'Content-Type: application/json' \
  -d '{"title":"hello","body":"from curl"}'

# List, read, update and delete notes
curl -i http://127.0.0.1:8081/api/v1/notes -H 'X-API-Key: secret'
curl -i http://127.0.0.1:8081/api/v1/notes/1 -H 'X-API-Key: secret'
curl -i -X PUT http://127.0.0.1:8081/api/v1/notes/1 \
  -H 'X-API-Key: secret' -H 'Content-Type: application/json' \
  -d '{"title":"updated","body":"edited"}'
curl -i -X DELETE http://127.0.0.1:8081/api/v1/notes/1 -H 'X-API-Key: secret'

# Zstd-compressed list response (when body is >= 256 bytes)
curl -i --compressed -H 'Accept-Encoding: zstd' \
  http://127.0.0.1:8081/api/v1/notes -H 'X-API-Key: secret'
```

## Test

```bash
FLAGS="-collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"
timeout 60 odin test examples/ono_demo $FLAGS -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```
