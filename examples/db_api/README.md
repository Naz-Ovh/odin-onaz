# Multi-DB Compatibility & Bruteforce API Server (`examples/db_api`)

A minimal, multi-loop `onaz:net/http/server` API server running identical SQL workloads side-by-side through `onaz:db` over **SQLite**, **Turso**, **PostgreSQL**, and **MySQL/MariaDB** — built to test compatibility, transactions/savepoints, parameterized SQL injection safety, and concurrent load.

## Endpoints

| Method | Path | Purpose |
| --- | --- | --- |
| `GET` | `/health` | Enabled drivers, modes, request & error counters |
| `GET` | `/api/compat` | Run 7-step compatibility matrix across all active drivers |
| `POST` | `/api/:driver/items` | Insert item (`id`, `name`, `value`, optional `note`) |
| `GET` | `/api/:driver/items` | List all items ordered by `id` |
| `GET` | `/api/:driver/items/:id` | Point lookup via `WHERE id = ?` |
| `PUT` | `/api/:driver/items/:id` | Update `name`, `value`, `note` |
| `DELETE` | `/api/:driver/items/:id` | Delete item by `id` |
| `POST` | `/api/:driver/tx-test` | Transaction + `SAVEPOINT` + `ROLLBACK TO` + `RELEASE` + `COMMIT` |
| `POST` | `/api/:driver/sqli-test` | Bound SQLi payloads + dialect `quote_ident`/`quote_literal` check |

Supported `:driver` values: `sqlite`, `turso`, `postgres` (or `pgsql`), `mysql`.
Payloads accept either JSON body (`-d '{"id":1,"name":"a","value":10}'`) or query parameters (`?id=1&name=a&value=10`).

## Run Modes

```sh
# 1. Zero external dependencies (SQLite + Turso + in-process mock PG/MySQL wire servers)
odin run examples/db_api -collection:onaz=lib -- --mock-net

# 2. Built-in multi-threaded bruteforce runner (release speed)
odin build examples/db_api -collection:onaz=lib -o:speed -out:/tmp/db_api
/tmp/db_api --mock-net --stress --threads 8 --requests 4000
rm -f /tmp/db_api

# 3. Live PostgreSQL 18 + MySQL 8 via Docker
docker compose -f examples/db_api/docker-compose.yml up -d
odin run examples/db_api -collection:onaz=lib -- \
  --pg-host 127.0.0.1 --pg-port 5432 --pg-user onaz --pg-pass onaz_dev_password --pg-db onaz \
  --mysql-host 127.0.0.1 --mysql-port 3306 --mysql-user root --mysql-pass onaz_dev_password --mysql-db onaz
```

## Bruteforce with `curl` / `hey` / `wrk`

```sh
curl -s http://127.0.0.1:8080/api/compat
curl -s -X POST http://127.0.0.1:8080/api/sqlite/items -d '{"id":1,"name":"ok","value":99,"note":"hi"}'
curl -s -X POST http://127.0.0.1:8080/api/turso/sqli-test
curl -s "http://127.0.0.1:8080/api/turso/items?id=2&name=fast&value=5" -X POST
hey -n 10000 -c 32 http://127.0.0.1:8080/api/compat
```

## Tests

```sh
odin test examples/db_api -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```
