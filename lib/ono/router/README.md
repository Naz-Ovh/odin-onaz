# Router

The router compiles route patterns into tables and matches requests without allocation. `ono` uses it for dispatch.

Use `router_init`, `router_add` and `router_compile` to prepare a router. `router_match` finds a route.
